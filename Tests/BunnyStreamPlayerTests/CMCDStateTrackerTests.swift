import XCTest
@testable import BunnyStreamPlayer

/// `sta` must follow the same rules as the Android SDK: derived from player facts, debounced 500 ms,
/// terminal states at once.
final class CMCDStateTrackerTests: XCTestCase {

    private var reported: [(from: CMCDPlayerState?, to: CMCDPlayerState, at: Int64)] = []

    private func makeTracker() -> CMCDStateTracker {
        CMCDStateTracker { [unowned self] from, to, at in reported.append((from, to, at)) }
    }

    private func facts(
        wantsToPlay: Bool = true,
        phase: CMCDPlayerFacts.Phase = .ready,
        isPlaying: Bool = false,
        isSeeking: Bool = false,
        hasStarted: Bool = true,
        hasFailed: Bool = false
    ) -> CMCDPlayerFacts {
        CMCDPlayerFacts(
            wantsToPlay: wantsToPlay,
            phase: phase,
            isPlaying: isPlaying,
            isSeeking: isSeeking,
            hasStarted: hasStarted,
            hasFailed: hasFailed
        )
    }

    // MARK: - Mapping

    func test_derive() {
        XCTAssertEqual(CMCDStateTracker.derive(facts(hasFailed: true)), .fatalError)
        XCTAssertEqual(CMCDStateTracker.derive(facts(phase: .ended, isSeeking: true)), .ended)
        XCTAssertEqual(CMCDStateTracker.derive(facts(phase: .buffering, isSeeking: true)), .seeking)
        XCTAssertEqual(CMCDStateTracker.derive(facts(phase: .buffering, hasStarted: false)), .starting)
        XCTAssertEqual(CMCDStateTracker.derive(facts(wantsToPlay: false, phase: .buffering, hasStarted: false)), .preloading)
        XCTAssertEqual(CMCDStateTracker.derive(facts(isPlaying: true)), .playing)
        XCTAssertEqual(CMCDStateTracker.derive(facts(phase: .buffering)), .rebuffering)
        XCTAssertEqual(CMCDStateTracker.derive(facts(wantsToPlay: false, phase: .buffering)), .paused)
        XCTAssertEqual(CMCDStateTracker.derive(facts(wantsToPlay: false)), .paused)
    }

    // MARK: - Reporting

    func test_firstState_isReportedAtOnce() {
        let tracker = makeTracker()
        XCTAssertNil(tracker.onFacts(facts(phase: .buffering, hasStarted: false), nowMs: 100))
        XCTAssertEqual(reported.map(\.to), [.starting])
        XCTAssertNil(reported.first?.from)
        XCTAssertEqual(reported.first?.at, 100)
    }

    func test_playerWithoutItem_reportsNothing() {
        let tracker = makeTracker()
        XCTAssertNil(tracker.onFacts(facts(phase: .idle, hasStarted: false), nowMs: 0))
        XCTAssertTrue(reported.isEmpty)
        XCTAssertNil(tracker.state)
    }

    func test_change_isReportedOnceItHeldForTheDebounce_withItsStartTime() {
        let tracker = makeTracker()
        tracker.onFacts(facts(phase: .buffering, hasStarted: false), nowMs: 0)

        XCTAssertEqual(tracker.onFacts(facts(isPlaying: true), nowMs: 1_000), 500)
        XCTAssertEqual(tracker.onTick(nowMs: 1_200), 300)
        XCTAssertNil(tracker.onTick(nowMs: 1_500))

        XCTAssertEqual(reported.map(\.to), [.starting, .playing])
        XCTAssertEqual(reported.last?.from, .starting)
        XCTAssertEqual(reported.last?.at, 1_000)
    }

    func test_blip_isNotReported() {
        let tracker = makeTracker()
        tracker.onFacts(facts(isPlaying: true), nowMs: 0)

        tracker.onFacts(facts(phase: .buffering), nowMs: 1_000)
        XCTAssertNil(tracker.onFacts(facts(isPlaying: true), nowMs: 1_200))
        XCTAssertNil(tracker.onTick(nowMs: 2_000))

        XCTAssertEqual(reported.map(\.to), [.playing])
    }

    func test_terminalStates_skipTheDebounce() {
        let tracker = makeTracker()
        tracker.onFacts(facts(isPlaying: true), nowMs: 0)

        XCTAssertNil(tracker.onFacts(facts(phase: .ended), nowMs: 1_000))
        XCTAssertEqual(reported.map(\.to), [.playing, .ended])

        XCTAssertNil(tracker.onFacts(facts(hasFailed: true), nowMs: 1_100))
        XCTAssertEqual(reported.map(\.to), [.playing, .ended, .fatalError])
    }

    func test_pendingState_replacedByAnother_restartsTheDebounce() {
        let tracker = makeTracker()
        tracker.onFacts(facts(isPlaying: true), nowMs: 0)

        tracker.onFacts(facts(phase: .buffering, isSeeking: true), nowMs: 1_000)
        XCTAssertEqual(tracker.onFacts(facts(wantsToPlay: false), nowMs: 1_300), 500)
        XCTAssertNil(tracker.onTick(nowMs: 1_800))

        XCTAssertEqual(reported.map(\.to), [.playing, .paused])
        XCTAssertEqual(reported.last?.at, 1_300)
    }
}
