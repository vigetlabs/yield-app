import XCTest
@testable import Yield

/// `OAuthCallback.outcome` decides which requests to the local sign-in
/// server count as the provider's redirect. Anything on the Mac (a web
/// page included) can send that server a request, so only one carrying
/// this sign-in's `state` on the callback path may be acted on.
final class OAuthCallbackTests: XCTestCase {

    private let path = "/oauth/callback"
    private let state = "expected-state-value"

    private func request(_ target: String) -> Data {
        Data("GET \(target) HTTP/1.1\r\nHost: localhost:14739\r\n\r\n".utf8)
    }

    private func outcome(_ target: String, expectedState: String? = "expected-state-value") -> OAuthCallback.Outcome {
        OAuthCallback.outcome(of: request(target), path: path, expectedState: expectedState)
    }

    func test_redirectWithMatchingState_isAuthorized() {
        XCTAssertEqual(
            outcome("/oauth/callback?code=abc&scope=harvest%3A123+forecast%3A456&state=\(state)"),
            .authorized(code: "abc", scope: "harvest:123 forecast:456")
        )
    }

    func test_scopeIsOptional() {
        XCTAssertEqual(outcome("/oauth/callback?code=abc&state=\(state)"), .authorized(code: "abc", scope: ""))
    }

    /// The attack this guards against: a page delivering a code minted
    /// for someone else's account.
    func test_codeWithoutState_isIgnored() {
        XCTAssertEqual(outcome("/oauth/callback?code=attacker"), .ignored)
    }

    func test_codeWithWrongState_isIgnored() {
        XCTAssertEqual(outcome("/oauth/callback?code=attacker&state=guess"), .ignored)
    }

    func test_noSignInPending_matchesNothing() {
        XCTAssertEqual(outcome("/oauth/callback?code=abc&state=\(state)", expectedState: nil), .ignored)
        XCTAssertEqual(outcome("/oauth/callback?code=abc&state=", expectedState: ""), .ignored)
    }

    func test_otherPaths_areIgnored() {
        XCTAssertEqual(outcome("/?code=abc&state=\(state)"), .ignored)
        XCTAssertEqual(outcome("/google/callback?code=abc&state=\(state)"), .ignored)
        XCTAssertEqual(outcome("/favicon.ico"), .ignored)
    }

    /// An `error` only ends the sign-in when it comes with the state:
    /// otherwise any page could cancel one.
    func test_errorNeedsStateToo() {
        XCTAssertEqual(outcome("/oauth/callback?error=access_denied"), .ignored)
        XCTAssertEqual(
            outcome("/oauth/callback?error=access_denied&state=\(state)"),
            .failed(error: "access_denied")
        )
    }

    func test_matchingStateWithoutCode_isMissingCode() {
        XCTAssertEqual(outcome("/oauth/callback?state=\(state)"), .missingCode)
        XCTAssertEqual(outcome("/oauth/callback?code=&state=\(state)"), .missingCode)
    }

    func test_garbage_isIgnored() {
        XCTAssertEqual(OAuthCallback.outcome(of: nil, path: path, expectedState: state), .ignored)
        XCTAssertEqual(OAuthCallback.outcome(of: Data([0xFF, 0xFE]), path: path, expectedState: state), .ignored)
        XCTAssertEqual(OAuthCallback.outcome(of: Data("nonsense".utf8), path: path, expectedState: state), .ignored)
    }

    func test_makeState_isFreshAndURLSafe() {
        let a = OAuthCallback.makeState()
        let b = OAuthCallback.makeState()
        XCTAssertNotEqual(a, b)
        XCTAssertGreaterThanOrEqual(a.count, 43)
        XCTAssertEqual(a.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed), a)
    }
}
