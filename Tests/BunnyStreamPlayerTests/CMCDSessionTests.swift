import XCTest
import AVFoundation
@testable import BunnyStreamPlayer

/// One `sid` per viewing: a live stream's rebuilt players and its recording report under the
/// session the controller created, and `sn` counts every record across them.
final class CMCDSessionTests: XCTestCase {

    private let liveURL = URL(string: "https://cdn.example/live/playlist.m3u8")!

    private func video(guid: String = "stream-1") -> Video {
        Video(
            guid: guid,
            chaptersList: nil,
            moments: [],
            thumbnailCount: 0,
            width: 0,
            height: 0,
            length: 0,
            captions: [],
            libraryId: 1,
            resolutions: [.auto],
            seekPath: nil,
            playlistUrl: "https://cdn.example/vod/playlist.m3u8"
        )
    }

    // MARK: - Sequence number

    func test_sequenceNumber_startsAtZeroAndIncrements() {
        let session = CMCDSession(contentId: "c", streamType: .vod)
        XCTAssertEqual(session.nextSequenceNumber(), 1)
        XCTAssertEqual(session.nextSequenceNumber(), 2)
        XCTAssertEqual(session.nextSequenceNumber(), 3)
    }

    func test_sequenceNumber_isUniqueUnderConcurrentAccess() {
        let session = CMCDSession(contentId: "c", streamType: .live)
        let lock = NSLock()
        var numbers: [Int] = []
        DispatchQueue.concurrentPerform(iterations: 1_000) { _ in
            let number = session.nextSequenceNumber()
            lock.withLock { numbers.append(number) }
        }
        XCTAssertEqual(numbers.sorted(), Array(1...1_000))
    }

    // MARK: - Stream type

    func test_reportedStreamType() {
        XCTAssertEqual(CMCDSession(contentId: "c", streamType: .live).reportedStreamType, .live)
        XCTAssertEqual(CMCDSession(contentId: "c", streamType: .vod).reportedStreamType, .vod)
    }

    func test_attach_switchesStreamTypeAndRestartsStartup() {
        let session = CMCDSession(contentId: "c", streamType: .live)
        _ = session.flags(for: .video, phase: .playing)
        let player = AVPlayer()

        session.attach(to: player, streamType: .vod)

        XCTAssertEqual(session.streamType, .vod)
        XCTAssertTrue(session.flags(for: .manifest, phase: .idle).startup)
        XCTAssertTrue(session.player === player)
    }

    // MARK: - Sharing across players

    func test_liveAndRecordingPlayers_shareOneSession() {
        let session = CMCDSession(contentId: "stream-1", streamType: .live)

        let live = MediaPlayer.makeLive(url: liveURL, seekableWindowSeconds: 30, cmcdSession: session)
        XCTAssertTrue(live.cmcdSession === session)
        // DVR live is still `st=l`: Bunny's CDN rejects `e`.
        XCTAssertEqual(session.streamType, .live)
        XCTAssertTrue(session.player === live)

        let recording = MediaPlayer.make(video: video(), cmcdSession: session)
        XCTAssertTrue(recording.cmcdSession === session)
        XCTAssertEqual(session.streamType, .vod)
        XCTAssertTrue(session.player === recording)
    }

    func test_recordingFallbackPlayer_keepsTheSessionAsVOD() {
        let session = CMCDSession(contentId: "stream-1", streamType: .live)
        let fallback = MediaPlayer(liveURL: liveURL, cmcdSession: session, streamType: .vod)
        XCTAssertTrue(fallback.cmcdSession === session)
        XCTAssertEqual(session.reportedStreamType, .vod)
    }

    func test_make_withoutSession_createsAVODSessionForTheVideo() {
        let player = MediaPlayer.make(video: video(guid: "video-9"))
        XCTAssertEqual(player.cmcdSession?.contentId, "video-9")
        XCTAssertEqual(player.cmcdSession?.streamType, .vod)
        XCTAssertTrue(player.cmcdSession?.player === player)
    }

}
