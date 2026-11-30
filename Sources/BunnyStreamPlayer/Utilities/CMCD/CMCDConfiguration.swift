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
  /// changes, errors) to Bunny Stream analytics. Defaults to `true`.
  public static var isEventModeEnabled = true

  static let defaultEventEndpoint = URL(string: "https://player.mediadelivery.net/cmcd")!

  /// The event-mode reporter's settings. In DEBUG builds the endpoint can point at a staging
  /// server through the `BUNNY_CMCD_EVENT_ENDPOINT` environment variable, with basic auth from
  /// `BUNNY_CMCD_EVENT_AUTH` (`user:password`), e.g. set in the Example-App scheme.
  static var eventReporterConfiguration: CMCDEventReporter.Configuration {
    var configuration = CMCDEventReporter.Configuration(endpoint: defaultEventEndpoint)
    #if DEBUG
    let environment = ProcessInfo.processInfo.environment
    if let endpoint = environment["BUNNY_CMCD_EVENT_ENDPOINT"].flatMap(URL.init(string:)) {
      configuration.endpoint = endpoint
    }
    if let credentials = environment["BUNNY_CMCD_EVENT_AUTH"], !credentials.isEmpty {
      configuration.authorization = "Basic " + Data(credentials.utf8).base64EncodedString()
    }
    #endif
    return configuration
  }
}
