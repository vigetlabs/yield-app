import XCTest
@testable import Yield

/// `APIClient` against canned responses: what each status is reported
/// as, and the one retry with a new token after a 401.
final class APIClientTests: XCTestCase {

    private struct Thing: Decodable, Equatable { let id: Int }

    override func setUp() {
        super.setUp()
        StubProtocol.reset()
    }

    private func makeClient(fresh: ((String) async throws -> String)? = nil) -> APIClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        return APIClient(
            baseURL: "https://example.invalid",
            tokenProvider: { "old-token" },
            freshTokenProvider: fresh,
            accountHeader: "Account-Id",
            accountId: "1",
            session: URLSession(configuration: config)
        )
    }

    // MARK: - 401

    func test_401_isRetriedOnceWithANewToken() async throws {
        StubProtocol.responses = [(401, [:], "{}"), (200, [:], #"{"id": 7}"#)]
        let refused = Recorder()
        let client = makeClient(fresh: { stale in
            await refused.add(stale)
            return "new-token"
        })

        let thing: Thing = try await client.request("/thing")

        XCTAssertEqual(thing, Thing(id: 7))
        let handed = await refused.values
        XCTAssertEqual(handed, ["old-token"])
        XCTAssertEqual(StubProtocol.authorizations, ["Bearer old-token", "Bearer new-token"])
    }

    func test_401_afterTheRetry_isUnauthorized() async {
        StubProtocol.responses = [(401, [:], "{}"), (401, [:], "{}")]
        let client = makeClient(fresh: { _ in "new-token" })

        await assertThrows(client) { error in
            guard case .unauthorized = error else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(StubProtocol.authorizations.count, 2)
    }

    /// A personal access token can't be renewed.
    func test_401_withNoWayToRenew_isUnauthorizedWithoutARetry() async {
        StubProtocol.responses = [(401, [:], "{}")]

        await assertThrows(makeClient()) { error in
            guard case .unauthorized = error else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(StubProtocol.authorizations.count, 1)
    }

    /// The refresh token was refused: that error is the one to report.
    func test_401_whenRenewingFails_throwsThatError() async {
        StubProtocol.responses = [(401, [:], "{}")]
        let client = makeClient(fresh: { _ in throw APIError.notConfigured })

        await assertThrows(client) { error in
            guard case .notConfigured = error else { return XCTFail("\(error)") }
        }
    }

    // MARK: - Other statuses

    /// Not bad credentials: nothing in Settings fixes a locked timesheet.
    func test_403_isForbidden_withTheServicesReason() async {
        StubProtocol.responses = [(403, [:], #"{"message": "This time entry is locked."}"#)]

        await assertThrows(makeClient(fresh: { _ in "new-token" })) { error in
            guard case .forbidden(let message) = error else { return XCTFail("\(error)") }
            XCTAssertEqual(message, "This time entry is locked.")
            XCTAssertEqual(error.errorDescription, "This time entry is locked.")
        }
        XCTAssertEqual(StubProtocol.authorizations.count, 1, "a 403 is not retried")
    }

    func test_403_withoutAReason_hasItsOwnMessage() async {
        StubProtocol.responses = [(403, [:], "")]

        await assertThrows(makeClient()) { error in
            guard case .forbidden(nil) = error else { return XCTFail("\(error)") }
            XCTAssertEqual(error.errorDescription, "Your account isn't allowed to do that.")
        }
    }

    func test_422_isRejected_withTheServicesReason() async {
        StubProtocol.responses = [(422, [:], #"{"message": "Hours can't be more than 24."}"#)]

        await assertThrows(makeClient()) { error in
            guard case .rejected(422, let message) = error else { return XCTFail("\(error)") }
            XCTAssertEqual(message, "Hours can't be more than 24.")
        }
    }

    func test_404_isNotFound() async {
        StubProtocol.responses = [(404, [:], "{}")]

        await assertThrows(makeClient()) { error in
            guard case .notFound = error else { return XCTFail("\(error)") }
        }
    }

    func test_429_carriesTheWaitAskedFor() async {
        StubProtocol.responses = [(429, ["Retry-After": "30"], "{}")]

        await assertThrows(makeClient()) { error in
            guard case .rateLimited(let retryAfter) = error else { return XCTFail("\(error)") }
            XCTAssertEqual(retryAfter, 30)
            XCTAssertEqual(error.errorDescription, "Rate limited. Try again in 30 seconds.")
        }
    }

    func test_500_isAServerError() async {
        StubProtocol.responses = [(503, [:], "")]

        await assertThrows(makeClient()) { error in
            guard case .serverError(503) = error else { return XCTFail("\(error)") }
        }
    }

    // MARK: - The reason in an error body

    func test_serviceMessage_readsTheKeysInOrder() {
        XCTAssertEqual(APIClient.serviceMessage(in: Data(#"{"error": "invalid", "error_description": "Bad thing."}"#.utf8)), "Bad thing.")
        XCTAssertEqual(APIClient.serviceMessage(in: Data(#"{"error": "invalid"}"#.utf8)), "invalid")
        XCTAssertNil(APIClient.serviceMessage(in: Data(#"{"message": "  "}"#.utf8)))
        XCTAssertNil(APIClient.serviceMessage(in: Data("<html>".utf8)))
    }

    func test_serviceMessage_isKeptShort() {
        let long = String(repeating: "a", count: 500)
        let message = APIClient.serviceMessage(in: Data(#"{"message": "\#(long)"}"#.utf8))
        XCTAssertEqual(message?.count, 201)
    }

    // MARK: - Helpers

    private func assertThrows(
        _ client: APIClient,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ check: (APIError) -> Void
    ) async {
        do {
            let _: Thing = try await client.request("/thing")
            XCTFail("expected an error", file: file, line: line)
        } catch let error as APIError {
            check(error)
        } catch {
            XCTFail("unexpected error: \(error)", file: file, line: line)
        }
    }
}

private actor Recorder {
    private(set) var values: [String] = []
    func add(_ value: String) { values.append(value) }
}

/// Answers each request with the next canned response, and records the
/// Authorization header it came with.
private final class StubProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var _responses: [(Int, [String: String], String)] = []
    private static var _authorizations: [String] = []

    static var responses: [(Int, [String: String], String)] {
        get { lock.withLock { _responses } }
        set { lock.withLock { _responses = newValue } }
    }
    static var authorizations: [String] { lock.withLock { _authorizations } }

    static func reset() {
        lock.withLock {
            _responses = []
            _authorizations = []
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let next: (Int, [String: String], String)? = Self.lock.withLock {
            Self._authorizations.append(request.value(forHTTPHeaderField: "Authorization") ?? "")
            return Self._responses.isEmpty ? nil : Self._responses.removeFirst()
        }
        guard let (status, headers, body) = next, let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
