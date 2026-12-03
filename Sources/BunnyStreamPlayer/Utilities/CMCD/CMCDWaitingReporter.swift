import Foundation

/// Reports a live stream that has not started yet — offline, counting down or showing its
/// pre-stream trailer — as CMCD v2 `ce` records with `cen="waiting"`: one when waiting starts, then
/// one every 30 s while it lasts.
///
/// The records belong to the live session, so the player that takes over once the stream plays
/// continues the same `sid` and `sn`. They carry no `sta` and no playback keys: there is no
/// playback yet (Bunny's spec, as the Android SDK sends them).
///
/// Main thread only.
final class CMCDWaitingReporter {
    static let eventName = "waiting"
    static let interval: TimeInterval = 30

    private let send: (_ record: CMCDEventRecord, _ session: CMCDSession) -> Void
    private let now: () -> Int64
    private var session: CMCDSession?
    private var timer: Timer?

    /// - Parameter send: receives each record and the session it belongs to; resolves the reporter
    ///   when the record is sent, so a pull zone learned after waiting started is used from then on.
    init(
        now: @escaping () -> Int64 = CMCDPlaybackObserver.currentTimeMs,
        send: @escaping (_ record: CMCDEventRecord, _ session: CMCDSession) -> Void
    ) {
        self.now = now
        self.send = send
    }

    deinit {
        timer?.invalidate()
    }

    var isWaiting: Bool { session != nil }

    /// Starts or ends waiting for `session`. Starting sends a record at once; repeated calls while
    /// already waiting for the same session do nothing.
    func setWaiting(_ waiting: Bool, session: CMCDSession) {
        guard waiting else { return stop() }
        guard self.session !== session else { return }
        stop()
        self.session = session
        // Waiting is not playback: a player that starts after it opens with its own first state.
        session.reportedState = nil
        sendRecord()
        let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in self?.sendRecord() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        session = nil
    }

    /// One `ce` "waiting" record. Internal so tests can drive the 30 s interval.
    func sendRecord() {
        guard let session else { return }
        var record = CMCDEventRecord(
            event: .custom,
            timestamp: now(),
            sessionId: session.sessionId,
            contentId: session.contentId,
            state: nil,
            streamType: .live
        )
        record.customEventName = Self.eventName
        record.sequenceNumber = session.nextSequenceNumber()
        send(record, session)
    }
}
