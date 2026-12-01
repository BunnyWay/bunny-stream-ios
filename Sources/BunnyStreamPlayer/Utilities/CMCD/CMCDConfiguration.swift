import Foundation

/// How the SDK transmits CMCD (Common Media Client Data) telemetry on media requests.
public enum CMCDTransmissionMode {
  /// Send CMCD as `CMCD-*` HTTP request headers.
  case header
  /// Send CMCD as a single percent-encoded `CMCD` query parameter. Default.
  /// - Warning: Query data becomes part of the CDN cache key and can reduce cache hit ratio.
  case query
  /// Send CMCD both as HTTP headers and as a `CMCD` query parameter.
  /// - Warning: Inherits the cache-key caveat of ``query``.
  case both

  var sendsHeaders: Bool { self == .header || self == .both }
  var sendsQuery: Bool { self == .query || self == .both }
}

/// Process-wide CMCD configuration. Set this once (e.g. at app launch) before playback starts.
///
/// ```swift
/// CMCDConfiguration.transmissionMode = .header
/// ```
public enum CMCDConfiguration {
  /// The transmission mode used for CMCD on streaming requests. Defaults to ``CMCDTransmissionMode/query``.
  ///
  /// - Note: Applies to the live / non-DRM streaming path that goes through the SDK's resource
  ///   loader. FairPlay-protected VOD always sends the static `CMCD-Session` header only.
  public static var transmissionMode: CMCDTransmissionMode = .query

  /// Whether the player sends CMCD v2 event-mode beacons (playback state, heartbeats, bitrate
  /// changes, errors and waiting for a live stream to start) to Bunny Stream analytics.
  /// Defaults to `false`.
  public static var isEventModeEnabled = false

  /// Bunny's CMCD collector.
  public static let defaultEventEndpoint = URL(string: "https://player.mediadelivery.net/cmcd")!

  /// Where event-mode beacons go. Leave the default unless Bunny gives you another collector, such
  /// as a staging one. Must be an `http` or `https` URL.
  public static var eventEndpoint: URL = defaultEventEndpoint

  /// Credentials for a collector behind HTTP basic auth, such as a staging one. `nil` for the
  /// default endpoint.
  public static var eventBasicAuth: CMCDBasicAuth?

  /// The collector address for content in `pullZoneId` / `videoLibraryId`, or `nil` while event
  /// mode is off or ``eventEndpoint`` is not an http(s) URL.
  static func eventEndpoint(pullZoneId: Int64?, videoLibraryId: Int?) -> CMCDEventEndpoint? {
    guard isEventModeEnabled,
          let scheme = eventEndpoint.scheme?.lowercased(),
          scheme == "https" || scheme == "http" else { return nil }
    return CMCDEventEndpoint(
      endpoint: eventEndpoint,
      authorization: eventBasicAuth?.authorizationHeader,
      pullZoneId: pullZoneId,
      videoLibraryId: videoLibraryId
    )
  }
}

/// HTTP basic auth credentials for a CMCD collector. The password never shows in `description`.
public struct CMCDBasicAuth: Hashable, CustomStringConvertible {
  public let user: String
  public let password: String

  public init(user: String, password: String) {
    self.user = user
    self.password = password
  }

  public var description: String { "CMCDBasicAuth(user: \(user), password: ***)" }

  var authorizationHeader: String {
    "Basic " + Data("\(user):\(password)".utf8).base64EncodedString()
  }
}

/// Where a playback's event-mode beacons go: the collector plus the content's pull zone and
/// library, which the collector files beacons under.
struct CMCDEventEndpoint: Hashable {
  var endpoint: URL
  /// Value of the `Authorization` header, for a basic-auth collector.
  var authorization: String?
  /// The library's pull zone, from the `/play` endpoint.
  var pullZoneId: Int64?
  var videoLibraryId: Int?

  static let pullZoneParameter = "pullZoneId"
  static let libraryParameter = "videoLibraryId"

  /// ``endpoint`` with `pullZoneId` and `videoLibraryId` when they are known. A parameter the
  /// configured endpoint already carries is kept as configured.
  var url: URL {
    guard var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else { return endpoint }
    var items = components.queryItems ?? []
    func add(_ name: String, _ value: String?) {
      guard let value, !items.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { return }
      items.append(URLQueryItem(name: name, value: value))
    }
    add(Self.pullZoneParameter, pullZoneId.map(String.init))
    add(Self.libraryParameter, videoLibraryId.map(String.init))
    components.queryItems = items.isEmpty ? nil : items
    return components.url ?? endpoint
  }
}
