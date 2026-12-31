import Foundation
import Network

/// What the Harvest and Google sign-ins share about the browser's
/// redirect back to the app: who may reach the local callback server,
/// and which requests to it count as the answer to this sign-in.
///
/// The callback server is a plain HTTP listener on a fixed port, open
/// for as long as a sign-in is pending. Anything that can connect to it
/// can send it a request, including a web page in the user's browser
/// (`<img src="http://localhost:14739/…?code=…">`). So a request is only
/// acted on when it carries the `state` value this sign-in put in the
/// authorize URL, which only the provider's own redirect knows.
enum OAuthCallback {
    enum Outcome: Equatable {
        /// Not this sign-in's redirect: another path, or a `state` that
        /// is missing or wrong. Answer it and keep waiting. It must not
        /// end the sign-in, or any page could cancel one.
        case ignored
        /// The provider reported a failure (`error=access_denied` when
        /// the user declines).
        case failed(error: String)
        /// The redirect carried no code and no error.
        case missingCode
        case authorized(code: String, scope: String)
    }

    /// Listener parameters that accept connections on the loopback
    /// interface only (127.0.0.1 and ::1). Plain `NWParameters.tcp`
    /// listens on every interface, which put the callback port on the
    /// local network.
    static func loopbackParameters() -> NWParameters {
        let params = NWParameters.tcp
        params.requiredInterfaceType = .loopback
        return params
    }

    /// A fresh, unguessable `state` for one sign-in (RFC 6749 §10.12).
    static func makeState() -> String {
        GoogleAuthService.generateCodeVerifier()
    }

    /// Read the browser's request to the callback server.
    /// - Parameters:
    ///   - request: the raw bytes received.
    ///   - path: the redirect URI's path, e.g. `/oauth/callback`.
    ///   - expectedState: the `state` sent with this sign-in. Nil (no
    ///     sign-in pending) matches nothing.
    static func outcome(of request: Data?, path: String, expectedState: String?) -> Outcome {
        guard let request,
              let text = String(data: request, encoding: .utf8),
              let requestLine = text.components(separatedBy: "\r\n").first,
              let target = requestLine.components(separatedBy: " ").dropFirst().first,
              let components = URLComponents(string: "http://localhost\(target)"),
              components.path == path
        else { return .ignored }

        func value(_ name: String) -> String? {
            components.queryItems?.first(where: { $0.name == name })?.value
        }

        guard let expectedState, !expectedState.isEmpty,
              let state = value("state"), state == expectedState
        else { return .ignored }

        if let error = value("error") { return .failed(error: error) }
        guard let code = value("code"), !code.isEmpty else { return .missingCode }
        // The scope is a space-separated list, and a redirect may write
        // those spaces as "+", which `URLComponents` leaves alone.
        let scope = (value("scope") ?? "").replacingOccurrences(of: "+", with: " ")
        return .authorized(code: code, scope: scope)
    }
}

/// Reading a token endpoint's refusal.
enum OAuthTokenRefusal {
    /// True when the response says the grant itself is no good: for a
    /// refresh, the refresh token was revoked or has expired, and no
    /// retry will change that (RFC 6749 §5.2: HTTP 400 with
    /// `"error": "invalid_grant"`; some servers answer 401). Any other
    /// failure (a 5xx, a malformed request, no network) says nothing
    /// about the token and must not sign anyone out.
    static func isInvalidGrant(status: Int, body: Data) -> Bool {
        if status == 401 { return true }
        guard status == 400,
              let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let error = json["error"] as? String
        else { return false }
        return error == "invalid_grant"
    }
}

/// The local server a sign-in's redirect lands on: a loopback-only
/// listener that hands each request to the sign-in and gives up after
/// two minutes. Both sign-ins had their own copy of this.
@MainActor
final class OAuthLoopbackServer {
    enum Event {
        /// Listening: the browser can be opened.
        case ready
        /// A request arrived. Answer it with `respond(on:body:)`.
        case request(Data?, NWConnection)
        /// The server couldn't start or stopped working; the message is
        /// for the user.
        case failed(String)
        /// Nothing completed the sign-in in time.
        case timedOut
    }

    private var listener: NWListener?
    private var timeoutTask: Task<Void, Never>?

    /// Start listening on `port`. Stops whatever this server was doing.
    func start(port: UInt16, timeout: Duration = .seconds(120), onEvent: @escaping @MainActor (Event) -> Void) {
        stop()

        let listener: NWListener
        do {
            guard let port = NWEndpoint.Port(rawValue: port) else {
                onEvent(.failed("Invalid OAuth callback port"))
                return
            }
            listener = try NWListener(using: OAuthCallback.loopbackParameters(), on: port)
        } catch {
            onEvent(.failed("Failed to start local OAuth server: \(error.localizedDescription)"))
            return
        }
        self.listener = listener

        listener.newConnectionHandler = { connection in
            MainActor.assumeIsolated {
                connection.start(queue: .main)
                connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, _ in
                    // The connection was started on the main queue, so
                    // this handler is already on the main actor — say
                    // so, rather than hop to it and reorder the reply.
                    MainActor.assumeIsolated {
                        onEvent(.request(data, connection))
                    }
                }
            }
        }

        var didCallReady = false
        listener.stateUpdateHandler = { state in
            MainActor.assumeIsolated {
                switch state {
                case .ready:
                    if !didCallReady {
                        didCallReady = true
                        onEvent(.ready)
                    }
                case .failed(let error):
                    // The port is bound at `start`, so one already in
                    // use (the other sign-in still waiting) arrives
                    // here, not as a throw from `NWListener.init`.
                    if case .posix(.EADDRINUSE) = error {
                        onEvent(.failed("Sign-in server is busy. If you started another sign-in, finish it first."))
                    } else {
                        onEvent(.failed("OAuth server failed: \(error.localizedDescription)"))
                    }
                default:
                    break
                }
            }
        }
        listener.start(queue: .main)

        // Cancelled when the server stops, so an abandoned attempt's
        // timeout can't end a later one.
        timeoutTask = Task { @MainActor in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            onEvent(.timedOut)
        }
    }

    func stop() {
        timeoutTask?.cancel()
        timeoutTask = nil
        listener?.cancel()
        listener = nil
    }

    /// Answer a request with a small page saying `body`, and close.
    static func respond(on connection: NWConnection, body: String) {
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
}
