import Foundation

enum CMCDObjectType: String {
    case manifest = "m"
    case video = "v"
    case audio = "a"
    case initSegment = "i"
    case other = "o"
}

struct CMCDHeaderBuilder {
    /// CTA-5004 groups request-mode keys into four headers by how often they change.
    static func headers(
        for session: CMCDSession,
        objectType: CMCDObjectType,
        request: CMCDRequestData
    ) -> [String: String] {
        let groups: [String: [String: CMCDValue]] = [
            "CMCD-Session": sessionPairs(session),
            "CMCD-Request": requestPairs(request),
            "CMCD-Status": statusPairs(request),
            "CMCD-Object": objectPairs(objectType, request: request)
        ]
        // A header whose keys are all absent (e.g. CMCD-Status without `bs`) is not sent.
        return groups.compactMapValues { pairs in
            let value = CMCDEncoder.encode(pairs)
            return value.isEmpty ? nil : value
        }
    }

    /// Static CMCD-Session header only — for assets where per-request injection isn't possible (e.g. VOD + FairPlay).
    static func staticSessionHeaders(for session: CMCDSession) -> [String: String] {
        ["CMCD-Session": CMCDEncoder.encode(sessionPairs(session))]
    }

    /// Builds the single combined CMCD value used in query mode: all keys merged into one
    /// comma-separated, alphabetically-sorted list (per CTA-5004), before percent-encoding.
    ///
    /// Request mode is CMCD v1, as agreed with Bunny (v2 is event mode only). v1 is the default
    /// version, so the payload carries no `v` key.
    static func queryValue(
        for session: CMCDSession,
        objectType: CMCDObjectType,
        request: CMCDRequestData
    ) -> String {
        let pairs = sessionPairs(session)
            .merging(requestPairs(request)) { current, _ in current }
            .merging(statusPairs(request)) { current, _ in current }
            .merging(objectPairs(objectType, request: request)) { current, _ in current }
        return CMCDEncoder.encode(pairs)
    }

    private static func sessionPairs(_ session: CMCDSession) -> [String: CMCDValue] {
        [
            "cid": .string(session.contentId),
            "sf": .token("h"),
            "sid": .string(session.sessionId),
            "st": .token(session.streamType.rawValue)
        ]
    }

    /// `bl` and `mtp` rounded as CTA-5004 requires (100 ms, 100 kbps); `mtp` once measured.
    private static func requestPairs(_ request: CMCDRequestData) -> [String: CMCDValue] {
        var pairs: [String: CMCDValue] = [
            "bl": .integer(CMCDRounding.toNearestHundred(request.bufferLengthMs)),
            "su": .boolean(request.startup)
        ]
        if let throughput = request.measuredThroughputKbps, throughput > 0 {
            pairs["mtp"] = .integer(CMCDRounding.toNearestHundred(throughput))
        }
        return pairs
    }

    private static func statusPairs(_ request: CMCDRequestData) -> [String: CMCDValue] {
        ["bs": .boolean(request.bufferStarved)]
    }

    /// `ot`, plus what is known about the object itself, as the Android SDK sends it:
    /// - `br` on media objects: video and init segments carry the video variant's bitrate, audio
    ///   segments their own;
    /// - `d` on audio and video segments only.
    private static func objectPairs(_ objectType: CMCDObjectType, request: CMCDRequestData) -> [String: CMCDValue] {
        var pairs: [String: CMCDValue] = ["ot": .token(objectType.rawValue)]
        if [.video, .initSegment, .audio].contains(objectType),
           let bitrate = request.bitrateKbps, bitrate > 0 {
            pairs["br"] = .integer(bitrate)
        }
        if [.video, .audio].contains(objectType),
           let duration = request.objectDurationMs, duration > 0 {
            pairs["d"] = .integer(duration)
        }
        return pairs
    }

    /// Appends a percent-encoded `CMCD` query parameter to a URL, preserving any existing query.
    static func appendingCMCDQuery(to url: URL, value: String) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        let encoded = value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? value
        let cmcdParam = "CMCD=\(encoded)"
        if let existing = components.percentEncodedQuery, !existing.isEmpty {
            components.percentEncodedQuery = existing + "&" + cmcdParam
        } else {
            components.percentEncodedQuery = cmcdParam
        }
        return components.url ?? url
    }

    static func objectType(for url: URL) -> CMCDObjectType {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "m3u8": return .manifest
        case "ts", "m4s": return .video
        case "aac", "m4a": return .audio
        case "mp4":
            // init segments are typically named init.mp4 or contain "init" in the path
            return url.lastPathComponent.lowercased().contains("init") ? .initSegment : .video
        default: return .other
        }
    }
}

/// CTA-5004 rounding of CMCD figures: `bl` to the nearest 100 ms, `mtp` to the nearest 100 kbps.
enum CMCDRounding {
    static func toNearestHundred(_ value: Int) -> Int {
        (max(0, value) + 50) / 100 * 100
    }
}
