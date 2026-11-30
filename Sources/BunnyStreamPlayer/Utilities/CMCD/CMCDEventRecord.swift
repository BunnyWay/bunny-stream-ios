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
/// Required on every record: `sid`, `cid`, `e`, `ts`, `sta`, `st`. Integer times (`ts`, `pt`, `bl`)
/// are milliseconds and bitrates (`br`, `mtp`) are kbps. Per CMCD v2, `bl`, `br` and `mtp` are
/// inner lists and `ec` is an inner list of strings.
struct CMCDEventRecord: Equatable {
    var event: CMCDEventType
    /// Wall-clock time of the event, ms since the Unix epoch.
    var timestamp: Int64
    var sessionId: String
    var contentId: String
    var state: CMCDPlayerState
    var streamType: CMCDStreamType
    /// Monotonic counter, per session, across every record sent.
    var sequenceNumber: Int?
    /// Playhead position in ms.
    var playheadMs: Int?
    var bufferLengthMs: Int?
    var bitrateKbps: Int?
    var measuredThroughputKbps: Int?
    var errorCode: String?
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
        pairs["sta"] = .token(state.rawValue)
        pairs["ts"] = .integer(timestamp)
        pairs["v"] = .integer(Self.version)
        if let sequenceNumber { pairs["sn"] = .integer(sequenceNumber) }
        if let playheadMs { pairs["pt"] = .integer(max(0, playheadMs)) }
        if let bufferLengthMs { pairs["bl"] = .innerList([.integer(max(0, bufferLengthMs))]) }
        if let bitrateKbps { pairs["br"] = .innerList([.integer(bitrateKbps)]) }
        if let measuredThroughputKbps { pairs["mtp"] = .innerList([.integer(measuredThroughputKbps)]) }
        if let errorCode { pairs["ec"] = .innerList([.string(errorCode)]) }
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
