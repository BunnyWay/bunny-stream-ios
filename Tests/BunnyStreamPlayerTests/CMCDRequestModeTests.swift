import XCTest
@testable import BunnyStreamPlayer

/// Request-mode CMCD as Bunny's CDN reads it: `st` is `v` or `l`, `su` marks urgent requests and
/// `bs` goes only on the first video segment after a stall.
final class CMCDRequestModeTests: XCTestCase {

    private func makeSession(_ streamType: CMCDSession.StreamType = .live) -> CMCDSession {
        CMCDSession(contentId: "video-id", streamType: streamType)
    }

    // MARK: - st

    func test_dvrLive_reportsLiveStreamType() {
        let player = MediaPlayer.makeLive(
            url: URL(string: "https://example.b-cdn.net/live/playlist.m3u8")!,
            seekableWindowSeconds: 3600,
            contentId: "video-id"
        )
        XCTAssertEqual(player.cmcdLoader?.session.streamType, .live)
    }

    func test_queryValue_streamTypes() {
        let request = CMCDRequestData(bufferLengthMs: 0, bufferStarved: false, startup: false)
        XCTAssertTrue(CMCDHeaderBuilder.queryValue(for: makeSession(.live), objectType: .video, request: request).contains("st=l"))
        XCTAssertTrue(CMCDHeaderBuilder.queryValue(for: makeSession(.vod), objectType: .video, request: request).contains("st=v"))
    }

    // MARK: - su

    func test_startup_setUntilPlaybackStarts() {
        let session = makeSession()
        XCTAssertTrue(session.flags(for: .manifest, phase: .idle).startup)
        XCTAssertTrue(session.flags(for: .video, phase: .buffering).startup)
        XCTAssertFalse(session.flags(for: .video, phase: .playing).startup)
    }

    func test_startup_notSetWhilePausedAfterStart() {
        let session = makeSession()
        _ = session.flags(for: .video, phase: .playing)
        XCTAssertFalse(session.flags(for: .manifest, phase: .idle).startup)
    }

    func test_startup_setAgainWhileRebuffering() {
        let session = makeSession()
        _ = session.flags(for: .video, phase: .playing)
        XCTAssertTrue(session.flags(for: .video, phase: .buffering).startup)
    }

    // MARK: - bs

    func test_bufferStarved_notSetDuringInitialLoad() {
        let session = makeSession()
        XCTAssertFalse(session.flags(for: .video, phase: .buffering).bufferStarved)
        XCTAssertFalse(session.flags(for: .video, phase: .playing).bufferStarved)
    }

    func test_bufferStarved_onlyOnFirstVideoSegmentAfterStall() {
        let session = makeSession()
        _ = session.flags(for: .video, phase: .playing)

        // The stall is seen on a playlist refresh; bs waits for the next video segment.
        XCTAssertFalse(session.flags(for: .manifest, phase: .buffering).bufferStarved)
        XCTAssertFalse(session.flags(for: .initSegment, phase: .buffering).bufferStarved)
        XCTAssertTrue(session.flags(for: .video, phase: .buffering).bufferStarved)
        // Still buffering: the same stall, already reported.
        XCTAssertFalse(session.flags(for: .video, phase: .buffering).bufferStarved)
        XCTAssertFalse(session.flags(for: .video, phase: .playing).bufferStarved)
    }

    func test_bufferStarved_setAgainForNextStall() {
        let session = makeSession()
        _ = session.flags(for: .video, phase: .playing)
        XCTAssertTrue(session.flags(for: .video, phase: .buffering).bufferStarved)
        _ = session.flags(for: .video, phase: .playing)

        XCTAssertTrue(session.flags(for: .video, phase: .buffering).bufferStarved)
    }

    func test_bufferStarved_latchedUntilVideoSegmentAfterRecovery() {
        let session = makeSession()
        _ = session.flags(for: .video, phase: .playing)
        _ = session.flags(for: .manifest, phase: .buffering)

        XCTAssertTrue(session.flags(for: .video, phase: .playing).bufferStarved)
        XCTAssertFalse(session.flags(for: .video, phase: .playing).bufferStarved)
    }

    // MARK: - Encoding

    func test_queryValue_sortedKeysWithFlags() {
        let request = CMCDRequestData(bufferLengthMs: 1200, bufferStarved: true, startup: true)
        let session = makeSession()
        XCTAssertEqual(
            CMCDHeaderBuilder.queryValue(for: session, objectType: .video, request: request),
            "bl=1200,bs,cid=\"video-id\",ot=v,sf=h,sid=\"\(session.sessionId)\",st=l,su"
        )
    }

    func test_queryValue_omitsFlagsWhenUnset() {
        let request = CMCDRequestData(bufferLengthMs: 0, bufferStarved: false, startup: false)
        let value = CMCDHeaderBuilder.queryValue(for: makeSession(), objectType: .manifest, request: request)
        XCTAssertFalse(value.contains("bs"))
        XCTAssertFalse(value.contains("su"))
    }

    func test_requestMode_isV1WithoutVersionKey() {
        let request = CMCDRequestData(bufferLengthMs: 0, bufferStarved: false, startup: false)
        let session = makeSession()
        XCTAssertFalse(CMCDHeaderBuilder.queryValue(for: session, objectType: .video, request: request).contains("v="))
        XCTAssertFalse(CMCDHeaderBuilder.headers(for: session, objectType: .video, request: request).values.contains { $0.contains("v=") })
        XCTAssertFalse(CMCDHeaderBuilder.staticSessionHeaders(for: session).values.contains { $0.contains("v=") })
    }

    // MARK: - br / d

    /// The keys of a payload, so `d` is not found inside `sid`.
    private func keys(_ value: String) -> Set<String> {
        Set(value.split(separator: ",").map { String($0.split(separator: "=").first ?? "") })
    }

    private func value(_ objectType: CMCDObjectType, bitrate: Int? = 5_000, duration: Int? = 4_000) -> String {
        var request = CMCDRequestData(bufferLengthMs: 0, bufferStarved: false, startup: false)
        request.bitrateKbps = bitrate
        request.objectDurationMs = duration
        return CMCDHeaderBuilder.queryValue(for: makeSession(), objectType: objectType, request: request)
    }

    func test_videoSegment_carriesBitrateAndDuration_inKeyOrder() {
        let session = makeSession()
        var request = CMCDRequestData(bufferLengthMs: 1200, bufferStarved: false, startup: false)
        request.bitrateKbps = 5_000
        request.objectDurationMs = 4_000
        XCTAssertEqual(
            CMCDHeaderBuilder.queryValue(for: session, objectType: .video, request: request),
            "bl=1200,br=5000,cid=\"video-id\",d=4000,ot=v,sf=h,sid=\"\(session.sessionId)\",st=l"
        )
    }

    func test_initSegment_carriesBitrateButNoDuration() {
        let value = value(.initSegment)
        XCTAssertTrue(value.contains("br=5000"))
        XCTAssertFalse(keys(value).contains("d"))
    }

    func test_audioSegment_carriesBitrateAndDuration() {
        let value = value(.audio)
        XCTAssertTrue(value.contains("br=5000"))
        XCTAssertTrue(value.contains("d=4000"))
    }

    func test_manifest_carriesNeitherBitrateNorDuration() {
        let keys = keys(value(.manifest))
        XCTAssertFalse(keys.contains("br"))
        XCTAssertFalse(keys.contains("d"))
    }

    func test_unknownOrZeroValues_areLeftOut() {
        XCTAssertTrue(keys(value(.video, bitrate: nil, duration: nil)).isDisjoint(with: ["br", "d"]))
        XCTAssertTrue(keys(value(.video, bitrate: 0, duration: 0)).isDisjoint(with: ["br", "d"]))
    }

    func test_headers_putBitrateAndDurationInTheObjectHeader() {
        var request = CMCDRequestData(bufferLengthMs: 0, bufferStarved: false, startup: false)
        request.bitrateKbps = 5_000
        request.objectDurationMs = 4_000
        let headers = CMCDHeaderBuilder.headers(for: makeSession(), objectType: .video, request: request)
        XCTAssertEqual(headers["CMCD-Object"], "br=5000,d=4000,ot=v")
    }

    // MARK: - mtp / rounding

    func test_throughputAndBufferLength_areRoundedToHundreds() {
        var request = CMCDRequestData(bufferLengthMs: 21_349, bufferStarved: false, startup: false)
        request.measuredThroughputKbps = 7_650
        let value = CMCDHeaderBuilder.queryValue(for: makeSession(), objectType: .manifest, request: request)
        XCTAssertTrue(value.hasPrefix("bl=21300,"))
        XCTAssertTrue(value.contains(",mtp=7700,"))
    }

    func test_throughput_goesOnEveryRequestOnceMeasured() {
        var request = CMCDRequestData(bufferLengthMs: 0, bufferStarved: false, startup: false)
        XCTAssertFalse(keys(CMCDHeaderBuilder.queryValue(for: makeSession(), objectType: .video, request: request)).contains("mtp"))
        request.measuredThroughputKbps = 3_000
        XCTAssertTrue(keys(CMCDHeaderBuilder.queryValue(for: makeSession(), objectType: .manifest, request: request)).contains("mtp"))
        let headers = CMCDHeaderBuilder.headers(for: makeSession(), objectType: .video, request: request)
        XCTAssertEqual(headers["CMCD-Request"], "bl=0,mtp=3000")
    }

    func test_headers_carryFlags() {
        let request = CMCDRequestData(bufferLengthMs: 500, bufferStarved: true, startup: true)
        let headers = CMCDHeaderBuilder.headers(for: makeSession(), objectType: .video, request: request)
        XCTAssertEqual(headers["CMCD-Request"], "bl=500,su")
        XCTAssertEqual(headers["CMCD-Status"], "bs")
    }
}
