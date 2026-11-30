import BunnyStreamAPI
import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Sends a POST and reports the HTTP status, or the transport error. Abstracted for tests.
protocol CMCDBeaconTransport {
    func send(_ request: URLRequest, completion: @escaping (Result<Int, Error>) -> Void)
}

struct URLSessionBeaconTransport: CMCDBeaconTransport {
    let session: URLSession

    func send(_ request: URLRequest, completion: @escaping (Result<Int, Error>) -> Void) {
        session.dataTask(with: request) { _, response, error in
            if let error {
                completion(.failure(error))
            } else {
                completion(.success((response as? HTTPURLResponse)?.statusCode ?? 0))
            }
        }
        .resume()
    }
}

/// Batches CMCD event-mode records and POSTs them to Bunny's `/cmcd` endpoint, one record per line.
///
/// - Records go out at most ``Configuration/flushInterval`` after they are enqueued, sooner when a
///   batch fills up or a record asks for an immediate flush (fatal error, end of playback).
/// - One batch is in flight at a time. A batch that fails on the network, a 5xx or a 429 is retried
///   with exponential backoff, then dropped; any other 4xx is dropped at once — resending can't help.
/// - Everything queued is flushed when the app goes to the background, under a background task.
/// - Records are only kept in memory: whatever has not been sent when the process dies is lost.
///
/// Thread-safe: every method may be called from any thread. Order of records is preserved.
final class CMCDEventReporter {
    struct Configuration {
        var endpoint: URL
        /// Value of the `Authorization` header, for the basic-auth staging endpoint.
        var authorization: String?
        var maxBatchSize = 50
        var flushInterval: TimeInterval = 5
        var maxRetries = 2
        var retryBaseDelay: TimeInterval = 1
        /// Above this the oldest records are dropped, so a long offline stretch can't grow memory.
        var maxQueuedRecords = 500
        var requestTimeout: TimeInterval = 10
    }

    static let contentType = "text/cmcd"

    /// The process-wide reporter, configured from ``CMCDConfiguration``.
    static let shared = CMCDEventReporter(configuration: CMCDConfiguration.eventReporterConfiguration)

    let configuration: Configuration
    private let transport: CMCDBeaconTransport
    private let queue = DispatchQueue(label: "net.bunny.cmcd.events", qos: .utility)

    // Guarded by `queue`.
    private var pending: [CMCDEventRecord] = []
    private var isSending = false
    private var flushTimer: DispatchWorkItem?
    private var flushCompletions: [() -> Void] = []
    private var backgroundObserver: NSObjectProtocol?

    init(
        configuration: Configuration,
        transport: CMCDBeaconTransport = URLSessionBeaconTransport(session: URLSession(configuration: .ephemeral)),
        observesAppLifecycle: Bool = true
    ) {
        self.configuration = configuration
        self.transport = transport
        if observesAppLifecycle { observeBackgrounding() }
    }

    deinit {
        backgroundObserver.map(NotificationCenter.default.removeObserver)
    }

    /// Queues a record. `flushImmediately` sends it (and anything before it) without waiting.
    func enqueue(_ record: CMCDEventRecord, flushImmediately: Bool = false) {
        queue.async { [self] in
            pending.append(record)
            if pending.count > configuration.maxQueuedRecords {
                let overflow = pending.count - configuration.maxQueuedRecords
                pending.removeFirst(overflow)
                log("queue full, dropped \(overflow) oldest record(s)")
            }
            if flushImmediately || pending.count >= configuration.maxBatchSize {
                sendNextBatch()
            } else {
                scheduleFlush()
            }
        }
    }

    /// Sends everything queued now. `completion` runs (on a background queue) once the queue is
    /// empty — sent or dropped — so callers can end a background task.
    func flush(completion: (() -> Void)? = nil) {
        queue.async { [self] in
            if let completion { flushCompletions.append(completion) }
            sendNextBatch()
        }
    }
}

// MARK: - Sending

private extension CMCDEventReporter {
    func scheduleFlush() {
        guard flushTimer == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.flushTimer = nil
            self?.sendNextBatch()
        }
        flushTimer = work
        queue.asyncAfter(deadline: .now() + configuration.flushInterval, execute: work)
    }

    /// Must run on `queue`.
    func sendNextBatch() {
        flushTimer?.cancel()
        flushTimer = nil
        guard !isSending else { return }
        guard !pending.isEmpty else {
            finishFlushes()
            return
        }
        let batch = Array(pending.prefix(configuration.maxBatchSize))
        pending.removeFirst(batch.count)
        isSending = true
        send(batch, attempt: 0)
    }

    func send(_ batch: [CMCDEventRecord], attempt: Int) {
        transport.send(makeRequest(for: batch)) { [weak self] result in
            guard let self else { return }
            self.queue.async {
                self.handle(result, for: batch, attempt: attempt)
            }
        }
    }

    func handle(_ result: Result<Int, Error>, for batch: [CMCDEventRecord], attempt: Int) {
        let retryable: Bool
        switch result {
        case .success(let status) where (200...299).contains(status):
            completeBatch()
            return
        case .success(let status):
            retryable = status == 429 || status >= 500 || status == 0
            log("beacon HTTP \(status) (\(batch.count) record(s))")
        case .failure(let error):
            retryable = true
            log("beacon failed — \(error.localizedDescription)")
        }

        guard retryable, attempt < configuration.maxRetries else {
            log("dropped \(batch.count) record(s)")
            completeBatch()
            return
        }
        let delay = configuration.retryBaseDelay * pow(2, Double(attempt))
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.send(batch, attempt: attempt + 1)
        }
    }

    func completeBatch() {
        isSending = false
        if pending.count >= configuration.maxBatchSize || !flushCompletions.isEmpty {
            sendNextBatch()
        } else if !pending.isEmpty {
            scheduleFlush()
        }
    }

    func finishFlushes() {
        let completions = flushCompletions
        flushCompletions = []
        completions.forEach { $0() }
    }

    func makeRequest(for batch: [CMCDEventRecord]) -> URLRequest {
        var request = URLRequest(url: configuration.endpoint, timeoutInterval: configuration.requestTimeout)
        request.httpMethod = "POST"
        request.httpBody = Data(CMCDEventRecord.encodeBatch(batch).utf8)
        request.setValue(Self.contentType, forHTTPHeaderField: "Content-Type")
        request.setValue(SDKInfo.userAgent, forHTTPHeaderField: SDKInfo.userAgentHeaderField)
        if let authorization = configuration.authorization {
            request.setValue(authorization, forHTTPHeaderField: "Authorization")
        }
        return request
    }

    func log(_ message: String) {
        #if DEBUG
        print("[BunnyStreamPlayer] CMCD \(message)")
        #endif
    }
}

// MARK: - App lifecycle

private extension CMCDEventReporter {
    func observeBackgrounding() {
        #if canImport(UIKit) && !os(watchOS)
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.flushInBackground()
        }
        #endif
    }

    #if canImport(UIKit) && !os(watchOS)
    func flushInBackground() {
        let application = UIApplication.shared
        var taskId = UIBackgroundTaskIdentifier.invalid
        let endTask = {
            DispatchQueue.main.async {
                guard taskId != .invalid else { return }
                application.endBackgroundTask(taskId)
                taskId = .invalid
            }
        }
        taskId = application.beginBackgroundTask(withName: "net.bunny.cmcd.flush", expirationHandler: endTask)
        flush(completion: endTask)
    }
    #endif
}
