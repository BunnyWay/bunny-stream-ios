import AVFoundation
import Foundation

/// One CMCD playback session: a single `sid` shared by request mode and event mode for as long as
/// the viewer stays on the same content — including a live stream's countdown, the live edge and,
/// once it ends, its recording.
///
/// Read from the resource loader's queue, URLSession callbacks and the main thread, so all mutable
/// state is guarded by a lock.
final class CMCDSession {
    /// Request-mode stream type.
    /// - Note: `.event` (live with a DVR window) still sends `st=e` in request mode, which Bunny's
    ///   CDN does not accept; event mode already reports it as `l` via ``reportedStreamType``.
    enum StreamType: String {
        case live = "l"
        case vod = "v"
        case event = "e"
    }

    let sessionId: String
    let contentId: String

    private let lock = NSLock()
    private var _streamType: StreamType
    private var _isStartup = true
    private var _nextSequenceNumber = 0
    private weak var _player: AVPlayer?

    init(contentId: String, streamType: StreamType, sessionId: String = UUID().uuidString) {
        self.contentId = contentId
        self.sessionId = sessionId
        self._streamType = streamType
    }

    var streamType: StreamType {
        lock.withLock { _streamType }
    }

    /// `st` for event-mode records: Bunny accepts only `v` and `l`, so a DVR stream is `l`.
    var reportedStreamType: CMCDStreamType {
        streamType == .vod ? .vod : .live
    }

    var isStartup: Bool {
        lock.withLock { _isStartup }
    }

    /// The player whose buffer `bl` and `bs` describe. Held weakly; the player owns the session.
    var player: AVPlayer? {
        get { lock.withLock { _player } }
        set { lock.withLock { _player = newValue } }
    }

    func markStartupComplete() {
        lock.withLock { _isStartup = false }
    }

    /// Hands the session to a new player — a rebuilt live player, or the recording once a live
    /// stream ends. The `sid` stays; startup begins again because the new player starts from an
    /// empty buffer.
    func attach(to player: AVPlayer, streamType: StreamType) {
        lock.withLock {
            _player = player
            _streamType = streamType
            _isStartup = true
        }
    }

    /// The `sn` for the next event-mode record. Starts at 0 and increases by 1 for every record in
    /// the session, whichever player or event produced it.
    func nextSequenceNumber() -> Int {
        lock.withLock {
            defer { _nextSequenceNumber += 1 }
            return _nextSequenceNumber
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

    var isBufferStarved: Bool {
        player?.currentItem?.isPlaybackBufferEmpty == true
    }
}
