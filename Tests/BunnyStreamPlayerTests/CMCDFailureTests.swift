import XCTest
@testable import BunnyStreamPlayer

/// `ec` names the root cause of a fatal error; `rc` is an HTTP error status when there is one.
final class CMCDFailureTests: XCTestCase {

    func test_errorCode_usesTheInnermostWrappedError() {
        let coreMedia = NSError(domain: "CoreMediaErrorDomain", code: -12660)
        let avFoundation = NSError(domain: AVFoundationErrorDomainName, code: -11800, userInfo: [NSUnderlyingErrorKey: coreMedia])
        XCTAssertEqual(CMCDFailure.errorCode(for: avFoundation), "CoreMediaErrorDomain:-12660")
    }

    func test_errorCode_ofAPlainError() {
        XCTAssertEqual(CMCDFailure.errorCode(for: URLError(.notConnectedToInternet)), "NSURLErrorDomain:-1009")
    }

    func test_errorCode_namesSDKErrorsByCase() {
        XCTAssertEqual(CMCDFailure.errorCode(for: VideoPlayerError.notAvailable), "VideoPlayerError.notAvailable")
    }

    func test_errorCode_nilWithoutError() {
        XCTAssertNil(CMCDFailure.errorCode(for: nil))
    }

    func test_httpStatus_takesTheFirstHTTPErrorStatus() {
        XCTAssertEqual(CMCDFailure.httpStatus(nil, 403, 404), 403)
        // CoreMedia's own codes in the error log are not HTTP statuses.
        XCTAssertEqual(CMCDFailure.httpStatus(nil, nil, -12938), nil)
        XCTAssertEqual(CMCDFailure.httpStatus(200, 503), 503)
        XCTAssertNil(CMCDFailure.httpStatus())
    }

    private let AVFoundationErrorDomainName = "AVFoundationErrorDomain"
}
