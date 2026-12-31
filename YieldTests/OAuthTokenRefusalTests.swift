import XCTest
@testable import Yield

/// `OAuthTokenRefusal.isInvalidGrant` decides whether a failed token
/// refresh ends the sign-in. Only a refusal of the token itself may:
/// signing someone out over a server hiccup would be worse than the
/// stale sign-in this exists to fix.
final class OAuthTokenRefusalTests: XCTestCase {

    private func isInvalidGrant(_ status: Int, _ body: String) -> Bool {
        OAuthTokenRefusal.isInvalidGrant(status: status, body: Data(body.utf8))
    }

    /// RFC 6749 §5.2, and what Google sends for a revoked or expired
    /// refresh token.
    func test_400InvalidGrant_isARefusal() {
        XCTAssertTrue(isInvalidGrant(400, #"{"error": "invalid_grant", "error_description": "Token has been expired or revoked."}"#))
    }

    func test_401_isARefusal() {
        XCTAssertTrue(isInvalidGrant(401, ""))
        XCTAssertTrue(isInvalidGrant(401, #"{"error": "invalid_token"}"#))
    }

    /// Other 400s are about the request, not the token.
    func test_other400s_areNot() {
        XCTAssertFalse(isInvalidGrant(400, #"{"error": "invalid_request"}"#))
        XCTAssertFalse(isInvalidGrant(400, #"{"error": "invalid_client"}"#))
        XCTAssertFalse(isInvalidGrant(400, ""))
        XCTAssertFalse(isInvalidGrant(400, "<html>Bad Request</html>"))
        XCTAssertFalse(isInvalidGrant(400, #"{"error": {"code": 400}}"#))
    }

    func test_serverTroubleAndRateLimits_areNot() {
        XCTAssertFalse(isInvalidGrant(500, #"{"error": "invalid_grant"}"#))
        XCTAssertFalse(isInvalidGrant(503, ""))
        XCTAssertFalse(isInvalidGrant(429, ""))
        XCTAssertFalse(isInvalidGrant(403, ""))
    }
}
