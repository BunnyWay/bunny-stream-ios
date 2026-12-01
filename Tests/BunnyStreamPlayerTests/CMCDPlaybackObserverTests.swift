import XCTest
@testable import BunnyStreamPlayer

/// A player's `ps` and `t` records: what they carry, when they go out and when they stop.
final class CMCDPlaybackObserverTests: XCTestCase {

    private var sent: [(record: CMCDEventRecord, urgent: Bool)] = []
    private var clock: Int64 = 1_732_000_000_000
    /// The observer holds its player weakly; the test keeps it alive, as the view would.
    private let player = MediaPlayer()

    override func tearDown() {
        CMCDConfiguration.isEventModeEnabled = false
        super.tearDown()
    }

    private func makeObserver(
        streamType: CMCDSession.StreamType = .vod,
        failure: CMCDFailure? = nil
    ) -> (CMCDPlaybackObserver, CMCDSession) {
        let session = CMCDSession(contentId: "video-1", streamType: streamType, sessionId: "sid-1")
        let observer = CMCDPlaybackObserver(
            player: player,
            session: session,
            send: { [unowned self] record, urgent in sent.append((record, urgent)) },
            now: { [unowned self] in clock },
            failure: failure.map { failure in { failure } }
        )
        return (observer, session)
    }

    private func facts(
        wantsToPlay: Bool = true,
        phase: CMCDPlayerFacts.Phase = .ready,
        isPlaying: Bool = false,
        hasStarted: Bool = true
    ) -> CMCDPlayerFacts {
        CMCDPlayerFacts(wantsToPlay: wantsToPlay, phase: phase, isPlaying: isPlaying, hasStarted: hasStarted)
    }

    // MARK: - ps

    func test_stateChange_sendsUrgentPlayStateRecord() {
        let (observer, _) = makeObserver()

        observer.update(with: facts(phase: .buffering, hasStarted: false))

        XCTAssertEqual(sent.count, 1)
        let record = sent[0].record
        XCTAssertTrue(sent[0].urgent)
        XCTAssertEqual(record.event, .playState)
        XCTAssertEqual(record.state, .starting)
        XCTAssertEqual(record.sessionId, "sid-1")
        XCTAssertEqual(record.contentId, "video-1")
        XCTAssertEqual(record.streamType, .vod)
        XCTAssertEqual(record.timestamp, clock)
        XCTAssertEqual(record.sequenceNumber, 1)
        XCTAssertEqual(record.bufferLengthMs, 0)
    }

    func test_liveSession_reportsLiveStreamType() {
        let (observer, _) = makeObserver(streamType: .live)
        observer.update(with: facts(isPlaying: true))
        XCTAssertEqual(sent.first?.record.streamType, .live)
    }

    func test_terminalState_isSentAtOnce() {
        let (observer, _) = makeObserver()
        observer.update(with: facts(isPlaying: true))
        clock += 10_000

        observer.update(with: facts(phase: .ended))

        XCTAssertEqual(sent.map(\.record.state), [.playing, .ended])
        XCTAssertEqual(sent.map(\.record.sequenceNumber), [1, 2])
    }

    func test_debouncedChange_isSentAfterItHeld() {
        let (observer, _) = makeObserver()
        observer.update(with: facts(isPlaying: true))
        let changedAt = clock + 1_000
        clock = changedAt

        observer.update(with: facts(wantsToPlay: false))
        clock += 600

        let sentAfterDebounce = expectation(description: "paused reported")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { sentAfterDebounce.fulfill() }
        wait(for: [sentAfterDebounce], timeout: 2)

        XCTAssertEqual(sent.map(\.record.state), [.playing, .paused])
        XCTAssertEqual(sent.last?.record.timestamp, changedAt)
    }

    // MARK: - Session continuity

    func test_newPlayerInTheSession_continuesFromTheReportedState() {
        let (first, session) = makeObserver(streamType: .live)
        first.update(with: facts(isPlaying: true))
        XCTAssertEqual(session.reportedState, .playing)

        let second = CMCDPlaybackObserver(
            player: player,
            session: session,
            send: { [unowned self] record, urgent in sent.append((record, urgent)) },
            now: { [unowned self] in clock }
        )
        // Still playing on the rebuilt player: nothing to report, and no fresh `s`.
        second.update(with: facts(isPlaying: true))
        second.sendHeartbeat()

        XCTAssertEqual(sent.map(\.record.event), [.playState, .timeInterval])
        XCTAssertEqual(sent.map(\.record.sequenceNumber), [1, 2])
    }

    // MARK: - e

    func test_fatalError_sendsPlayStateThenError_bothUrgent() {
        let (observer, _) = makeObserver(failure: CMCDFailure(errorCode: "CoreMediaErrorDomain:-12660", responseCode: 403))
        observer.update(with: facts(isPlaying: true))

        observer.update(with: CMCDPlayerFacts(wantsToPlay: true, phase: .ready, hasStarted: true, hasFailed: true))

        XCTAssertEqual(sent.map(\.record.event), [.playState, .playState, .error])
        XCTAssertEqual(sent.map(\.record.state), [.playing, .fatalError, .fatalError])
        XCTAssertEqual(sent.map(\.urgent), [true, true, true])
        XCTAssertEqual(sent.last?.record.errorCode, "CoreMediaErrorDomain:-12660")
        XCTAssertEqual(sent.last?.record.responseCode, 403)
        XCTAssertEqual(sent.map(\.record.sequenceNumber), [1, 2, 3])
        XCTAssertTrue(sent.last?.record.encoded.contains("ec=(\"CoreMediaErrorDomain:-12660\")") == true)
        XCTAssertTrue(sent.last?.record.encoded.contains("rc=403") == true)
    }

    func test_playStateRecords_carryNoErrorKeys() {
        let (observer, _) = makeObserver(failure: CMCDFailure(errorCode: "x", responseCode: 500))
        observer.update(with: facts(isPlaying: true))
        XCTAssertNil(sent.first?.record.errorCode)
        XCTAssertNil(sent.first?.record.responseCode)
    }

    // MARK: - bc

    func test_bitrateChange_sendsNewBitrate_butNotTheFirstOne() {
        let (observer, _) = makeObserver()
        observer.update(with: facts(isPlaying: true))

        observer.variantBitrateDidChange(toKbps: 2_500)
        observer.variantBitrateDidChange(toKbps: 2_500)
        observer.variantBitrateDidChange(toKbps: 5_000)

        XCTAssertEqual(sent.map(\.record.event), [.playState, .bitrateChange])
        XCTAssertEqual(sent.last?.record.bitrateKbps, 5_000)
        XCTAssertEqual(sent.last?.urgent, false)
        XCTAssertTrue(sent.last?.record.encoded.contains("br=(5000)") == true)
    }

    func test_bitrateChange_beforeTheFirstState_isNotSent() {
        let (observer, _) = makeObserver()
        observer.variantBitrateDidChange(toKbps: 2_500)
        observer.variantBitrateDidChange(toKbps: 5_000)
        XCTAssertTrue(sent.isEmpty)
    }

    // MARK: - t

    func test_heartbeat_carriesTheCurrentState_andIsNotUrgent() {
        let (observer, _) = makeObserver()
        observer.update(with: facts(isPlaying: true))
        clock += 30_000

        observer.sendHeartbeat()

        XCTAssertEqual(sent.count, 2)
        XCTAssertEqual(sent[1].record.event, .timeInterval)
        XCTAssertEqual(sent[1].record.state, .playing)
        XCTAssertFalse(sent[1].urgent)
        XCTAssertEqual(sent[1].record.sequenceNumber, 2)
    }

    func test_heartbeat_continuesWhilePaused() {
        let (observer, _) = makeObserver()
        observer.update(with: facts(wantsToPlay: false))

        observer.sendHeartbeat()

        XCTAssertEqual(sent.map(\.record.event), [.playState, .timeInterval])
        XCTAssertEqual(sent.last?.record.state, .paused)
    }

    func test_heartbeat_notSentBeforeTheFirstStateOrAfterTheEnd() {
        let (observer, _) = makeObserver()
        observer.sendHeartbeat()
        XCTAssertTrue(sent.isEmpty)

        observer.update(with: facts(phase: .ended))
        observer.sendHeartbeat()
        XCTAssertEqual(sent.map(\.record.event), [.playState])
    }

    // MARK: - Player wiring

    func test_player_reportsOnlyWhileEventModeIsOn() {
        let session = CMCDSession(contentId: "video-1", streamType: .vod)
        let player = MediaPlayer()
        player.attachCMCDSession(session, streamType: .vod)

        player.startCMCDEventReporting(pullZoneId: 1, videoLibraryId: 2)
        XCTAssertNil(player.cmcdPlaybackObserver)

        CMCDConfiguration.isEventModeEnabled = true
        player.startCMCDEventReporting(pullZoneId: 1, videoLibraryId: 2)
        XCTAssertNotNil(player.cmcdPlaybackObserver)

        player.stopCMCDEventReporting()
        XCTAssertNil(player.cmcdPlaybackObserver)
    }

    func test_roundingAndBitrates() {
        XCTAssertEqual(CMCDPlaybackObserver.roundedToHundred(21_349), 21_300)
        XCTAssertEqual(CMCDPlaybackObserver.roundedToHundred(21_350), 21_400)
        XCTAssertEqual(CMCDPlaybackObserver.kbps(2_500_400), 2_500)
        XCTAssertNil(CMCDPlaybackObserver.kbps(-1))
        XCTAssertNil(CMCDPlaybackObserver.kbps(.nan))
    }
}
