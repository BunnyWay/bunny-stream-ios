import XCTest
@testable import BunnyStreamPlayer

/// Beacons must reach `/cmcd` in order, batched, and survive transient failures without piling up.
final class CMCDEventReporterTests: XCTestCase {

    /// Records every request and answers with scripted results (default 204).
    private final class FakeTransport: CMCDBeaconTransport {
        private let lock = NSLock()
        private var _requests: [URLRequest] = []
        private var responses: [Result<Int, Error>]
        var onSend: ((URLRequest) -> Void)?

        init(responses: [Result<Int, Error>] = []) {
            self.responses = responses
        }

        var requests: [URLRequest] { lock.withLock { _requests } }

        var bodies: [String] {
            requests.map { String(decoding: $0.httpBody ?? Data(), as: UTF8.self) }
        }

        func send(_ request: URLRequest, completion: @escaping (Result<Int, Error>) -> Void) {
            let result: Result<Int, Error> = lock.withLock {
                _requests.append(request)
                return responses.isEmpty ? .success(204) : responses.removeFirst()
            }
            onSend?(request)
            DispatchQueue.global().async { completion(result) }
        }
    }

    private let endpoint = URL(string: "https://staging.example/cmcd")!

    private func makeReporter(
        transport: FakeTransport,
        maxBatchSize: Int = 50,
        flushInterval: TimeInterval = 60,
        maxRetries: Int = 2,
        maxQueuedRecords: Int = 500,
        authorization: String? = nil
    ) -> CMCDEventReporter {
        var configuration = CMCDEventReporter.Configuration(endpoint: endpoint)
        configuration.maxBatchSize = maxBatchSize
        configuration.flushInterval = flushInterval
        configuration.maxRetries = maxRetries
        configuration.retryBaseDelay = 0.01
        configuration.maxQueuedRecords = maxQueuedRecords
        configuration.authorization = authorization
        return CMCDEventReporter(configuration: configuration, transport: transport, observesAppLifecycle: false)
    }

    private func record(_ sequenceNumber: Int, event: CMCDEventType = .timeInterval) -> CMCDEventRecord {
        var record = CMCDEventRecord(
            event: event,
            timestamp: 1_732_000_000_000,
            sessionId: "sid",
            contentId: "cid",
            state: .playing,
            streamType: .vod
        )
        record.sequenceNumber = sequenceNumber
        return record
    }

    private func flushAndWait(_ reporter: CMCDEventReporter, timeout: TimeInterval = 2) {
        let done = expectation(description: "flushed")
        reporter.flush { done.fulfill() }
        wait(for: [done], timeout: timeout)
    }

    // MARK: - Request

    func test_flush_postsOneRecordPerLineWithHeaders() {
        let transport = FakeTransport()
        let reporter = makeReporter(transport: transport, authorization: "Basic abc")

        reporter.enqueue(record(0))
        reporter.enqueue(record(1, event: .playState))
        flushAndWait(reporter)

        XCTAssertEqual(transport.requests.count, 1)
        let request = transport.requests[0]
        XCTAssertEqual(request.url, endpoint)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/cmcd")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Basic abc")
        XCTAssertNotNil(request.value(forHTTPHeaderField: "User-Agent"))
        XCTAssertEqual(transport.bodies[0], record(0).encoded + "\n" + record(1, event: .playState).encoded)
    }

    func test_flush_withNothingQueued_completesWithoutSending() {
        let transport = FakeTransport()
        flushAndWait(makeReporter(transport: transport))
        XCTAssertTrue(transport.requests.isEmpty)
    }

    // MARK: - Batching

    func test_records_waitForTheFlushInterval() {
        let transport = FakeTransport()
        let sent = expectation(description: "sent after interval")
        transport.onSend = { _ in sent.fulfill() }
        let reporter = makeReporter(transport: transport, flushInterval: 0.05)

        reporter.enqueue(record(0))
        reporter.enqueue(record(1))

        wait(for: [sent], timeout: 2)
        XCTAssertEqual(transport.bodies.first?.split(separator: "\n").count, 2)
    }

    func test_fullBatch_isSentWithoutWaitingAndSplitByMaxBatchSize() {
        let transport = FakeTransport()
        let reporter = makeReporter(transport: transport, maxBatchSize: 2)

        (0..<5).forEach { reporter.enqueue(record($0)) }
        flushAndWait(reporter)

        XCTAssertEqual(transport.bodies.map { $0.split(separator: "\n").count }, [2, 2, 1])
    }

    func test_flushImmediately_sendsWithoutWaitingForTheInterval() {
        let transport = FakeTransport()
        let sent = expectation(description: "sent")
        transport.onSend = { _ in sent.fulfill() }
        let reporter = makeReporter(transport: transport)

        reporter.enqueue(record(0, event: .error), flushImmediately: true)

        wait(for: [sent], timeout: 1)
    }

    func test_recordsKeepTheirOrderAcrossBatches() {
        let transport = FakeTransport()
        let reporter = makeReporter(transport: transport, maxBatchSize: 3)

        (0..<10).forEach { reporter.enqueue(record($0)) }
        flushAndWait(reporter)

        let sequence = transport.bodies
            .flatMap { $0.split(separator: "\n") }
            .compactMap { line in line.split(separator: ",").first { $0.hasPrefix("sn=") }.map { Int($0.dropFirst(3))! } }
        XCTAssertEqual(sequence, Array(0..<10))
    }

    func test_queueOverflow_dropsTheOldestRecords() {
        let transport = FakeTransport()
        let reporter = makeReporter(transport: transport, maxBatchSize: 100, maxQueuedRecords: 3)

        (0..<5).forEach { reporter.enqueue(record($0)) }
        flushAndWait(reporter)

        XCTAssertEqual(transport.bodies, [[2, 3, 4].map { record($0).encoded }.joined(separator: "\n")])
    }

    // MARK: - Failures

    func test_serverErrorAndNetworkError_areRetriedThenSucceed() {
        let transport = FakeTransport(responses: [.success(503), .failure(URLError(.notConnectedToInternet)), .success(204)])
        let reporter = makeReporter(transport: transport)

        reporter.enqueue(record(0))
        flushAndWait(reporter)

        XCTAssertEqual(transport.requests.count, 3)
        XCTAssertEqual(Set(transport.bodies), [record(0).encoded])
    }

    func test_retriesStopAfterMaxRetriesAndTheBatchIsDropped() {
        let transport = FakeTransport(responses: [.success(500), .success(500), .success(500), .success(204)])
        let reporter = makeReporter(transport: transport, maxRetries: 2)

        reporter.enqueue(record(0))
        flushAndWait(reporter)
        reporter.enqueue(record(1))
        flushAndWait(reporter)

        XCTAssertEqual(transport.requests.count, 4)
        XCTAssertEqual(transport.bodies.last, record(1).encoded)
    }

    func test_clientError_isNotRetried() {
        let transport = FakeTransport(responses: [.success(400)])
        let reporter = makeReporter(transport: transport)

        reporter.enqueue(record(0))
        flushAndWait(reporter)

        XCTAssertEqual(transport.requests.count, 1)
    }

    func test_requestTimeout_isRetried() {
        let transport = FakeTransport(responses: [.success(408)])
        let reporter = makeReporter(transport: transport)

        reporter.enqueue(record(0))
        flushAndWait(reporter)

        XCTAssertEqual(transport.requests.count, 2)
    }

    func test_tooManyRequests_isRetried() {
        let transport = FakeTransport(responses: [.success(429)])
        let reporter = makeReporter(transport: transport)

        reporter.enqueue(record(0))
        flushAndWait(reporter)

        XCTAssertEqual(transport.requests.count, 2)
    }

    // MARK: - Configuration

    override func tearDown() {
        CMCDConfiguration.isEventModeEnabled = false
        CMCDConfiguration.eventEndpoint = CMCDConfiguration.defaultEventEndpoint
        CMCDConfiguration.eventBasicAuth = nil
        super.tearDown()
    }

    func test_defaultConfiguration_isOffAndTargetsThePlayerPullZone() {
        XCTAssertEqual(CMCDConfiguration.defaultEventEndpoint.absoluteString, "https://player.mediadelivery.net/cmcd")
        XCTAssertEqual(CMCDConfiguration.eventEndpoint, CMCDConfiguration.defaultEventEndpoint)
        XCTAssertFalse(CMCDConfiguration.isEventModeEnabled)
        XCTAssertNil(CMCDEventReporter.reporter(pullZoneId: 1, videoLibraryId: 2))
    }

    func test_endpointURL_carriesPullZoneAndLibrary() {
        let endpoint = CMCDEventEndpoint(endpoint: endpoint, pullZoneId: 123, videoLibraryId: 694192)
        XCTAssertEqual(endpoint.url.absoluteString, "https://staging.example/cmcd?pullZoneId=123&videoLibraryId=694192")
    }

    func test_endpointURL_withoutIdsIsTheEndpoint() {
        XCTAssertEqual(CMCDEventEndpoint(endpoint: endpoint).url, endpoint)
    }

    func test_endpointURL_keepsParametersTheEndpointAlreadyHas() {
        let configured = URL(string: "https://staging.example/cmcd?key=1&pullZoneId=9")!
        let endpoint = CMCDEventEndpoint(endpoint: configured, pullZoneId: 123, videoLibraryId: 5)
        XCTAssertEqual(endpoint.url.absoluteString, "https://staging.example/cmcd?key=1&pullZoneId=9&videoLibraryId=5")
    }

    func test_reporter_usesConfiguredEndpointAndBasicAuth() {
        CMCDConfiguration.isEventModeEnabled = true
        CMCDConfiguration.eventEndpoint = endpoint
        CMCDConfiguration.eventBasicAuth = CMCDBasicAuth(user: "user", password: "secret")

        let reporter = CMCDEventReporter.reporter(pullZoneId: 7, videoLibraryId: 8)

        XCTAssertEqual(reporter?.configuration.endpoint.absoluteString, "https://staging.example/cmcd?pullZoneId=7&videoLibraryId=8")
        XCTAssertEqual(reporter?.configuration.authorization, "Basic " + Data("user:secret".utf8).base64EncodedString())
        XCTAssertTrue(reporter === CMCDEventReporter.reporter(pullZoneId: 7, videoLibraryId: 8))
        XCTAssertFalse(reporter === CMCDEventReporter.reporter(pullZoneId: 9, videoLibraryId: 8))
    }

    func test_reporter_nilForNonHTTPEndpoint() {
        CMCDConfiguration.isEventModeEnabled = true
        CMCDConfiguration.eventEndpoint = URL(string: "ftp://staging.example/cmcd")!
        XCTAssertNil(CMCDEventReporter.reporter(pullZoneId: 1, videoLibraryId: 2))
    }

    func test_basicAuthDescription_hidesPassword() {
        XCTAssertFalse(CMCDBasicAuth(user: "user", password: "secret").description.contains("secret"))
    }
}
