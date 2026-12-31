import AppKit
import Foundation
import Network

@Observable
@MainActor
final class OAuthService {
    private let clientId: String = Bundle.main.object(forInfoDictionaryKey: "HarvestClientId") as? String ?? ""
    private let clientSecret: String = Bundle.main.object(forInfoDictionaryKey: "HarvestClientSecret") as? String ?? ""
    private let redirectURI = "http://localhost:14739/oauth/callback"
    private let callbackPath = "/oauth/callback"
    private let callbackPort: UInt16 = 14739

    /// This sign-in's `state`: sent on the authorize URL and required
    /// on the redirect (see `OAuthCallback`). Nil when none is pending.
    private var pendingState: String?

    var isAuthenticating = false
    var authError: String?

    // These four mirror the underlying Keychain/UserDefaults values
    // into observable stored state so view bindings actually receive
    // change notifications. Computed properties that read directly
    // from those backing stores looked correct but bypassed the
    // `@Observable` tracker — bound views (the Settings Account
    // card, every `isAuthenticated`-conditional surface) only
    // refreshed when some *other* observable property on this
    // singleton happened to mutate alongside. Every mutation site
    // below calls `reloadFromStorage()` to keep these in sync.
    private(set) var isAuthenticated: Bool = false
    private(set) var harvestAccountId: String?
    private(set) var forecastAccountId: String?
    private(set) var userName: String?

    init() {
        reloadFromStorage()
    }

    /// Re-read the mirrored values from Keychain + UserDefaults.
    /// Call after any path that writes to those stores so observers
    /// see the change.
    private func reloadFromStorage() {
        isAuthenticated = KeychainHelper.load(key: "accessToken") != nil
        harvestAccountId = UserDefaults.standard.string(forKey: DefaultsKey.OAuth.harvestAccountId)
        forecastAccountId = UserDefaults.standard.string(forKey: DefaultsKey.OAuth.forecastAccountId)
        userName = UserDefaults.standard.string(forKey: DefaultsKey.OAuth.userName)
    }

    // MARK: - OAuth Flow

    func startOAuthFlow() {
        isAuthenticating = true
        authError = nil
        let state = OAuthCallback.makeState()
        startLocalServer { [weak self] in
            guard let self else { return }
            // Set here, after `startLocalServer` has stopped any earlier
            // attempt (which clears it).
            self.pendingState = state
            guard var components = URLComponents(string: "https://id.getharvest.com/oauth2/authorize") else { return }
            components.queryItems = [
                URLQueryItem(name: "client_id", value: self.clientId),
                URLQueryItem(name: "response_type", value: "code"),
                URLQueryItem(name: "redirect_uri", value: self.redirectURI),
                URLQueryItem(name: "state", value: state),
            ]
            if let url = components.url {
                NSWorkspace.shared.open(url)
            }
        }
    }

    // MARK: - Local HTTP Server for OAuth Callback

    private var listener: NWListener?
    private var timeoutTask: Task<Void, Never>?

    private func startLocalServer(onReady: @escaping () -> Void) {
        stopLocalServer()

        do {
            let params = OAuthCallback.loopbackParameters()
            guard let port = NWEndpoint.Port(rawValue: callbackPort) else {
                authError = "Invalid OAuth callback port"
                isAuthenticating = false
                return
            }
            listener = try NWListener(using: params, on: port)
        } catch {
            authError = "Failed to start local OAuth server: \(error.localizedDescription)"
            isAuthenticating = false
            return
        }

        listener?.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated {
                self?.handleConnection(connection)
            }
        }

        var didCallReady = false
        listener?.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                switch state {
                case .ready:
                    if !didCallReady {
                        didCallReady = true
                        onReady()
                    }
                case .failed(let error):
                    self?.authError = "OAuth server failed: \(error.localizedDescription)"
                    self?.isAuthenticating = false
                    self?.stopLocalServer()
                default:
                    break
                }
            }
        }
        listener?.start(queue: .main)

        // Timeout after 2 minutes. Cancelled when the server stops, so
        // an abandoned attempt's timeout can't end a later one. The
        // `isAuthenticating` guard makes it a no-op if auth completed
        // first.
        timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(120))
            guard !Task.isCancelled, let self, self.isAuthenticating else { return }
            self.stopLocalServer()
            self.authError = "Sign-in timed out. Please try again."
            self.isAuthenticating = false
        }
    }

    private func stopLocalServer() {
        timeoutTask?.cancel()
        timeoutTask = nil
        pendingState = nil
        listener?.cancel()
        listener = nil
    }

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: .main)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, _, _ in
            // The connection was started on the main queue, so this
            // handler is already on the main actor — say so, rather
            // than hop to it and reorder the reply.
            MainActor.assumeIsolated {
                guard let self else {
                    connection.cancel()
                    return
                }
                self.handleRequest(data, on: connection)
            }
        }
    }

    /// Answer the browser's redirect to the local callback server and
    /// finish the sign-in with the code it carries.
    private func handleRequest(_ data: Data?, on connection: NWConnection) {
        let code: String
        let scope: String
        switch OAuthCallback.outcome(of: data, path: callbackPath, expectedState: pendingState) {
        case .ignored:
            // Not Harvest's redirect for this sign-in. Keep waiting.
            self.sendResponse(connection: connection, body: "This isn't a sign-in Yield is waiting for. You can close this tab.")
            return
        case .missingCode:
            self.sendResponse(connection: connection, body: "No authorization code received. You can close this tab.")
            return
        case .failed(let error):
            self.sendResponse(connection: connection, body: "Sign-in cancelled. You can close this tab.")
            self.stopLocalServer()
            self.authError = error == "access_denied" ? "Sign-in was cancelled." : "Sign-in failed: \(error)"
            self.isAuthenticating = false
            return
        case .authorized(let receivedCode, let receivedScope):
            code = receivedCode
            scope = receivedScope
        }

        // Send success response immediately
        self.sendResponse(connection: connection, body: "Signed in to Yield! You can close this tab.")
        self.stopLocalServer()

        // Parse scope for account IDs (may or may not be present)
        self.parseAndStoreAccountIds(from: scope)
        Task { @MainActor in
            do {
                try await self.exchangeCodeForToken(code: code)

                // If scope didn't include account IDs, fetch them from the API
                if self.harvestAccountId == nil || self.forecastAccountId == nil {
                    try await self.fetchAccountIds()
                }
                guard self.harvestAccountId != nil, self.forecastAccountId != nil else {
                    throw SignInError.noAccount
                }

                await self.fetchUserName()
            } catch {
                // Tokens without account IDs are no sign-in: Settings
                // said "connected" while the panel asked to sign in, and
                // nothing said why. Undo it and say what went wrong.
                self.signOut()
                self.authError = (error as? SignInError)?.message
                    ?? "Sign-in didn't finish: \(error.localizedDescription)"
            }
            self.isAuthenticating = false
            await AppState.shared.viewModel.refresh()
        }
    }

    private func sendResponse(connection: NWConnection, body: String) {
        let html = """
        <html><body style="font-family: -apple-system, sans-serif; display: flex; justify-content: center; align-items: center; height: 100vh; margin: 0;">
        <p style="font-size: 18px; color: #333;">\(body)</p>
        </body></html>
        """
        let response = """
        HTTP/1.1 200 OK\r\n\
        Content-Type: text/html\r\n\
        Content-Length: \(html.utf8.count)\r\n\
        Connection: close\r\n\
        \r\n\
        \(html)
        """
        connection.send(content: response.data(using: .utf8), completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private enum SignInError: Error {
        case noAccount
        case accountLookupFailed(Int)

        var message: String {
            switch self {
            case .noAccount:
                return "Signed in, but this login has no Harvest account Yield can use."
            case .accountLookupFailed(let status):
                return "Signed in, but Harvest wouldn't list your accounts (HTTP \(status)). Try again."
            }
        }
    }

    // MARK: - Token Management

    /// When a token was last renewed because the API refused it.
    private var lastForcedRefresh: Date?

    /// A new access token to replace `staleToken`, which the API just
    /// refused with a 401 (`APIClient` calls this, then retries once).
    ///
    /// If the stored token is already a different one, another request
    /// got there first and that token is the answer. Otherwise it is
    /// renewed, at most once a minute: a 401 that a new token doesn't
    /// cure (a wrong account ID, say) must not turn every request into a
    /// token request. A refresh token Harvest refuses ends the sign-in,
    /// as it does on the ordinary path.
    func refreshAccessToken(replacing staleToken: String) async throws -> String {
        guard let current = KeychainHelper.load(key: "accessToken") else {
            throw APIError.notConfigured
        }
        if current != staleToken { return current }
        if refreshTask != nil { return try await refreshToken() }
        if let last = lastForcedRefresh, Date().timeIntervalSince(last) < 60 {
            throw APIError.unauthorized
        }
        lastForcedRefresh = Date()
        LogStore.shared.log("Harvest refused the access token; renewing it.", category: .warning)
        return try await refreshToken()
    }

    func getAccessToken() async throws -> String {
        guard let token = KeychainHelper.load(key: "accessToken") else {
            throw APIError.notConfigured
        }

        // Check if token needs refresh
        let expiresAt = UserDefaults.standard.double(forKey: DefaultsKey.OAuth.tokenExpiresAt)
        if expiresAt > 0 && Date().timeIntervalSince1970 > expiresAt - 300 {
            // Token expires within 5 minutes — refresh it
            return try await refreshToken()
        }

        return token
    }

    func signOut() {
        KeychainHelper.delete(key: "accessToken")
        KeychainHelper.delete(key: "refreshToken")
        UserDefaults.standard.removeObject(forKey: DefaultsKey.OAuth.tokenExpiresAt)
        UserDefaults.standard.removeObject(forKey: DefaultsKey.OAuth.harvestAccountId)
        UserDefaults.standard.removeObject(forKey: DefaultsKey.OAuth.forecastAccountId)
        UserDefaults.standard.removeObject(forKey: DefaultsKey.OAuth.userName)
        // Forecast's Time Off project ID is account-specific. Clearing it
        // here prevents the first refresh after a re-login from scoping
        // the "Everyone" query against a stale ID from the prior account.
        UserDefaults.standard.removeObject(forKey: "forecastTimeOffProjectId")
        signOutCount &+= 1
        authError = nil
        reloadFromStorage()
    }

    // MARK: - Private

    private var refreshTask: Task<String, Error>?
    /// Counts sign-outs, so a token refresh can tell one happened while
    /// it was waiting on the server.
    private var signOutCount = 0

    private func refreshToken() async throws -> String {
        // Coalesce concurrent refresh requests
        if let existing = refreshTask {
            return try await existing.value
        }

        let signOuts = signOutCount
        let task = Task<String, Error> {
            defer { refreshTask = nil }

            guard let refreshToken = KeychainHelper.load(key: "refreshToken") else {
                throw APIError.unauthorized
            }

            let body: [String: String] = [
                "client_id": clientId,
                "client_secret": clientSecret,
                "grant_type": "refresh_token",
                "refresh_token": refreshToken,
            ]

            let tokenResponse: OAuthTokenResponse
            do {
                tokenResponse = try await postTokenRequest(body: body)
            } catch APIError.unauthorized {
                sessionExpired()
                throw APIError.unauthorized
            }
            // Signed out while the refresh was in flight: saving these
            // tokens would sign the account straight back in.
            guard signOuts == signOutCount else { throw CancellationError() }
            try storeTokens(tokenResponse)
            return tokenResponse.accessToken
        }

        refreshTask = task
        return try await task.value
    }

    /// Harvest refused the refresh token: it was revoked, or it expired.
    /// Nothing can renew the sign-in now, so end it. Left in place, the
    /// app kept looking signed in while every refresh failed quietly and
    /// the panel went on showing old figures.
    private func sessionExpired() {
        signOut()
        authError = "Your Harvest sign-in has expired. Sign in again."
        LogStore.shared.log("Harvest refused the refresh token; signed out.", category: .warning)
        // After the failing request has unwound. A refresh that was in
        // flight resets again itself once it sees the sign-in is gone
        // (`TimeComparisonViewModel.endSessionIfSignedOut`).
        Task { @MainActor in
            AppState.shared.viewModel.resetForSignOut()
        }
    }

    private func exchangeCodeForToken(code: String) async throws {
        let body: [String: String] = [
            "client_id": clientId,
            "client_secret": clientSecret,
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": redirectURI,
        ]

        let tokenResponse = try await postTokenRequest(body: body)
        try storeTokens(tokenResponse)
    }

    private func postTokenRequest(body: [String: String]) async throws -> OAuthTokenResponse {
        guard let tokenURL = URL(string: "https://id.getharvest.com/api/v2/oauth2/token") else {
            throw APIError.noData
        }
        var request = URLRequest(url: tokenURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Yield (menubar)", forHTTPHeaderField: "User-Agent")
        request.httpBody = try JSONEncoder().encode(body)

        let (data, response) = try await APIClient.shortTimeoutSession.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw APIError.noData
        }

        guard (200...299).contains(httpResponse.statusCode) else {
            if OAuthTokenRefusal.isInvalidGrant(status: httpResponse.statusCode, body: data) {
                throw APIError.unauthorized
            }
            throw APIError.serverError(httpResponse.statusCode)
        }

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(OAuthTokenResponse.self, from: data)
    }

    private func storeTokens(_ response: OAuthTokenResponse) throws {
        try KeychainHelper.save(key: "accessToken", value: response.accessToken)
        try KeychainHelper.save(key: "refreshToken", value: response.refreshToken)
        let expiresAt = Date().timeIntervalSince1970 + Double(response.expiresIn)
        UserDefaults.standard.set(expiresAt, forKey: DefaultsKey.OAuth.tokenExpiresAt)
        reloadFromStorage()
    }

    private func parseAndStoreAccountIds(from scope: String) {
        // Scope format: "harvest:123456 forecast:789012". An app with
        // access to several accounts gets "harvest:all" / "forecast:all"
        // (or just "all"), which names no account: skip those, so the
        // IDs come from `fetchAccountIds` instead.
        let parts = scope.components(separatedBy: " ")
        for part in parts {
            let segments = part.components(separatedBy: ":")
            guard segments.count == 2, Int(segments[1]) != nil else { continue }
            switch segments[0] {
            case "harvest":
                UserDefaults.standard.set(segments[1], forKey: DefaultsKey.OAuth.harvestAccountId)
            case "forecast":
                UserDefaults.standard.set(segments[1], forKey: DefaultsKey.OAuth.forecastAccountId)
            default:
                break
            }
        }
        reloadFromStorage()
    }

    private func fetchAccountIds() async throws {
        guard let token = KeychainHelper.load(key: "accessToken") else {
            throw APIError.notConfigured
        }

        guard let accountsURL = URL(string: "https://id.getharvest.com/api/v2/accounts") else {
            throw APIError.noData
        }
        var request = URLRequest(url: accountsURL)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("Yield (menubar)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await APIClient.shortTimeoutSession.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw APIError.noData
        }
        // This used to return quietly, leaving the sign-in half made.
        guard (200...299).contains(httpResponse.statusCode) else {
            throw SignInError.accountLookupFailed(httpResponse.statusCode)
        }

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let accountsResponse = try decoder.decode(HarvestAccountsResponse.self, from: data)

        let harvestAccount = accountsResponse.accounts.first(where: { $0.product == "harvest" })
        let forecastAccount = accountsResponse.accounts.first(where: { $0.product == "forecast" })

        if let harvest = harvestAccount {
            UserDefaults.standard.set(String(harvest.id), forKey: DefaultsKey.OAuth.harvestAccountId)
        }
        if let forecast = forecastAccount {
            UserDefaults.standard.set(String(forecast.id), forKey: DefaultsKey.OAuth.forecastAccountId)
        } else if let harvest = harvestAccount {
            // Fallback if no separate Forecast account
            UserDefaults.standard.set(String(harvest.id), forKey: DefaultsKey.OAuth.forecastAccountId)
        }
        reloadFromStorage()
    }

    private func fetchUserName() async {
        guard let accountId = harvestAccountId else { return }
        let tokenProvider: () async throws -> String = { [weak self] in
            guard let self else { throw APIError.notConfigured }
            return try await self.getAccessToken()
        }
        let service = HarvestService(tokenProvider: tokenProvider, accountId: accountId)
        if let user = try? await service.getCurrentUser() {
            let name = [user.firstName, user.lastName].compactMap { $0 }.joined(separator: " ")
            if !name.isEmpty {
                UserDefaults.standard.set(name, forKey: DefaultsKey.OAuth.userName)
                reloadFromStorage()
            }
        }
    }
}

// MARK: - Response Model

private struct OAuthTokenResponse: Codable {
    let accessToken: String
    let refreshToken: String
    let tokenType: String
    let expiresIn: Int
}

private struct HarvestAccountsResponse: Codable {
    let accounts: [HarvestAccountEntry]
}

private struct HarvestAccountEntry: Codable {
    let id: Int
    let name: String
    let product: String?
}
