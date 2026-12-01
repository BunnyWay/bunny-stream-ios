import Foundation

/// The player facts ``CMCDStateTracker`` derives `sta` from. Plain values, so the mapping is
/// testable without a player.
struct CMCDPlayerFacts: Equatable {
    enum Phase: Equatable {
        /// No item, or an item that has not loaded yet.
        case idle
        /// Waiting for data.
        case buffering
        case ready
        case ended
    }

    /// Whether playback was requested (not paused by the user or the app).
    var wantsToPlay: Bool
    var phase: Phase
    /// Whether the playhead is advancing.
    var isPlaying = false
    /// Whether a seek is in flight: set when the playhead jumps, cleared once the player is no
    /// longer buffering for it.
    var isSeeking = false
    /// Whether playback has advanced at least once in this session. Before that a stall is the
    /// start, after it a stall is a rebuffer.
    var hasStarted = false
    /// Whether the player reported a fatal error.
    var hasFailed = false
}

/// Maps player facts to CMCD `sta` and reports changes, debounced.
///
/// A new state is reported only once it has held for `debounceMs`, so a rebuffer of a few frames or
/// a pause-play double tap does not become two events. `f` and `e` are terminal and reported at
/// once, as is the first state. The time passed to `onStateChange` is when the state began, not
/// when the debounce let it through.
///
/// Mirrors the Android SDK's `CmcdStateTracker`, so both platforms report the same states.
/// Not thread-safe: call it from one thread (the main thread).
final class CMCDStateTracker {
    static let defaultDebounceMs: Int64 = 500

    /// The last reported state; `nil` until the first report.
    private(set) var state: CMCDPlayerState?

    private let debounceMs: Int64
    private let onStateChange: (_ from: CMCDPlayerState?, _ to: CMCDPlayerState, _ atMs: Int64) -> Void
    private var pending: CMCDPlayerState?
    private var pendingSinceMs: Int64 = 0

    /// - Parameter initialState: the state already reported in this session, by an earlier player.
    init(
        initialState: CMCDPlayerState? = nil,
        debounceMs: Int64 = CMCDStateTracker.defaultDebounceMs,
        onStateChange: @escaping (_ from: CMCDPlayerState?, _ to: CMCDPlayerState, _ atMs: Int64) -> Void
    ) {
        self.state = initialState
        self.debounceMs = debounceMs
        self.onStateChange = onStateChange
    }

    /// Feeds the current player facts. Returns the delay in ms after which ``onTick(nowMs:)`` should
    /// be called to report a pending state, or `nil` when nothing is pending.
    @discardableResult
    func onFacts(_ facts: CMCDPlayerFacts, nowMs: Int64) -> Int64? {
        // A player that has no item loaded yet has no playback to report: without this the session
        // would open with a "preloading" that lasts until the item loads a moment later.
        if state == nil, facts.phase == .idle, !facts.hasFailed { return nil }
        let derived = Self.derive(facts)
        if derived == state {
            // Back to the reported state before the debounce ran out: the change was a blip.
            pending = nil
            return nil
        }
        if derived != pending {
            pending = derived
            pendingSinceMs = nowMs
        }
        if state == nil || derived.isTerminal {
            commit()
            return nil
        }
        return flushOrDelay(nowMs: nowMs)
    }

    /// Reports the pending state if it has held long enough; returns the remaining delay, if any.
    @discardableResult
    func onTick(nowMs: Int64) -> Int64? {
        pending == nil ? nil : flushOrDelay(nowMs: nowMs)
    }

    /// The `sta` for a set of player facts. Order matters: the first match wins.
    static func derive(_ facts: CMCDPlayerFacts) -> CMCDPlayerState {
        if facts.hasFailed { return .fatalError }
        if facts.phase == .ended { return .ended }
        if facts.isSeeking { return .seeking }
        if !facts.hasStarted { return facts.wantsToPlay ? .starting : .preloading }
        if facts.isPlaying { return .playing }
        if facts.wantsToPlay, facts.phase == .buffering { return .rebuffering }
        return .paused
    }

    private func flushOrDelay(nowMs: Int64) -> Int64? {
        let remaining = pendingSinceMs + debounceMs - nowMs
        if remaining > 0 { return remaining }
        commit()
        return nil
    }

    private func commit() {
        guard let next = pending else { return }
        let previous = state
        state = next
        pending = nil
        onStateChange(previous, next, pendingSinceMs)
    }
}

extension CMCDPlayerState {
    /// `f` and `e`: playback is over, so no heartbeat follows.
    var isTerminal: Bool { self == .fatalError || self == .ended }
}
