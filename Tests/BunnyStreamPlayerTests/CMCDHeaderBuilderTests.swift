import XCTest
@testable import BunnyStreamPlayer

/// Request-mode CMCD (v1, no `v` key) as encoded by the shared RFC 8941 encoder.
final class CMCDHeaderBuilderTests: XCTestCase {

    private let startup = CMCDRequestData(bufferLengthMs: 0, bufferStarved: false, startup: true)
    private let steady = CMCDRequestData(bufferLengthMs: 0, bufferStarved: false, startup: false)

    private func makeSession(_ streamType: CMCDSession.StreamType = .live) -> CMCDSession {
        CMCDSession(contentId: "stream-1", streamType: streamType)
    }

    func test_queryValue_duringStartup() {
        let session = makeSession()
        XCTAssertEqual(
            CMCDHeaderBuilder.queryValue(for: session, objectType: .video, request: startup),
            "bl=0,cid=\"stream-1\",ot=v,sf=h,sid=\"\(session.sessionId)\",st=l,su"
        )
    }

    func test_queryValue_withoutStartupFlag() {
        let session = makeSession()
        XCTAssertEqual(
            CMCDHeaderBuilder.queryValue(for: session, objectType: .manifest, request: steady),
            "bl=0,cid=\"stream-1\",ot=m,sf=h,sid=\"\(session.sessionId)\",st=l"
        )
    }

    func test_headers_groupKeysAndSkipEmptyStatusHeader() {
        let session = makeSession()
        let headers = CMCDHeaderBuilder.headers(for: session, objectType: .audio, request: startup)
        XCTAssertEqual(headers["CMCD-Session"], "cid=\"stream-1\",sf=h,sid=\"\(session.sessionId)\",st=l")
        XCTAssertEqual(headers["CMCD-Request"], "bl=0,su")
        XCTAssertEqual(headers["CMCD-Object"], "ot=a")
        XCTAssertNil(headers["CMCD-Status"])
    }

    func test_staticSessionHeaders_onlyCarrySessionKeys() {
        let session = makeSession(.vod)
        XCTAssertEqual(
            CMCDHeaderBuilder.staticSessionHeaders(for: session),
            ["CMCD-Session": "cid=\"stream-1\",sf=h,sid=\"\(session.sessionId)\",st=v"]
        )
    }

    func test_appendingCMCDQuery_percentEncodesAndKeepsExistingQuery() {
        let url = URL(string: "https://cdn.example/live/playlist.m3u8?token=abc")!
        let result = CMCDHeaderBuilder.appendingCMCDQuery(to: url, value: "ot=m,sid=\"x\"")
        XCTAssertEqual(result.absoluteString, "https://cdn.example/live/playlist.m3u8?token=abc&CMCD=ot%3Dm%2Csid%3D%22x%22")
    }
}
