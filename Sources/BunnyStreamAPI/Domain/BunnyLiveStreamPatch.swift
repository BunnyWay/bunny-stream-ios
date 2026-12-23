import Foundation
import OpenAPIRuntime

/// A partial update of a live stream, for
/// ``LiveStreamRepository/updateLiveStream(libraryId:streamId:patch:)``.
///
/// Only what you set is sent. Fields that can be removed are a ``Field``: leave them
/// ``Field/unchanged``, change them with ``Field/set(_:)`` or remove them with ``Field/removed``.
/// The other fields are optional: `nil` leaves them as stored.
///
/// ```swift
/// var patch = BunnyLiveStreamPatch()
/// patch.scheduledEndTime = .set(endOfShow)   // move the end
/// patch.scheduledStartTime = .removed        // stop auto-starting
/// patch.description = .removed               // clear the description
/// let stream = try await api.liveStreams.updateLiveStream(libraryId: 123, streamId: id, patch: patch)
/// ```
///
/// Server rules worth knowing:
///
/// - While the stream is ``BunnyLiveStreamStatus/running`` only ``title``, ``description`` and
///   ``scheduledEndTime`` can change. Removing the end time does not stop the stream.
/// - ``streamType`` can change only before the stream has ever started and while no encoder is
///   connected. Switching to ``BunnyLiveStreamType/channel`` needs `recordVod = false` in the same
///   patch if the stream records a VOD.
/// - A new or moved end must be in the future and after the start. A
///   ``BunnyLiveStreamType/event`` with both times may span at most 12 hours.
/// - Removing the start also turns the countdown off; setting `enableCountdown = true` in the same
///   patch is refused.
///
/// A refused patch throws ``BunnyLiveStreamError`` with ``BunnyLiveStreamError/Kind/invalidRequest``
/// and changes nothing.
public struct BunnyLiveStreamPatch: Equatable, Sendable {
  /// A field that can be removed: kept as stored, changed, or removed.
  public enum Field<Value: Equatable & Sendable>: Equatable, Sendable {
    /// Not sent: the stored value is kept.
    case unchanged
    /// Sent with this value.
    case set(Value)
    /// Sent as `null`: the stored value is removed.
    case removed
  }

  /// The title. Can't be removed or blank.
  public var title: String?
  /// The description.
  public var description: Field<String>
  /// The collection; ``Field/removed`` takes the stream out of its collection.
  public var collectionId: Field<String>
  public var isPublic: Bool?
  public var dvrEnabled: Bool?
  /// How far back viewers can rewind, in seconds. Maximum 43200 (12 hours).
  public var dvrWindowSeconds: Int?
  /// Record a VOD. Not allowed for a ``BunnyLiveStreamType/channel``.
  public var recordVod: Bool?
  /// Event or 24/7 channel. Only before the stream has ever started.
  public var streamType: BunnyLiveStreamType?
  /// Start as soon as the encoder sends media. Can't change while the stream is running.
  public var autoStartOnIngestDetected: Bool?
  /// The scheduled start; ``Field/removed`` means the stream is no longer started automatically.
  /// Only while the stream is not running.
  public var scheduledStartTime: Field<Date>
  /// When the stream stops by itself. Can change, and be removed, while the stream is running.
  public var scheduledEndTime: Field<Date>
  /// Show a countdown before the scheduled start.
  public var enableCountdown: Bool?
  /// The VOD looped as a trailer before the stream starts.
  public var preStreamTrailerVideoId: Field<String>
  /// The outputs the stream is forwarded to (up to 4), replacing the stored ones;
  /// ``Field/removed`` removes them all.
  public var rtmpOutputs: Field<[BunnyRtmpOutput]>

  public init(
    title: String? = nil,
    description: Field<String> = .unchanged,
    collectionId: Field<String> = .unchanged,
    isPublic: Bool? = nil,
    dvrEnabled: Bool? = nil,
    dvrWindowSeconds: Int? = nil,
    recordVod: Bool? = nil,
    streamType: BunnyLiveStreamType? = nil,
    autoStartOnIngestDetected: Bool? = nil,
    scheduledStartTime: Field<Date> = .unchanged,
    scheduledEndTime: Field<Date> = .unchanged,
    enableCountdown: Bool? = nil,
    preStreamTrailerVideoId: Field<String> = .unchanged,
    rtmpOutputs: Field<[BunnyRtmpOutput]> = .unchanged
  ) {
    self.title = title
    self.description = description
    self.collectionId = collectionId
    self.isPublic = isPublic
    self.dvrEnabled = dvrEnabled
    self.dvrWindowSeconds = dvrWindowSeconds
    self.recordVod = recordVod
    self.streamType = streamType
    self.autoStartOnIngestDetected = autoStartOnIngestDetected
    self.scheduledStartTime = scheduledStartTime
    self.scheduledEndTime = scheduledEndTime
    self.enableCountdown = enableCountdown
    self.preStreamTrailerVideoId = preStreamTrailerVideoId
    self.rtmpOutputs = rtmpOutputs
  }

  /// The patch an ``BunnyLiveStreamUpdateRequest`` stands for: every non-nil field is set,
  /// nothing is removed.
  public init(_ request: BunnyLiveStreamUpdateRequest) {
    self.init(
      title: request.title,
      description: Field(request.description),
      collectionId: Field(request.collectionId),
      isPublic: request.isPublic,
      dvrEnabled: request.dvrEnabled,
      dvrWindowSeconds: request.dvrWindowSeconds,
      recordVod: request.recordVod,
      scheduledStartTime: Field(request.scheduledStartTime),
      scheduledEndTime: Field(request.scheduledEndTime),
      enableCountdown: request.enableCountdown,
      preStreamTrailerVideoId: Field(request.preStreamTrailerVideoId),
      rtmpOutputs: Field(request.rtmpOutputs)
    )
  }

  /// Whether nothing is set. Sending an empty patch returns the stream unchanged.
  public var isEmpty: Bool { jsonFields.isEmpty }

  /// JSON property name to value; `nil` is written out as `null`, which removes the value.
  var jsonFields: [String: (any Sendable)?] {
    var fields: [String: (any Sendable)?] = [:]
    func put(_ name: String, _ value: (any Sendable)?) {
      guard let value else { return }
      fields[name] = .some(value)
    }
    func put<Value>(_ name: String, _ field: Field<Value>, _ transform: (Value) -> any Sendable) {
      switch field {
      case .unchanged: break
      case .set(let value): fields[name] = .some(transform(value))
      case .removed: fields[name] = .some(nil)
      }
    }

    put("title", title)
    put("description", description) { $0 }
    put("collectionId", collectionId) { $0 }
    put("public", isPublic)
    put("dvrEnabled", dvrEnabled)
    put("dvrWindowSeconds", dvrWindowSeconds)
    put("recordVod", recordVod)
    put("streamType", streamType?.rawValue)
    put("autoStartOnIngestDetected", autoStartOnIngestDetected)
    put("scheduledStartTime", scheduledStartTime, Self.timestamp)
    put("scheduledEndTime", scheduledEndTime, Self.timestamp)
    put("enableCountdown", enableCountdown)
    put("preStreamTrailerVideoId", preStreamTrailerVideoId) { $0 }
    // `outputs` replaced the deprecated `rtmpOutputs`. Nulls inside an output are left out, as on
    // create.
    put("outputs", rtmpOutputs) { outputs in
      outputs.map { output -> [String: (any Sendable)?] in
        var json: [String: (any Sendable)?] = [:]
        if let endpoint = output.endpoint { json["endpoint"] = endpoint }
        if let streamKey = output.streamKey { json["streamKey"] = streamKey }
        return json
      }
    }
    return fields
  }

  /// The request body.
  var apiModel: Components.Schemas.LiveStreamPatchModel {
    get throws {
      try Components.Schemas.LiveStreamPatchModel(additionalProperties: OpenAPIObjectContainer(unvalidatedValue: jsonFields))
    }
  }

  /// UTC with milliseconds, the format every other live stream call sends.
  private static func timestamp(_ date: Date) -> any Sendable {
    (try? CustomISO8601DateTranscoder().encode(date)) ?? ""
  }
}

extension BunnyLiveStreamPatch.Field {
  /// ``set(_:)`` for a value, ``unchanged`` for `nil`.
  public init(_ value: Value?) {
    self = value.map(Self.set) ?? .unchanged
  }
}
