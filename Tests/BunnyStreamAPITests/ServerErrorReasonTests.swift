import XCTest

@testable import BunnyStreamAPI

final class ServerErrorReasonTests: XCTestCase {
  func testBunnyShapePrefersDataOverMessage() {
    let body = #"{"data":["Title cannot be null","Event may span at most 12 hours"],"success":false,"message":"Invalid request"}"#
    XCTAssertEqual(ServerErrorReason.parse(body), "Title cannot be null; Event may span at most 12 hours")
  }

  func testBunnyShapeWithoutDataUsesMessage() {
    XCTAssertEqual(ServerErrorReason.parse(#"{"success":false,"message":"Stream already ended"}"#), "Stream already ended")
    XCTAssertEqual(ServerErrorReason.parse(#"{"Message":"Upper-case message"}"#), "Upper-case message")
  }

  func testValidationProblemUsesErrors() {
    let body = #"{"title":"One or more validation errors occurred.","errors":{"$.b":["Second"],"$.a":["First"]}}"#
    XCTAssertEqual(ServerErrorReason.parse(body), "First; Second")
  }

  func testValidationProblemWithoutErrorsUsesTitle() {
    XCTAssertEqual(ServerErrorReason.parse(#"{"title":"Bad request"}"#), "Bad request")
  }

  func testShortPlainTextIsKept() {
    XCTAssertEqual(ServerErrorReason.parse("  Too many requests \n"), "Too many requests")
  }

  func testHTMLLongTextAndEmptyBodiesHaveNoReason() {
    XCTAssertNil(ServerErrorReason.parse("<html><body>502 Bad Gateway</body></html>"))
    XCTAssertNil(ServerErrorReason.parse(String(repeating: "x", count: ServerErrorReason.maxPlainTextLength + 1)))
    XCTAssertNil(ServerErrorReason.parse("   "))
    XCTAssertNil(ServerErrorReason.parse(#"{"detail":"teapot"}"#))
    XCTAssertNil(ServerErrorReason.parse(#"{"data":[],"message":"  "}"#))
  }
}
