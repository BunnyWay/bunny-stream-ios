import XCTest
@testable import BunnyStreamPlayer

/// The playlists a live player loads must tell each segment request its duration (`d`) and the
/// bitrate of its variant (`br`).
final class CMCDSegmentIndexTests: XCTestCase {

    private let masterURL = URL(string: "https://vz-1.b-cdn.net/live/stream/playlist.m3u8?token=abc")!
    private let mediaURL = URL(string: "https://vz-1.b-cdn.net/live/stream/1080p/video.m3u8")!

    private let master = """
    #EXTM3U
    #EXT-X-VERSION:6
    #EXT-X-STREAM-INF:AVERAGE-BANDWIDTH=4000000,BANDWIDTH=5000000,CODECS="avc1.640028,mp4a.40.2",RESOLUTION=1920x1080
    1080p/video.m3u8
    #EXT-X-STREAM-INF:BANDWIDTH=1200400,RESOLUTION=640x360,CODECS="avc1.64001e,mp4a.40.2"
    360p/video.m3u8
    #EXT-X-I-FRAME-STREAM-INF:BANDWIDTH=90000,URI="1080p/iframes.m3u8"
    """

    private let media = """
    #EXTM3U
    #EXT-X-TARGETDURATION:4
    #EXT-X-MAP:URI="init.mp4"
    #EXTINF:4.000,
    segment_100.m4s
    #EXTINF:3.9995,live
    segment_101.m4s
    #EXTINF:2.002,
    https://other.b-cdn.net/live/segment_102.m4s
    """

    // MARK: - Parsing

    func test_master_mapsVariantsToPeakBandwidthInKbps() {
        let parsed = CMCDSegmentIndex.parse(master, baseURL: masterURL)
        XCTAssertEqual(parsed.variantBitrates, [
            "https://vz-1.b-cdn.net/live/stream/1080p/video.m3u8": 5_000,
            "https://vz-1.b-cdn.net/live/stream/360p/video.m3u8": 1_200
        ])
        XCTAssertTrue(parsed.segments.isEmpty)
    }

    func test_media_mapsSegmentsToDurationAndPlaylist() {
        let parsed = CMCDSegmentIndex.parse(media, baseURL: mediaURL)
        XCTAssertEqual(parsed.segments.map(\.url), [
            "https://vz-1.b-cdn.net/live/stream/1080p/init.mp4",
            "https://vz-1.b-cdn.net/live/stream/1080p/segment_100.m4s",
            "https://vz-1.b-cdn.net/live/stream/1080p/segment_101.m4s",
            "https://other.b-cdn.net/live/segment_102.m4s"
        ])
        XCTAssertEqual(parsed.segments.map(\.segment.durationMs), [nil, 4_000, 4_000, 2_002])
        XCTAssertEqual(Set(parsed.segments.map(\.segment.playlist)), [CMCDSegmentIndex.key(for: mediaURL)])
    }

    func test_byteRangeSegments_haveNoDuration() {
        let playlist = """
        #EXTM3U
        #EXTINF:4.0,
        #EXT-X-BYTERANGE:1000@0
        video.mp4
        #EXTINF:4.0,
        video2.m4s
        """
        let parsed = CMCDSegmentIndex.parse(playlist, baseURL: mediaURL)
        XCTAssertEqual(parsed.segments.map(\.segment.durationMs), [nil, 4_000])
    }

    func test_attribute_matchesWholeNamesAndQuotedValues() {
        let line = #"#EXT-X-STREAM-INF:AVERAGE-BANDWIDTH=1,CODECS="a,b",BANDWIDTH=2,NAME="x""#
        XCTAssertEqual(CMCDSegmentIndex.attribute("BANDWIDTH", in: line), "2")
        XCTAssertEqual(CMCDSegmentIndex.attribute("CODECS", in: line), "a,b")
        XCTAssertEqual(CMCDSegmentIndex.attribute("NAME", in: line), "x")
        XCTAssertNil(CMCDSegmentIndex.attribute("RESOLUTION", in: line))
    }

    // MARK: - Lookup

    func test_segmentRequest_findsDurationAndVariantBitrate() {
        let index = CMCDSegmentIndex()
        index.record(playlist: master, url: masterURL)
        index.record(playlist: media, url: mediaURL)

        let segment = URL(string: "https://vz-1.b-cdn.net/live/stream/1080p/segment_101.m4s")!
        XCTAssertEqual(index.durationMs(for: segment), 4_000)
        XCTAssertEqual(index.bitrateKbps(for: segment), 5_000)

        let initSegment = URL(string: "https://vz-1.b-cdn.net/live/stream/1080p/init.mp4")!
        XCTAssertNil(index.durationMs(for: initSegment))
        XCTAssertEqual(index.bitrateKbps(for: initSegment), 5_000)
    }

    func test_unknownSegmentOrMissingMaster_returnsNil() {
        let index = CMCDSegmentIndex()
        index.record(playlist: media, url: mediaURL)
        XCTAssertNil(index.bitrateKbps(for: URL(string: "https://vz-1.b-cdn.net/live/stream/1080p/segment_100.m4s")!))
        XCTAssertNil(index.durationMs(for: URL(string: "https://vz-1.b-cdn.net/live/stream/1080p/segment_999.m4s")!))
    }

    func test_requestURL_afterTheLoadersSchemeRewrite_matchesTheIndexedURI() {
        let index = CMCDSegmentIndex()
        index.record(playlist: media, url: mediaURL)

        // The loader hands AVPlayer `bunnycmcd://…` and restores `https` before the request.
        let rewritten = CMCDResourceLoader.rewrite(CMCDSegmentIndex.resolve("segment_100.m4s", against: mediaURL))
        XCTAssertEqual(rewritten.scheme, "bunnycmcd")
        var components = URLComponents(url: rewritten, resolvingAgainstBaseURL: false)!
        components.scheme = "https"

        XCTAssertEqual(index.durationMs(for: components.url!), 4_000)
    }

    func test_oldestSegments_areEvictedPastTheLimit() {
        let index = CMCDSegmentIndex(maxSegments: 2)
        index.record(playlist: media, url: mediaURL)

        XCTAssertNil(index.durationMs(for: URL(string: "https://vz-1.b-cdn.net/live/stream/1080p/segment_100.m4s")!))
        XCTAssertEqual(index.durationMs(for: URL(string: "https://vz-1.b-cdn.net/live/stream/1080p/segment_101.m4s")!), 4_000)
        XCTAssertEqual(index.durationMs(for: URL(string: "https://other.b-cdn.net/live/segment_102.m4s")!), 2_002)
    }

    func test_liveRefresh_addsNewSegmentsAndKeepsKnownOnes() {
        let index = CMCDSegmentIndex()
        index.record(playlist: media, url: mediaURL)
        index.record(playlist: "#EXTM3U\n#EXTINF:6.0,\nsegment_103.m4s", url: mediaURL)

        XCTAssertEqual(index.durationMs(for: URL(string: "https://vz-1.b-cdn.net/live/stream/1080p/segment_100.m4s")!), 4_000)
        XCTAssertEqual(index.durationMs(for: URL(string: "https://vz-1.b-cdn.net/live/stream/1080p/segment_103.m4s")!), 6_000)
    }
}
