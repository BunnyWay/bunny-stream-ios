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
            "CMCD-Object": objectPairs(objectType)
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
            .merging(objectPairs(objectType)) { current, _ in current }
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

    private static func requestPairs(_ request: CMCDRequestData) -> [String: CMCDValue] {
        ["bl": .integer(request.bufferLengthMs), "su": .boolean(request.startup)]
    }

    private static func statusPairs(_ request: CMCDRequestData) -> [String: CMCDValue] {
        ["bs": .boolean(request.bufferStarved)]
    }

    private static func objectPairs(_ objectType: CMCDObjectType) -> [String: CMCDValue] {
        ["ot": .token(objectType.rawValue)]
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
