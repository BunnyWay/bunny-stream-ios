import AVFoundation
import Foundation

/// Reports one player's playback as CMCD v2 event-mode records:
/// - `ps` (play state) on every debounced `sta` change, sent at once;
/// - `e` (error) right after the `ps` of a fatal error, with `ec` and `rc`, sent at once;
/// - `bc` (bitrate change) when the player switches to a variant with another bitrate;
/// - `t` (heartbeat) every 30 s while playback is active, paused included.
///
/// Observes the player itself (KVO on `timeControlStatus` and the item status, playhead jumps,
/// access log entries, and
/// ``MediaPlayer/state`` through ``playerStateDidChange()``), not its delegate, so the integrator's
/// delegate is left alone. Owned by the player: ``stop()`` it when the viewer leaves the player, so
/// beacons stop with playback.
///
/// All work runs on the main thread; ``start()`` and ``stop()`` may be called from any thread.
final class CMCDPlaybackObserver {
    static let heartbeatInterval: TimeInterval = 30

    private weak var player: MediaPlayer?
    private let session: CMCDSession
    private let send: (_ record: CMCDEventRecord, _ urgent: Bool) -> Void
    private let now: () -> Int64
    private let failure: (() -> CMCDFailure)?

    private lazy var tracker = CMCDStateTracker(initialState: session.reportedState) { [weak self] _, state, atMs in
        self?.stateDidChange(to: state, atMs: atMs)
    }

    private var isRunning = false
    private var observations: [NSKeyValueObservation] = []
    private var timeJumpObserver: NSObjectProtocol?
    private var accessLogObserver: NSObjectProtocol?
    /// The bitrate of the variant being played, in kbps; `nil` until the access log names one.
    private var variantBitrateKbps: Int?
    private var heartbeat: Timer?
    private var pendingTick: DispatchWorkItem?
    private var hasStarted = false
    private var isSeeking = false

    /// - Parameters:
    ///   - send: receives each record, and whether it should go out at once (`ps`).
    ///   - now: wall-clock time in ms since the Unix epoch.
    ///   - failure: the `ec` / `rc` of a fatal error; read from the player when `nil`.
    init(
        player: MediaPlayer,
        session: CMCDSession,
        send: @escaping (_ record: CMCDEventRecord, _ urgent: Bool) -> Void,
        now: @escaping () -> Int64 = CMCDPlaybackObserver.currentTimeMs,
        failure: (() -> CMCDFailure)? = nil
    ) {
        self.player = player
        self.session = session
        self.send = send
        self.now = now
        self.failure = failure
    }

    deinit {
        tearDown()
    }

    static func currentTimeMs() -> Int64 {
        Int64((Date().timeIntervalSince1970 * 1000).rounded())
    }

    /// The state the last `ps` reported; `nil` before the first one.
    var reportedState: CMCDPlayerState? { tracker.state }

    func start() {
        onMain { [self] in
            guard !isRunning, let player else { return }
            isRunning = true
            observations = [
                player.observe(\.timeControlStatus) { [weak self] _, _ in self?.playerStateDidChange() },
                player.observe(\.currentItem?.status) { [weak self] _, _ in self?.playerStateDidChange() }
            ]
            timeJumpObserver = NotificationCenter.default.addObserver(
                forName: AVPlayerItem.timeJumpedNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                self?.playheadDidJump(item: notification.object as? AVPlayerItem)
            }
            accessLogObserver = NotificationCenter.default.addObserver(
                forName: AVPlayerItem.newAccessLogEntryNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                self?.accessLogDidChange(item: notification.object as? AVPlayerItem)
            }
            let timer = Timer(timeInterval: Self.heartbeatInterval, repeats: true) { [weak self] _ in
                self?.sendHeartbeat()
            }
            RunLoop.main.add(timer, forMode: .common)
            heartbeat = timer
            // Deferred, so a play() right after the player is built counts as the start: the
            // session opens with `s`, not with a `d` that lasts a few milliseconds.
            DispatchQueue.main.async { [weak self] in self?.update() }
        }
    }

    /// Stops reporting. Records already handed to the reporter still go out.
    func stop() {
        onMain { [self] in tearDown() }
    }

    /// Re-reads the player. Called by the player whenever its ``MediaPlayer/state`` changes.
    func playerStateDidChange() {
        onMain { [self] in update() }
    }

    // MARK: - Internal, for tests

    /// Feeds facts as if read from the player.
    func update(with facts: CMCDPlayerFacts) {
        schedule(tracker.onFacts(facts, nowMs: now()))
    }

    /// The player now plays a variant of `kbps`. The first bitrate is where playback starts, not a
    /// change; any other one is a `bc` record carrying the new bitrate.
    func variantBitrateDidChange(toKbps kbps: Int) {
        let previous = variantBitrateKbps
        variantBitrateKbps = kbps
        guard let previous, previous != kbps, let state = tracker.state else { return }
        emit(.bitrateChange, state: state, atMs: now(), urgent: false, bitrateKbps: kbps)
    }

    /// The 30 s heartbeat: a `t` record while a playback is active.
    func sendHeartbeat() {
        guard let state = tracker.state, !state.isTerminal else { return }
        emit(.timeInterval, state: state, atMs: now(), urgent: false)
    }
}

// MARK: - Player facts

private extension CMCDPlaybackObserver {
    func update() {
        guard isRunning, let player else { return }
        update(with: facts(of: player))
    }

    func facts(of player: MediaPlayer) -> CMCDPlayerFacts {
        let item = player.currentItem
        let status = player.timeControlStatus
        let isPlaying = status == .playing
        if isPlaying { hasStarted = true }

        var hasFailed = item?.status == .failed
        var hasEnded = false
        switch player.state {
        case .failed: hasFailed = true
        case .ended: hasEnded = true
        default: break
        }

        let phase: CMCDPlayerFacts.Phase
        if hasEnded {
            phase = .ended
        } else if let item {
            let isLoaded = item.status == .readyToPlay
            phase = !isLoaded || status == .waitingToPlayAtSpecifiedRate ? .buffering : .ready
        } else {
            phase = .idle
        }
        // A seek inside the buffer never waits for data, so "seeking" lasts only while it does.
        if phase != .buffering { isSeeking = false }

        return CMCDPlayerFacts(
            wantsToPlay: status != .paused || player.playWhenReady,
            phase: phase,
            isPlaying: isPlaying,
            isSeeking: isSeeking,
            hasStarted: hasStarted,
            hasFailed: hasFailed
        )
    }

    func stateDidChange(to state: CMCDPlayerState, atMs: Int64) {
        session.reportedState = state
        emit(.playState, state: state, atMs: atMs, urgent: true)
        guard state == .fatalError else { return }
        let details = failure?() ?? player?.cmcdFailure ?? CMCDFailure()
        emit(.error, state: state, atMs: atMs, urgent: true, failure: details)
    }

    func accessLogDidChange(item: AVPlayerItem?) {
        guard isRunning, let item, item === player?.currentItem,
              let event = item.accessLog()?.events.last,
              let kbps = Self.kbps(event.indicatedBitrate) else { return }
        variantBitrateDidChange(toKbps: kbps)
    }

    func playheadDidJump(item: AVPlayerItem?) {
        guard isRunning, let player, item === player.currentItem else { return }
        // Before the first frame a jump is the item settling on its start position (the live edge),
        // not a viewer's seek.
        guard hasStarted else { return }
        isSeeking = true
        update()
    }

    func schedule(_ delayMs: Int64?) {
        pendingTick?.cancel()
        pendingTick = nil
        guard let delayMs else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            schedule(tracker.onTick(nowMs: now()))
        }
        pendingTick = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Int(delayMs)), execute: work)
    }

    func tearDown() {
        isRunning = false
        observations.forEach { $0.invalidate() }
        observations = []
        timeJumpObserver.map(NotificationCenter.default.removeObserver)
        timeJumpObserver = nil
        accessLogObserver.map(NotificationCenter.default.removeObserver)
        accessLogObserver = nil
        heartbeat?.invalidate()
        heartbeat = nil
        pendingTick?.cancel()
        pendingTick = nil
    }

    func onMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }
}

// MARK: - Records

private extension CMCDPlaybackObserver {
    func emit(
        _ event: CMCDEventType,
        state: CMCDPlayerState,
        atMs: Int64,
        urgent: Bool,
        bitrateKbps: Int? = nil,
        failure: CMCDFailure? = nil
    ) {
        var record = CMCDEventRecord(
            event: event,
            timestamp: atMs,
            sessionId: session.sessionId,
            contentId: session.contentId,
            state: state,
            streamType: session.reportedStreamType
        )
        record.sequenceNumber = session.nextSequenceNumber()
        if let player {
            let seconds = player.currentTime().seconds
            if seconds.isFinite { record.playheadMs = Int((seconds * 1000).rounded()) }
            record.bufferLengthMs = Self.roundedToHundred(session.bufferLengthMs)
            if let access = player.currentItem?.accessLog()?.events.last {
                record.bitrateKbps = Self.kbps(access.indicatedBitrate)
                record.measuredThroughputKbps = Self.kbps(access.observedBitrate).map(Self.roundedToHundred)
            }
        }
        if let bitrateKbps { record.bitrateKbps = bitrateKbps }
        record.errorCode = failure?.errorCode
        record.responseCode = failure?.responseCode
        send(record, urgent)
    }
}

extension CMCDPlaybackObserver {
    /// CTA-5004 rounds `bl` to 100 ms and `mtp` to 100 kbps.
    static func roundedToHundred(_ value: Int) -> Int {
        (max(0, value) + 50) / 100 * 100
    }

    /// Bits per second from an access log entry, as kbps; `nil` when the log has no value.
    static func kbps(_ bitsPerSecond: Double) -> Int? {
        guard bitsPerSecond.isFinite, bitsPerSecond > 0 else { return nil }
        return Int((bitsPerSecond / 1000).rounded())
    }
}
