import AVFoundation
import Foundation

/// Per-request CMCD values that depend on playback state.
struct CMCDRequestData: Equatable {
    var bufferLengthMs: Int
    /// `bs`: the buffer ran dry since the previous video segment request.
    var bufferStarved: Bool
    /// `su`: the object is needed urgently (startup, seek or recovery from a stall).
    var startup: Bool
    /// `br`: encoded bitrate of the object's variant, in kbps; `nil` when unknown.
    var bitrateKbps: Int? = nil
    /// `d`: duration of the object, in ms; `nil` when unknown.
    var objectDurationMs: Int? = nil
    /// `mtp`: throughput measured on earlier downloads, in kbps; `nil` before the first one.
    var measuredThroughputKbps: Int? = nil
}

/// One CMCD playback session: a single `sid` shared by request mode and event mode for as long as
/// the viewer stays on the same content — including a live stream's countdown, the live edge and,
/// once it ends, its recording.
///
/// Read from the resource loader's queue, URLSession callbacks and the main thread, so all mutable
/// state is guarded by a lock.
final class CMCDSession {
    /// CMCD `st`. Bunny's CDN accepts only `v` and `l`, so DVR live is reported as `l` too.
    enum StreamType: String {
        case live = "l"
        case vod = "v"
    }

    /// Playback state relevant to `bs` / `su`, read from the player at request time.
    enum PlaybackPhase {
        case playing
        /// Waiting for data before playback can (re)start.
        case buffering
        /// Paused by the user, or waiting for a reason other than missing data.
        case idle
    }

    let sessionId: String
    let contentId: String

    private let lock = NSLock()
    private var _streamType: StreamType
    private var hasStartedPlayback = false
    private var stallPending = false
    /// Whether the previous request saw the player buffering, so one stall is reported only once.
    private var wasBuffering = false
    private var _nextSequenceNumber = 1
    private var _reportedState: CMCDPlayerState?
    private weak var _player: AVPlayer?

    init(contentId: String, streamType: StreamType, sessionId: String = UUID().uuidString) {
        self.contentId = contentId
        self.sessionId = sessionId
        self._streamType = streamType
    }

    var streamType: StreamType {
        lock.withLock { _streamType }
    }

    /// `st` for event-mode records.
    var reportedStreamType: CMCDStreamType {
        streamType == .vod ? .vod : .live
    }

    /// The player whose buffer `bl` and `bs` describe. Held weakly; the player owns the session.
    var player: AVPlayer? {
        get { lock.withLock { _player } }
        set { lock.withLock { _player = newValue } }
    }

    /// Hands the session to a new player — a rebuilt live player, or the recording once a live
    /// stream ends. The `sid` stays; startup begins again because the new player starts from an
    /// empty buffer.
    func attach(to player: AVPlayer, streamType: StreamType) {
        lock.withLock {
            _player = player
            _streamType = streamType
            hasStartedPlayback = false
            stallPending = false
            wasBuffering = false
        }
    }

    /// The `sn` for the next event-mode record. Starts at 1 and increases by 1 for every record in
    /// the session, whichever player or event produced it.
    func nextSequenceNumber() -> Int {
        lock.withLock {
            defer { _nextSequenceNumber += 1 }
            return _nextSequenceNumber
        }
    }

    /// The `sta` the session last reported. Kept here, not by a player, so a player that takes over
    /// the session (a rebuilt live player, the recording) continues from it instead of starting
    /// again from `s`. Cleared while the session waits for a live stream to start.
    var reportedState: CMCDPlayerState? {
        get { lock.withLock { _reportedState } }
        set { lock.withLock { _reportedState = newValue } }
    }

    /// Values for one request. Call once per request: it consumes a pending `bs`.
    func requestData(for objectType: CMCDObjectType) -> CMCDRequestData {
        let flags = flags(for: objectType, phase: currentPhase)
        return CMCDRequestData(
            bufferLengthMs: bufferLengthMs,
            bufferStarved: flags.bufferStarved,
            startup: flags.startup
        )
    }

    /// Updates the stall state for a request and returns its `bs` / `su` flags.
    ///
    /// - `su` is set until playback first starts, and again while playback waits for data.
    /// - `bs` is set on the first video segment requested after a stall, once per stall however
    ///   many segments the stall spans. A stall is waiting for data after playback has started, so
    ///   the initial load does not count.
    func flags(for objectType: CMCDObjectType, phase: PlaybackPhase) -> (bufferStarved: Bool, startup: Bool) {
        lock.withLock {
            if phase == .playing { hasStartedPlayback = true }
            let isBuffering = phase == .buffering
            // Only the move into buffering starts a stall; staying in it is the same stall.
            if hasStartedPlayback, isBuffering, !wasBuffering { stallPending = true }
            wasBuffering = isBuffering

            let startup = !hasStartedPlayback || phase == .buffering
            var bufferStarved = false
            if stallPending, objectType == .video {
                bufferStarved = true
                stallPending = false
            }
            return (bufferStarved, startup)
        }
    }

    private var currentPhase: PlaybackPhase {
        guard let player else { return .idle }
        switch player.timeControlStatus {
        case .playing:
            return .playing
        case .waitingToPlayAtSpecifiedRate:
            // `evaluatingBufferingRate` is a brief check after play(), not a lack of data.
            return player.reasonForWaitingToPlay == .toMinimizeStalls ? .buffering : .idle
        case .paused:
            return .idle
        @unknown default:
            return .idle
        }
    }

    var bufferLengthMs: Int {
        guard let player,
              let item = player.currentItem,
              let range = item.loadedTimeRanges.last?.timeRangeValue else { return 0 }
        let currentTime = player.currentTime().seconds
        let bufferEnd = (range.start + range.duration).seconds
        guard currentTime.isFinite, bufferEnd.isFinite else { return 0 }
        return Int(max(0, bufferEnd - currentTime) * 1000)
    }
}
