import Foundation

/// What the HLS playlists a player loaded say about each media request, for the request-mode
/// `br` (encoded bitrate) and `d` (object duration) keys.
///
/// A segment request carries nothing but its URL, so playlists are indexed by URL as the resource
/// loader passes them through:
/// - a master playlist maps each variant playlist to its `BANDWIDTH`;
/// - a media playlist maps each segment (and its `EXT-X-MAP` init segment) to its duration and to
///   the playlist it came from, which leads to the variant's bandwidth.
///
/// URIs are resolved against their playlist exactly as the loader rewrites them, so a request finds
/// its entry. Bounded, oldest first out: a live playlist adds segments on every refresh.
/// Thread-safe: written from URLSession callbacks, read on the resource loader's queue.
final class CMCDSegmentIndex {
    static let defaultMaxSegments = 4_000
    /// Variant playlists of the masters seen; a handful per stream, bounded only against misuse.
    static let maxVariants = 200

    struct Segment: Equatable {
        /// `EXTINF` in ms; `nil` for an init segment, or a byte range whose URL other segments share.
        var durationMs: Int?
        /// The media playlist that lists the segment.
        var playlist: String
    }

    /// One playlist, parsed. Keys are ``key(for:)`` strings.
    struct Parsed: Equatable {
        /// Variant playlist → `BANDWIDTH` in kbps (master playlists).
        var variantBitrates: [String: Int] = [:]
        /// Segment → duration and playlist (media playlists), in playlist order.
        var segments: [(url: String, segment: Segment)] = []

        static func == (lhs: Parsed, rhs: Parsed) -> Bool {
            lhs.variantBitrates == rhs.variantBitrates
                && lhs.segments.map(\.url) == rhs.segments.map(\.url)
                && lhs.segments.map(\.segment) == rhs.segments.map(\.segment)
        }
    }

    private let maxSegments: Int
    private let lock = NSLock()
    private var variantBitrates: [String: Int] = [:]
    private var variantOrder: [String] = []
    private var segments: [String: Segment] = [:]
    private var segmentOrder: [String] = []

    init(maxSegments: Int = CMCDSegmentIndex.defaultMaxSegments) {
        self.maxSegments = maxSegments
    }

    /// Indexes a playlist the player loaded from `url`.
    func record(playlist text: String, url: URL) {
        let parsed = Self.parse(text, baseURL: url)
        guard !parsed.variantBitrates.isEmpty || !parsed.segments.isEmpty else { return }
        lock.withLock {
            for (variant, kbps) in parsed.variantBitrates {
                if variantBitrates.updateValue(kbps, forKey: variant) == nil { variantOrder.append(variant) }
            }
            trim(&variantBitrates, order: &variantOrder, to: Self.maxVariants)
            for (segmentURL, segment) in parsed.segments {
                if segments.updateValue(segment, forKey: segmentURL) == nil { segmentOrder.append(segmentURL) }
            }
            trim(&segments, order: &segmentOrder, to: maxSegments)
        }
    }

    /// `d`: the duration of the segment at `url` in ms, `nil` when no loaded playlist listed it.
    func durationMs(for url: URL) -> Int? {
        lock.withLock { segments[Self.key(for: url)]?.durationMs }
    }

    /// `br`: the `BANDWIDTH` of the variant whose playlist lists the segment at `url`, in kbps;
    /// `nil` when unknown (no master seen, or a rendition the master gives no bandwidth for).
    func bitrateKbps(for url: URL) -> Int? {
        lock.withLock {
            guard let playlist = segments[Self.key(for: url)]?.playlist else { return nil }
            return variantBitrates[playlist]
        }
    }

    // MARK: - Parsing

    /// Parses a master or media playlist loaded from `baseURL`. Pure, for tests.
    static func parse(_ text: String, baseURL: URL) -> Parsed {
        var parsed = Parsed()
        let playlist = key(for: baseURL)
        var pendingBandwidthKbps: Int?
        var isVariantPending = false
        var pendingDurationMs: Int?
        var isByteRange = false

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }

            if line.hasPrefix("#EXT-X-STREAM-INF:") {
                isVariantPending = true
                pendingBandwidthKbps = attribute("BANDWIDTH", in: line).flatMap(Int.init).map(kbps(fromBitsPerSecond:))
            } else if line.hasPrefix("#EXTINF:") {
                let value = line.dropFirst("#EXTINF:".count).prefix { $0 != "," }
                pendingDurationMs = Double(value).flatMap { $0.isFinite && $0 > 0 ? Int(($0 * 1000).rounded()) : nil }
            } else if line.hasPrefix("#EXT-X-BYTERANGE") {
                isByteRange = true
            } else if line.hasPrefix("#EXT-X-MAP:"), let uri = attribute("URI", in: line) {
                parsed.segments.append((key(for: resolve(uri, against: baseURL)), Segment(durationMs: nil, playlist: playlist)))
            } else if line.hasPrefix("#") {
                continue
            } else if isVariantPending {
                if let pendingBandwidthKbps {
                    parsed.variantBitrates[key(for: resolve(line, against: baseURL))] = pendingBandwidthKbps
                }
                isVariantPending = false
                pendingBandwidthKbps = nil
            } else if let duration = pendingDurationMs {
                // A byte range shares its URL with the other ranges of the file: no single duration.
                let segment = Segment(durationMs: isByteRange ? nil : duration, playlist: playlist)
                parsed.segments.append((key(for: resolve(line, against: baseURL)), segment))
                pendingDurationMs = nil
                isByteRange = false
            }
        }
        return parsed
    }

    /// Resolves a playlist URI the way ``CMCDResourceLoader`` does before rewriting it.
    static func resolve(_ uri: String, against baseURL: URL) -> URL {
        if let absolute = URL(string: uri), absolute.scheme != nil { return absolute }
        return URL(string: uri, relativeTo: baseURL)?.absoluteURL ?? baseURL
    }

    /// The index key of a URL: as a string, without a fragment, with a lowercase scheme and host,
    /// so a playlist URI and the request the player later makes for it match.
    static func key(for url: URL) -> String {
        guard var components = URLComponents(url: url.absoluteURL, resolvingAgainstBaseURL: false) else {
            return url.absoluteString
        }
        components.fragment = nil
        components.scheme = components.scheme?.lowercased()
        components.host = components.host?.lowercased()
        return components.string ?? url.absoluteString
    }

    static func kbps(fromBitsPerSecond bps: Int) -> Int {
        Int((Double(bps) / 1000).rounded())
    }

    /// The value of `name` in an attribute list (`NAME=value` or `NAME="value"`), matched as a
    /// whole name so `BANDWIDTH` never reads `AVERAGE-BANDWIDTH`.
    static func attribute(_ name: String, in line: String) -> String? {
        guard let colon = line.firstIndex(of: ":") else { return nil }
        var rest = line[line.index(after: colon)...]
        while !rest.isEmpty {
            guard let equals = rest.firstIndex(of: "=") else { return nil }
            let key = rest[..<equals].trimmingCharacters(in: .whitespaces)
            var valueStart = rest.index(after: equals)
            let value: Substring
            if valueStart < rest.endIndex, rest[valueStart] == "\"" {
                valueStart = rest.index(after: valueStart)
                let close = rest[valueStart...].firstIndex(of: "\"") ?? rest.endIndex
                value = rest[valueStart..<close]
                rest = close < rest.endIndex ? rest[rest.index(after: close)...] : rest[close...]
                if let comma = rest.firstIndex(of: ",") { rest = rest[rest.index(after: comma)...] } else { rest = rest[rest.endIndex...] }
            } else {
                let comma = rest[valueStart...].firstIndex(of: ",") ?? rest.endIndex
                value = rest[valueStart..<comma]
                rest = comma < rest.endIndex ? rest[rest.index(after: comma)...] : rest[comma...]
            }
            if key == name { return String(value) }
        }
        return nil
    }

    private func trim<Value>(_ values: inout [String: Value], order: inout [String], to limit: Int) {
        guard order.count > limit else { return }
        let overflow = order.count - limit
        order.prefix(overflow).forEach { values.removeValue(forKey: $0) }
        order.removeFirst(overflow)
    }
}
