import Foundation

enum APIError: LocalizedError {
    /// 401: the token was not accepted.
    case unauthorized
    /// 403: signed in, but not allowed to do this (no permission on the
    /// project, a locked or approved timesheet). Carries the service's
    /// own explanation when it gave one.
    case forbidden(String?)
    /// 404: the thing asked for isn't there, usually because it was
    /// deleted somewhere else.
    case notFound
    /// 400 or 422: the service understood the request and turned it
    /// down. Carries its explanation when it gave one.
    case rejected(Int, String?)
    /// 429, with the wait the service asked for when it named one.
    case rateLimited(retryAfter: TimeInterval?)
    case serverError(Int)
    case decodingError(Error)
    case noData
    case notConfigured

    var errorDescription: String? {
        switch self {
        case .unauthorized:
            return "Invalid credentials. Check your access token and account ID in Settings."
        case .forbidden(let message):
            return message ?? "Your account isn't allowed to do that."
        case .notFound:
            return "That couldn't be found. It may have been deleted or moved."
        case .rejected(let code, let message):
            return message ?? "The request was turned down (\(code))."
        case .rateLimited(let retryAfter):
            if let retryAfter, retryAfter >= 1 {
                return "Rate limited. Try again in \(Int(retryAfter.rounded(.up))) seconds."
            }
            return "Rate limited. Please wait a moment and try again."
        case .serverError(let code):
            return "Server error (\(code)). Please try again later."
        case .decodingError(let error):
            if let decodingError = error as? DecodingError {
                switch decodingError {
                case .keyNotFound(let key, let context):
                    return "Parse error: missing key '\(key.stringValue)' at \(context.codingPath.map(\.stringValue).joined(separator: "."))"
                case .typeMismatch(let type, let context):
                    return "Parse error: expected \(type) at \(context.codingPath.map(\.stringValue).joined(separator: "."))"
                case .valueNotFound(let type, let context):
                    return "Parse error: null value for \(type) at \(context.codingPath.map(\.stringValue).joined(separator: "."))"
                default:
                    return "Parse error: \(decodingError.localizedDescription)"
                }
            }
            return "Failed to parse response: \(error.localizedDescription)"
        case .noData:
            return "No data received from server."
        case .notConfigured:
            return "API credentials not configured. Open Settings to get started."
        }
    }
}

final class APIClient {
    let baseURL: String
    let accountHeader: String
    let accountId: String
    private let tokenProvider: () async throws -> String
    /// Gets a new token to replace one the service just refused (it is
    /// handed the refused token). nil when there is no way to renew, as
    /// with a personal access token.
    private let freshTokenProvider: ((String) async throws -> String)?

    /// Shared URLSession with tightened timeouts. URLSession.shared defaults
    /// to a 60s request timeout — far too long for a menu bar app where the
    /// user is staring at a spinner. 20s is long enough to accommodate slow
    /// mobile networks while failing fast on airplane mode / captive
    /// portals / wifi dropouts. The sign-in services' token requests use
    /// it too: every API call waits on a token refresh.
    static let shortTimeoutSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 60
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    private let session: URLSession
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }()

    init(baseURL: String, token: String, accountHeader: String, accountId: String) {
        self.baseURL = baseURL
        self.accountHeader = accountHeader
        self.accountId = accountId
        self.tokenProvider = { token }
        self.freshTokenProvider = nil
        self.session = Self.shortTimeoutSession
    }

    init(
        baseURL: String,
        tokenProvider: @escaping () async throws -> String,
        freshTokenProvider: ((String) async throws -> String)? = nil,
        accountHeader: String,
        accountId: String,
        session: URLSession = APIClient.shortTimeoutSession
    ) {
        self.baseURL = baseURL
        self.accountHeader = accountHeader
        self.accountId = accountId
        self.tokenProvider = tokenProvider
        self.freshTokenProvider = freshTokenProvider
        self.session = session
    }

    func request<T: Decodable>(
        _ endpoint: String,
        method: String = "GET",
        queryItems: [URLQueryItem]? = nil,
        body: [String: Any]? = nil
    ) async throws -> T {
        let (data, _) = try await execute(endpoint, method: method, queryItems: queryItems, body: body)
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw APIError.decodingError(error)
        }
    }

    /// Fire-and-forget request that discards the response body (e.g. DELETE)
    func requestVoid(
        _ endpoint: String,
        method: String = "GET",
        queryItems: [URLQueryItem]? = nil,
        body: [String: Any]? = nil
    ) async throws {
        _ = try await execute(endpoint, method: method, queryItems: queryItems, body: body)
    }

    /// Shared request pipeline: build URL, set headers, send, check status.
    private func execute(
        _ endpoint: String,
        method: String,
        queryItems: [URLQueryItem]?,
        body: [String: Any]?
    ) async throws -> (Data, HTTPURLResponse) {
        let token = try await tokenProvider()

        guard var components = URLComponents(string: baseURL + endpoint) else {
            throw APIError.noData
        }
        components.queryItems = queryItems

        guard let url = components.url else {
            throw APIError.noData
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(accountId, forHTTPHeaderField: accountHeader)
        request.setValue("Yield (menubar)", forHTTPHeaderField: "User-Agent")

        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }

        var (data, httpResponse) = try await send(request)

        // The token was refused though it hadn't reached its expiry: it
        // was revoked, or the clock here is off. A 401 means the request
        // wasn't acted on, so get a new token and send it once more. If
        // the refresh token is refused too, the provider ends the
        // sign-in; before this the app went on failing until the token's
        // own expiry came round, up to two weeks later.
        if httpResponse.statusCode == 401, let freshTokenProvider {
            let fresh = try await freshTokenProvider(token)
            request.setValue("Bearer \(fresh)", forHTTPHeaderField: "Authorization")
            (data, httpResponse) = try await send(request)
        }

        if let error = Self.error(for: httpResponse, body: data) {
            throw error
        }
        return (data, httpResponse)
    }

    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw APIError.noData
        }
        return (data, httpResponse)
    }

    /// What a response's status means, or nil for a success.
    ///
    /// 403 used to be reported as bad credentials, and 404 and 422 as
    /// "Server error. Please try again later": the one sent people to
    /// Settings over a locked timesheet, the other hid the reason the
    /// service gave and promised that retrying would help.
    static func error(for response: HTTPURLResponse, body: Data) -> APIError? {
        switch response.statusCode {
        case 200...299:
            return nil
        case 401:
            return .unauthorized
        case 403:
            return .forbidden(serviceMessage(in: body))
        case 404:
            return .notFound
        case 400, 422:
            return .rejected(response.statusCode, serviceMessage(in: body))
        case 429:
            let seconds = response.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
            return .rateLimited(retryAfter: seconds.flatMap { $0 >= 0 ? $0 : nil })
        default:
            return .serverError(response.statusCode)
        }
    }

    /// The explanation in an error body, if it has one: `message`,
    /// `error_description` or `error`, the keys Harvest and Forecast
    /// use. Kept to one short line, since it goes on screen.
    static func serviceMessage(in body: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return nil }
        let text = ["message", "error_description", "error"]
            .lazy
            .compactMap { object[$0] as? String }
            .map { $0.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
        guard let text else { return nil }
        return text.count > 200 ? String(text.prefix(200)) + "…" : text
    }
}
