import XCTest
import HTTPTypes
import OpenAPIRuntime

@testable import BunnyStreamAPI

/// Answers every request with a canned status and body, so the repository is exercised through
/// the real generated client and its decoding.
private struct StubTransport: ClientTransport {
  let status: HTTPResponse.Status
  let json: String?
  private(set) var recordedPath: URLBox = URLBox()

  final class URLBox: @unchecked Sendable {
    var value: URL?
    var method: HTTPRequest.Method?
    var contentType: String?
    var body: Data?

    /// The request body parsed as a JSON object.
    var jsonBody: [String: Any]? {
      body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }
  }

  init(status: HTTPResponse.Status, json: String? = nil) {
    self.status = status
    self.json = json
  }

  func send(
    _ request: HTTPRequest,
    body: HTTPBody?,
    baseURL: URL,
    operationID: String
  ) async throws -> (HTTPResponse, HTTPBody?) {
    recordedPath.value = URL(string: request.path ?? "", relativeTo: baseURL)
    recordedPath.method = request.method
    recordedPath.contentType = request.headerFields[.contentType]
    if let body {
      recordedPath.body = try await Data(collecting: body, upTo: 1_000_000)
    }
    guard let json else {
      return (HTTPResponse(status: status), nil)
    }
    var response = HTTPResponse(status: status)
    response.headerFields[.contentType] = "application/json"
    return (response, HTTPBody(json))
  }
}

private func makeRepository(
  status: HTTPResponse.Status,
  json: String? = nil
) -> (DefaultLiveStreamRepository, StubTransport) {
  let transport = StubTransport(status: status, json: json)
  let api = BunnyStreamAPI(accessKey: "test-key", transport: transport)
  return (DefaultLiveStreamRepository(bunnyStreamAPI: api), transport)
}

/// 2026-07-01T08:20:00 UTC — the timestamp used across the fixtures below.
private let referenceDate = DateComponents(
  calendar: Calendar(identifier: .gregorian),
  timeZone: TimeZone(identifier: "UTC"),
  year: 2026, month: 7, day: 1, hour: 8, minute: 20
).date!

final class LiveStreamRepositoryTests: XCTestCase {

  // MARK: - Domain mapping

  func testGetLiveStreamMapsToDomainModel() async throws {
    let json = """
    {
      "guid": "stream-guid",
      "videoLibraryId": 123,
      "title": "Morning show",
      "streamKey": "secret-key",
      "playbackUrlHls": "https://cdn.example.com/live.m3u8",
      "ingestEndpoints": {
        "rtmp": {
          "primaryIngestUrl": "rtmp://global.rtmp.example.net/live",
          "backupIngestUrl": "rtmp://global-backup.rtmp.example.net/live"
        }
      },
      "status": 4,
      "dvrEnabled": true,
      "dvrWindowSeconds": 300,
      "recordVod": true,
      "public": true,
      "scheduledStartTime": "2026-07-01T08:20:00",
      "rtmpOutputs": [{ "endpoint": "rtmp://out.example.com/app", "streamKey": "out-key" }]
    }
    """
    let (repository, _) = makeRepository(status: .ok, json: json)

    let stream = try await repository.getLiveStream(libraryId: 123, streamId: "stream-guid")

    XCTAssertEqual(stream.id, "stream-guid")
    XCTAssertEqual(stream.libraryId, 123)
    XCTAssertEqual(stream.title, "Morning show")
    XCTAssertEqual(stream.streamKey, "secret-key")
    XCTAssertEqual(stream.playbackUrl, "https://cdn.example.com/live.m3u8")
    XCTAssertEqual(stream.primaryIngestUrl, "rtmp://global.rtmp.example.net/live")
    XCTAssertEqual(stream.backupIngestUrl, "rtmp://global-backup.rtmp.example.net/live")
    XCTAssertEqual(stream.status, .running)
    XCTAssertTrue(stream.dvrEnabled)
    XCTAssertEqual(stream.dvrWindowSeconds, 300)
    XCTAssertTrue(stream.recordVod)
    XCTAssertTrue(stream.isPublic)
    XCTAssertEqual(stream.rtmpOutputs, [BunnyRtmpOutput(endpoint: "rtmp://out.example.com/app", streamKey: "out-key")])
    // Bunny returns this one without a zone marker; it has to be read as UTC.
    XCTAssertEqual(stream.scheduledStartTime, referenceDate)
  }

  /// The regression this guards: status 0 and 3 were absent from the spec, so a response
  /// carrying either failed to decode *entirely* against the frozen generated enum.
  func testStatusZeroAndPreviewDecode() async throws {
    for (raw, expected) in [(0, BunnyLiveStreamStatus.unknown), (3, .preview)] {
      let (repository, _) = makeRepository(status: .ok, json: #"{"guid":"g","status":\#(raw)}"#)
      let stream = try await repository.getLiveStream(libraryId: 1, streamId: "g")
      XCTAssertEqual(stream.status, expected, "status \(raw) should decode")
    }
  }

  func testDvrWindowIsZeroWhenDvrDisabled() async throws {
    let json = #"{"guid":"g","dvrEnabled":false,"dvrWindowSeconds":300}"#
    let (repository, _) = makeRepository(status: .ok, json: json)

    let stream = try await repository.getLiveStream(libraryId: 1, streamId: "g")

    XCTAssertFalse(stream.dvrEnabled)
    XCTAssertEqual(stream.dvrWindowSeconds, 0, "a stale window must not imply DVR is available")
  }

  func testListMapsPagination() async throws {
    let json = """
    { "totalItems": 7, "currentPage": 2, "itemsPerPage": 3,
      "items": [{ "guid": "a", "status": 1 }, { "guid": "b", "status": 5 }] }
    """
    let (repository, _) = makeRepository(status: .ok, json: json)

    let list = try await repository.listLiveStreams(libraryId: 1, page: 2, itemsPerPage: 3)

    XCTAssertEqual(list.totalItems, 7)
    XCTAssertEqual(list.currentPage, 2)
    XCTAssertEqual(list.itemsPerPage, 3)
    XCTAssertEqual(list.items.map(\.id), ["a", "b"])
    XCTAssertEqual(list.items.map(\.status), [.created, .ended])
  }

  func testIngestStatusMapping() async throws {
    let json = """
    { "readyToStart": true, "primaryLive": false, "backupLive": true,
      "lastPingAgo": 1200, "duration": 45, "statusTimeUtc": "2026-07-01T08:20:00Z" }
    """
    let (repository, _) = makeRepository(status: .ok, json: json)

    let status = try await repository.ingestStatus(libraryId: 1, streamId: "g")

    XCTAssertTrue(status.readyToStart)
    XCTAssertEqual(status.primaryLive, false)
    XCTAssertEqual(status.backupLive, true)
    XCTAssertTrue(status.isLive, "backup alone counts as live")
    XCTAssertEqual(status.lastPingAgo, 1200)
    XCTAssertEqual(status.duration, 45)
  }

  /// Absent liveness must stay absent: the broadcaster shows "unknown" rather than "offline",
  /// and proactive failover must not read a missing value as a dead ingest.
  func testIngestStatusKeepsUnreportedLivenessNil() async throws {
    let (repository, _) = makeRepository(status: .ok, json: #"{"readyToStart":false}"#)

    let status = try await repository.ingestStatus(libraryId: 1, streamId: "g")

    XCTAssertNil(status.primaryLive)
    XCTAssertNil(status.backupLive)
    XCTAssertFalse(status.isLive)
  }

  func testPlayDataSplitsControlList() async throws {
    let json = """
    { "videoPlaylistUrl": "https://cdn.example.com/live.m3u8",
      "controls": "play,volume, fullscreen ,", "enableDRM": true, "playerKeyColor": "#ff0000" }
    """
    let (repository, _) = makeRepository(status: .ok, json: json)

    let playData = try await repository.fetchPlayData(libraryId: 1, streamId: "g")

    XCTAssertEqual(playData.controls, ["play", "volume", "fullscreen"])
    XCTAssertTrue(playData.isDRMEnabled)
    XCTAssertEqual(playData.playerKeyColor, "#ff0000")
  }

  func testPlayDataReadsPullZoneId() async throws {
    let (repository, _) = makeRepository(status: .ok, json: #"{ "pullZoneId": 4321 }"#)
    let playData = try await repository.fetchPlayData(libraryId: 1, streamId: "g")
    XCTAssertEqual(playData.pullZoneId, 4321)
  }

  func testPlayDataWithoutPullZoneId() async throws {
    let (repository, _) = makeRepository(status: .ok, json: "{}")
    let playData = try await repository.fetchPlayData(libraryId: 1, streamId: "g")
    XCTAssertNil(playData.pullZoneId)
  }

  func testThumbnailListMapping() async throws {
    let json = #"[{"url":"https://cdn.example.com/1.jpg","timestamp":"2026-07-01T08:20:00Z"}]"#
    let (repository, _) = makeRepository(status: .ok, json: json)

    let thumbnails = try await repository.listThumbnails(libraryId: 1, streamId: "g", limit: 1)

    XCTAssertEqual(thumbnails.count, 1)
    XCTAssertEqual(thumbnails.first?.url, "https://cdn.example.com/1.jpg")
    XCTAssertEqual(thumbnails.first?.timestamp, referenceDate)
  }

  // MARK: - Errors

  func testUnauthorizedCarriesStatusCodeAndIsPermanent() async throws {
    let (repository, _) = makeRepository(status: .unauthorized)

    do {
      _ = try await repository.getLiveStream(libraryId: 1, streamId: "g")
      XCTFail("Expected a failure")
    } catch let error as BunnyLiveStreamError {
      XCTAssertEqual(error.kind, .unauthorized)
      XCTAssertEqual(error.statusCode, 401)
      XCTAssertTrue(error.isPermanent)
    }
  }

  func testNotFoundIsPermanent() async throws {
    let (repository, _) = makeRepository(status: .notFound)

    do {
      _ = try await repository.getLiveStream(libraryId: 1, streamId: "g")
      XCTFail("Expected a failure")
    } catch let error as BunnyLiveStreamError {
      XCTAssertEqual(error.kind, .notFound)
      XCTAssertTrue(error.isPermanent)
    }
  }

  /// The distinction the whole error type exists for: a poll loop keeps going on 5xx.
  func testServerErrorIsTransient() async throws {
    let (repository, _) = makeRepository(status: .internalServerError)

    do {
      _ = try await repository.getLiveStream(libraryId: 1, streamId: "g")
      XCTFail("Expected a failure")
    } catch let error as BunnyLiveStreamError {
      XCTAssertEqual(error.kind, .server)
      XCTAssertEqual(error.statusCode, 500)
      XCTAssertFalse(error.isPermanent, "5xx is worth retrying")
    }
  }

  func testUndocumentedStatusKeepsCodeAndBody() async throws {
    let (repository, _) = makeRepository(status: .init(code: 418), json: #"{"detail":"teapot"}"#)

    do {
      _ = try await repository.getLiveStream(libraryId: 1, streamId: "g")
      XCTFail("Expected a failure")
    } catch let error as BunnyLiveStreamError {
      XCTAssertEqual(error.kind, .unexpected)
      XCTAssertEqual(error.statusCode, 418)
      XCTAssertEqual(error.message, #"{"detail":"teapot"}"#)
    }
  }

  func testGoneMapsToNotFoundAndIsPermanent() async throws {
    let (repository, _) = makeRepository(status: .gone)

    do {
      _ = try await repository.getLiveStream(libraryId: 1, streamId: "g")
      XCTFail("Expected a failure")
    } catch let error as BunnyLiveStreamError {
      XCTAssertEqual(error.kind, .notFound, "410 is as final as 404")
      XCTAssertEqual(error.statusCode, 410)
      XCTAssertTrue(error.isPermanent)
    }
  }

  func testForbiddenMapsToUnauthorized() async throws {
    let (repository, _) = makeRepository(status: .forbidden)

    do {
      _ = try await repository.getLiveStream(libraryId: 1, streamId: "g")
      XCTFail("Expected a failure")
    } catch let error as BunnyLiveStreamError {
      XCTAssertEqual(error.kind, .unauthorized)
      XCTAssertTrue(error.isPermanent)
    }
  }

  /// Endpoints answering with `StatusModel` can report failure inside a 200.
  func testStopSurfacesFailureReportedInsideOk() async throws {
    let json = #"{"success":false,"message":"Stream already ended","statusCode":400}"#
    let (repository, _) = makeRepository(status: .ok, json: json)

    do {
      try await repository.stopLiveStream(libraryId: 1, streamId: "g")
      XCTFail("Expected a failure")
    } catch let error as BunnyLiveStreamError {
      XCTAssertEqual(error.kind, .invalidRequest)
      XCTAssertEqual(error.message, "Stream already ended")
    }
  }

  func testStopSucceedsOnSuccessfulStatus() async throws {
    let (repository, _) = makeRepository(status: .ok, json: #"{"success":true}"#)

    try await repository.stopLiveStream(libraryId: 1, streamId: "g")
  }

  func testDeleteThumbnailAcceptsNoContent() async throws {
    let (repository, _) = makeRepository(status: .noContent)

    try await repository.deleteThumbnail(libraryId: 1, streamId: "g")
  }

  // MARK: - Stream type, auto-start and outputs

  func testStreamTypeAutoStartAndOutputsDecode() async throws {
    let json = """
    {
      "guid": "g",
      "streamType": 1,
      "autoStartOnIngestDetected": true,
      "outputs": [{ "endpoint": "rtmp://new.example.com/app", "streamKey": "new-key" }],
      "rtmpOutputs": [{ "endpoint": "rtmp://old.example.com/app", "streamKey": "old-key" }]
    }
    """
    let (repository, _) = makeRepository(status: .ok, json: json)

    let stream = try await repository.getLiveStream(libraryId: 1, streamId: "g")

    XCTAssertEqual(stream.streamType, .channel)
    XCTAssertEqual(stream.autoStartOnIngestDetected, true)
    XCTAssertEqual(stream.rtmpOutputs, [BunnyRtmpOutput(endpoint: "rtmp://new.example.com/app", streamKey: "new-key")])
  }

  func testOlderResponseFallsBackToRtmpOutputsAndEvent() async throws {
    let json = """
    { "guid": "g", "rtmpOutputs": [{ "endpoint": "rtmp://old.example.com/app", "streamKey": "old-key" }] }
    """
    let (repository, _) = makeRepository(status: .ok, json: json)

    let stream = try await repository.getLiveStream(libraryId: 1, streamId: "g")

    XCTAssertEqual(stream.streamType, .event)
    XCTAssertNil(stream.autoStartOnIngestDetected)
    XCTAssertEqual(stream.rtmpOutputs, [BunnyRtmpOutput(endpoint: "rtmp://old.example.com/app", streamKey: "old-key")])
  }

  func testUnknownStreamTypeReadsAsEvent() {
    XCTAssertEqual(BunnyLiveStreamType(apiValue: 7), .event)
    XCTAssertEqual(BunnyLiveStreamType(apiValue: nil), .event)
    XCTAssertEqual(BunnyLiveStreamType(apiValue: 0), .event)
    XCTAssertEqual(BunnyLiveStreamType(apiValue: 1), .channel)
  }

  func testCreateSendsStreamTypeAutoStartAndOutputs() async throws {
    let (repository, transport) = makeRepository(status: .created, json: #"{"guid":"g","streamType":1}"#)
    let request = BunnyLiveStreamCreateRequest(
      title: "24/7",
      rtmpOutputs: [BunnyRtmpOutput(endpoint: "rtmp://out.example.com/app", streamKey: "k")],
      streamType: .channel,
      autoStartOnIngestDetected: true
    )

    _ = try await repository.createLiveStream(libraryId: 1, request: request)

    let body = try XCTUnwrap(transport.recordedPath.jsonBody)
    XCTAssertEqual(body["streamType"] as? Int, 1)
    XCTAssertEqual(body["autoStartOnIngestDetected"] as? Bool, true)
    XCTAssertNil(body["rtmpOutputs"])
    let outputs = try XCTUnwrap(body["outputs"] as? [[String: Any]])
    XCTAssertEqual(outputs.first?["endpoint"] as? String, "rtmp://out.example.com/app")
  }

  func testCreateLeavesUnsetTypeAndAutoStartOut() async throws {
    let (repository, transport) = makeRepository(status: .created, json: #"{"guid":"g"}"#)

    _ = try await repository.createLiveStream(libraryId: 1, request: BunnyLiveStreamCreateRequest(title: "Show"))

    let body = try XCTUnwrap(transport.recordedPath.jsonBody)
    XCTAssertNil(body["streamType"])
    XCTAssertNil(body["autoStartOnIngestDetected"])
    XCTAssertNil(body["outputs"])
  }

  // MARK: - Patch

  func testPatchSendsMergePatchWithValuesAndNulls() async throws {
    let (repository, transport) = makeRepository(status: .ok, json: #"{"guid":"g","title":"New"}"#)
    var patch = BunnyLiveStreamPatch(title: "New")
    patch.description = .removed
    patch.scheduledStartTime = .removed
    patch.scheduledEndTime = .set(referenceDate)
    patch.streamType = .channel
    patch.recordVod = false

    let stream = try await repository.updateLiveStream(libraryId: 1, streamId: "g", patch: patch)

    XCTAssertEqual(stream.title, "New")
    XCTAssertEqual(transport.recordedPath.method, .patch)
    XCTAssertEqual(transport.recordedPath.value?.path, "/library/1/live/g")
    XCTAssertEqual(transport.recordedPath.contentType, "application/merge-patch+json; charset=utf-8")
    let body = try XCTUnwrap(transport.recordedPath.jsonBody)
    XCTAssertEqual(Set(body.keys), ["title", "description", "scheduledStartTime", "scheduledEndTime", "streamType", "recordVod"])
    XCTAssertEqual(body["title"] as? String, "New")
    XCTAssertTrue(body["description"] is NSNull)
    XCTAssertTrue(body["scheduledStartTime"] is NSNull)
    XCTAssertEqual(body["scheduledEndTime"] as? String, "2026-07-01T08:20:00.000Z")
    XCTAssertEqual(body["streamType"] as? Int, 1)
    XCTAssertEqual(body["recordVod"] as? Bool, false)
  }

  func testPatchSendsOutputsAndRemovesThem() async throws {
    let (repository, transport) = makeRepository(status: .ok, json: #"{"guid":"g"}"#)
    let outputs = [BunnyRtmpOutput(endpoint: "rtmp://out.example.com/app", streamKey: nil)]

    _ = try await repository.updateLiveStream(libraryId: 1, streamId: "g", patch: BunnyLiveStreamPatch(rtmpOutputs: .set(outputs)))
    let sent = try XCTUnwrap(transport.recordedPath.jsonBody?["outputs"] as? [[String: Any]])
    XCTAssertEqual(sent.count, 1)
    XCTAssertEqual(sent.first?["endpoint"] as? String, "rtmp://out.example.com/app")
    XCTAssertNil(sent.first?["streamKey"])
    XCTAssertNil(transport.recordedPath.jsonBody?["rtmpOutputs"])

    _ = try await repository.updateLiveStream(libraryId: 1, streamId: "g", patch: BunnyLiveStreamPatch(rtmpOutputs: .removed))
    XCTAssertTrue(transport.recordedPath.jsonBody?["outputs"] is NSNull)
  }

  func testEmptyPatchSendsEmptyObject() async throws {
    let (repository, transport) = makeRepository(status: .ok, json: #"{"guid":"g"}"#)
    let patch = BunnyLiveStreamPatch()

    XCTAssertTrue(patch.isEmpty)
    _ = try await repository.updateLiveStream(libraryId: 1, streamId: "g", patch: patch)
    XCTAssertEqual(transport.recordedPath.jsonBody?.isEmpty, true)
  }

  func testPatchIsNotEmptyWhenOnlyARemovalIsSet() {
    XCTAssertFalse(BunnyLiveStreamPatch(scheduledEndTime: .removed).isEmpty)
  }

  @available(*, deprecated)
  func testDeprecatedUpdateSendsNonNilFieldsThroughPatch() async throws {
    let (repository, transport) = makeRepository(status: .ok, json: #"{"guid":"g"}"#)
    let request = BunnyLiveStreamUpdateRequest(
      title: "Show",
      scheduledEndTime: referenceDate,
      dvrEnabled: true,
      rtmpOutputs: [BunnyRtmpOutput(endpoint: "rtmp://out.example.com/app", streamKey: "k")]
    )

    _ = try await repository.updateLiveStream(libraryId: 1, streamId: "g", request: request)

    XCTAssertEqual(transport.recordedPath.method, .patch)
    let body = try XCTUnwrap(transport.recordedPath.jsonBody)
    XCTAssertEqual(Set(body.keys), ["title", "scheduledEndTime", "dvrEnabled", "outputs"])
    XCTAssertFalse(body.values.contains { $0 is NSNull })
  }

  func testRefusedPatchIsInvalidRequest() async throws {
    let (repository, _) = makeRepository(status: .badRequest)

    do {
      _ = try await repository.updateLiveStream(libraryId: 1, streamId: "g", patch: BunnyLiveStreamPatch(title: "x"))
      XCTFail("Expected a failure")
    } catch let error as BunnyLiveStreamError {
      XCTAssertEqual(error.kind, .invalidRequest)
      XCTAssertEqual(error.statusCode, 400)
      XCTAssertTrue(error.isPermanent)
    }
  }

  // MARK: - Server reason

  func testRefusedPatchCarriesServerReason() async throws {
    let json = #"{"data":["An event may span at most 12 hours."],"success":false,"message":"Invalid request"}"#
    let (repository, _) = makeRepository(status: .badRequest, json: json)

    do {
      _ = try await repository.updateLiveStream(libraryId: 1, streamId: "g", patch: BunnyLiveStreamPatch(scheduledEndTime: .set(referenceDate)))
      XCTFail("Expected a failure")
    } catch let error as BunnyLiveStreamError {
      XCTAssertEqual(error.kind, .invalidRequest)
      XCTAssertEqual(error.message, "An event may span at most 12 hours.")
      XCTAssertEqual(error.errorDescription, "An event may span at most 12 hours.")
    }
  }

  func testUndocumentedStatusUsesServerReason() async throws {
    let json = #"{"success":false,"message":"The maximum of 3 concurrent live streams was reached."}"#
    let (repository, _) = makeRepository(status: .tooManyRequests, json: json)

    do {
      _ = try await repository.createLiveStream(libraryId: 1, request: BunnyLiveStreamCreateRequest(title: "x"))
      XCTFail("Expected a failure")
    } catch let error as BunnyLiveStreamError {
      XCTAssertEqual(error.statusCode, 429)
      XCTAssertEqual(error.message, "The maximum of 3 concurrent live streams was reached.")
    }
  }

  func testDocumentedServerErrorCarriesReason() async throws {
    let (repository, _) = makeRepository(status: .internalServerError, json: #"{"message":"Ingest is unavailable"}"#)

    do {
      _ = try await repository.getLiveStream(libraryId: 1, streamId: "g")
      XCTFail("Expected a failure")
    } catch let error as BunnyLiveStreamError {
      XCTAssertEqual(error.kind, .server)
      XCTAssertEqual(error.message, "Ingest is unavailable")
    }
  }

  func testUnauthorizedKeepsGenericWording() async throws {
    let (repository, _) = makeRepository(status: .unauthorized, json: #"{"message":"Authorization has been denied"}"#)

    do {
      _ = try await repository.getLiveStream(libraryId: 1, streamId: "g")
      XCTFail("Expected a failure")
    } catch let error as BunnyLiveStreamError {
      XCTAssertEqual(error.kind, .unauthorized)
      XCTAssertNil(error.message)
    }
  }

  func testGeneratedClientStillSeesErrorBodyOutsideTheRepository() async throws {
    let transport = StubTransport(status: .init(code: 418), json: #"{"detail":"teapot"}"#)
    let api = BunnyStreamAPI(accessKey: "k", transport: transport)

    let output = try await api.client.liveStreamGet(path: .init(libraryId: 1, streamId: "g"))

    guard case .undocumented(418, let payload) = output, let body = payload.body else {
      return XCTFail("Expected an undocumented 418 with a body")
    }
    let text = String(decoding: try await Data(collecting: body, upTo: 4096), as: UTF8.self)
    XCTAssertEqual(text, #"{"detail":"teapot"}"#)
  }
}
