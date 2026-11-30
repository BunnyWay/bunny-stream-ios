import XCTest
@testable import BunnyStreamPlayer

/// Request-mode CMCD must reach the CDN unchanged by the move to the shared RFC 8941 encoder.
final class CMCDHeaderBuilderTests: XCTestCase {

    // Without a player, bl=0 and the buffer is not starved; a new session is in startup.
    private func makeSession(_ streamType: CMCDSession.StreamType = .live) -> CMCDSession {
        CMCDSession(contentId: "stream-1", streamType: streamType)
    }

    func test_queryValue_matchesTheValueSentBeforeTheEncoderRefactor() {
        let session = makeSession()
        XCTAssertEqual(
            CMCDHeaderBuilder.queryValue(for: session, objectType: .video),
            "bl=0,cid=\"stream-1\",ot=v,sf=h,sid=\"\(session.sessionId)\",st=l,su,v=2"
        )
    }

    func test_queryValue_dropsStartupFlagOnceStartupCompletes() {
        let session = makeSession()
        session.markStartupComplete()
        XCTAssertEqual(
            CMCDHeaderBuilder.queryValue(for: session, objectType: .manifest),
            "bl=0,cid=\"stream-1\",ot=m,sf=h,sid=\"\(session.sessionId)\",st=l,v=2"
        )
    }

    func test_headers_groupKeysAndSkipEmptyStatusHeader() {
        let session = makeSession()
        let headers = CMCDHeaderBuilder.headers(for: session, objectType: .audio)
        XCTAssertEqual(headers["CMCD-Session"], "cid=\"stream-1\",sf=h,sid=\"\(session.sessionId)\",st=l,v=2")
        XCTAssertEqual(headers["CMCD-Request"], "bl=0,su")
        XCTAssertEqual(headers["CMCD-Object"], "ot=a")
        XCTAssertNil(headers["CMCD-Status"])
    }

    func test_staticSessionHeaders_onlyCarrySessionKeys() {
        let session = makeSession(.vod)
        XCTAssertEqual(
            CMCDHeaderBuilder.staticSessionHeaders(for: session),
            ["CMCD-Session": "cid=\"stream-1\",sf=h,sid=\"\(session.sessionId)\",st=v,v=2"]
        )
    }

    func test_appendingCMCDQuery_percentEncodesAndKeepsExistingQuery() {
        let url = URL(string: "https://cdn.example/live/playlist.m3u8?token=abc")!
        let result = CMCDHeaderBuilder.appendingCMCDQuery(to: url, value: "ot=m,sid=\"x\"")
        XCTAssertEqual(result.absoluteString, "https://cdn.example/live/playlist.m3u8?token=abc&CMCD=ot%3Dm%2Csid%3D%22x%22")
    }
}
