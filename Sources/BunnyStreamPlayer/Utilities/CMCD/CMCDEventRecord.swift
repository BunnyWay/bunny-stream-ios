import Foundation

/// CMCD `st`: the only stream types Bunny's analytics accept.
enum CMCDStreamType: String {
    case vod = "v"
    case live = "l"
}

/// CMCD v2 event type (`e` key) sent in event-mode beacons.
enum CMCDEventType: String {
    /// Heartbeat, sent every 30 s.
    case timeInterval = "t"
    /// Player state change; carries the new `sta`.
    case playState = "ps"
    /// Rendition bitrate change; requires `br`.
    case bitrateChange = "bc"
    /// Fatal error; `ec` recommended.
    case error = "e"
    /// Custom event named by `cen`, e.g. `cen="waiting"` before a live stream starts.
    case custom = "ce"
    /// Response received, with `rc`, `ttfb`, `ttlb` and `url` (optional, not used yet).
    case responseReceived = "rr"
}

/// CMCD v2 player state (`sta` key), limited to the values Bunny's analytics accept.
enum CMCDPlayerState: String {
    case preloading = "d"
    case starting = "s"
    case playing = "p"
    case paused = "a"
    case seeking = "k"
    case rebuffering = "r"
    case ended = "e"
    case fatalError = "f"
}

/// One event-mode record: a single line of a beacon POSTed to Bunny's `/cmcd` endpoint.
///
/// Required on every record: `sid`, `cid`, `e`, `ts`, `sta`, `st` — except `sta` on a `ce` "waiting"
/// record, which describes no playback (Bunny's spec, as the Android SDK sends it). Integer times (`ts`, `pt`, `bl`)
/// are milliseconds and bitrates (`br`, `mtp`) are kbps. Per CMCD v2, `bl`, `br` and `mtp` are
/// inner lists and `ec` is an inner list of strings.
struct CMCDEventRecord: Equatable {
    var event: CMCDEventType
    /// Wall-clock time of the event, ms since the Unix epoch.
    var timestamp: Int64
    var sessionId: String
    var contentId: String
    /// `sta`; `nil` only on a record that describes no playback (`ce` "waiting").
    var state: CMCDPlayerState?
    var streamType: CMCDStreamType
    /// Monotonic counter, per session, across every record sent.
    var sequenceNumber: Int?
    /// Playhead position in ms.
    var playheadMs: Int?
    var bufferLengthMs: Int?
    var bitrateKbps: Int?
    var measuredThroughputKbps: Int?
    var errorCode: String?
    /// HTTP status of the request that failed, on an `e` (error) record.
    var responseCode: Int?
    /// Name of a custom (`ce`) event.
    var customEventName: String?
    /// Further keys (optional ones such as `pr` or `bg`). They never override the typed fields above.
    var extra: [String: CMCDValue] = [:]

    static let version = 2

    var pairs: [String: CMCDValue] {
        var pairs = extra
        pairs["cid"] = .string(contentId)
        pairs["e"] = .token(event.rawValue)
        pairs["sf"] = .token("h")
        pairs["sid"] = .string(sessionId)
        pairs["st"] = .token(streamType.rawValue)
        if let state { pairs["sta"] = .token(state.rawValue) }
        pairs["ts"] = .integer(timestamp)
        pairs["v"] = .integer(Self.version)
        if let sequenceNumber { pairs["sn"] = .integer(sequenceNumber) }
        if let playheadMs { pairs["pt"] = .integer(max(0, playheadMs)) }
        if let bufferLengthMs { pairs["bl"] = .innerList([.integer(max(0, bufferLengthMs))]) }
        if let bitrateKbps { pairs["br"] = .innerList([.integer(bitrateKbps)]) }
        if let measuredThroughputKbps { pairs["mtp"] = .innerList([.integer(measuredThroughputKbps)]) }
        if let errorCode { pairs["ec"] = .innerList([.string(errorCode)]) }
        if let responseCode { pairs["rc"] = .integer(responseCode) }
        if let customEventName { pairs["cen"] = .string(customEventName) }
        return pairs
    }

    /// The record as one RFC 8941 dictionary line, keys sorted.
    var encoded: String { CMCDEncoder.encode(pairs) }

    /// A beacon body: one record per line.
    static func encodeBatch(_ records: [CMCDEventRecord]) -> String {
        records.map(\.encoded).joined(separator: "\n")
    }
}

/// The `ec` and `rc` of an `e` (error) record.
struct CMCDFailure: Equatable {
    var errorCode: String?
    var responseCode: Int?

    /// `ec` for an error: `<domain>:<code>` of the innermost error it wraps, which is where
    /// AVFoundation puts the cause (e.g. `CoreMediaErrorDomain:-12660` for an HTTP 403, or
    /// `NSURLErrorDomain:-1009` offline). The SDK's own errors are named by their case, e.g.
    /// `VideoPlayerError.notAvailable`. `nil` without an error.
    static func errorCode(for error: Error?) -> String? {
        guard let error else { return nil }
        if let playerError = error as? VideoPlayerError {
            return "VideoPlayerError.\(playerError)"
        }
        var innermost = error as NSError
        while let underlying = innermost.userInfo[NSUnderlyingErrorKey] as? NSError {
            innermost = underlying
        }
        return "\(innermost.domain):\(innermost.code)"
    }

    /// The first value that is an HTTP error status (400–599). The SDK's loaders see the real
    /// response; AVFoundation's error log reports one only for the requests it made itself.
    static func httpStatus(_ candidates: Int?...) -> Int? {
        candidates.lazy.compactMap { $0 }.first { (400...599).contains($0) }
    }
}
