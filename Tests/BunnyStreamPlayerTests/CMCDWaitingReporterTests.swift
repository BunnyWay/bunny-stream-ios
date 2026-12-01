import XCTest
@testable import BunnyStreamPlayer

/// A live stream that has not started is reported as `ce` "waiting": at once, then every 30 s, in
/// the session the player continues.
final class CMCDWaitingReporterTests: XCTestCase {

    private var sent: [CMCDEventRecord] = []
    private let clock: Int64 = 1_732_000_000_000

    private func makeReporter() -> CMCDWaitingReporter {
        CMCDWaitingReporter(now: { [clock] in clock }) { [unowned self] record, _ in sent.append(record) }
    }

    private func makeSession() -> CMCDSession {
        CMCDSession(contentId: "stream-1", streamType: .live, sessionId: "sid-1")
    }

    func test_waitingStart_sendsACustomWaitingRecordAtOnce() {
        let reporter = makeReporter()
        reporter.setWaiting(true, session: makeSession())

        XCTAssertEqual(sent.count, 1)
        let record = sent[0]
        XCTAssertEqual(record.event, .custom)
        XCTAssertEqual(record.customEventName, "waiting")
        XCTAssertNil(record.state)
        XCTAssertEqual(record.streamType, .live)
        XCTAssertEqual(record.sessionId, "sid-1")
        XCTAssertEqual(record.contentId, "stream-1")
        XCTAssertEqual(record.sequenceNumber, 1)
        XCTAssertEqual(record.timestamp, clock)
        XCTAssertNil(record.playheadMs)
        XCTAssertNil(record.bufferLengthMs)
    }

    func test_waitingRecord_encodingHasNoState() {
        let reporter = makeReporter()
        reporter.setWaiting(true, session: makeSession())
        XCTAssertEqual(
            sent[0].encoded,
            "cen=\"waiting\",cid=\"stream-1\",e=ce,sf=h,sid=\"sid-1\",sn=1,st=l,ts=\(clock),v=2"
        )
    }

    func test_stillWaiting_doesNotRepeatTheStartRecord_butTheIntervalDoes() {
        let reporter = makeReporter()
        let session = makeSession()
        reporter.setWaiting(true, session: session)
        reporter.setWaiting(true, session: session)
        XCTAssertEqual(sent.count, 1)

        reporter.sendRecord()
        XCTAssertEqual(sent.map(\.sequenceNumber), [1, 2])
    }

    func test_waitingEnd_stopsTheRecords() {
        let reporter = makeReporter()
        reporter.setWaiting(true, session: makeSession())
        reporter.setWaiting(false, session: makeSession())

        reporter.sendRecord()

        XCTAssertEqual(sent.count, 1)
        XCTAssertFalse(reporter.isWaiting)
    }

    func test_waiting_clearsTheSessionsPlaybackState() {
        let session = makeSession()
        session.reportedState = .fatalError
        makeReporter().setWaiting(true, session: session)
        XCTAssertNil(session.reportedState)
    }

    func test_newSession_startsWaitingAgain() {
        let reporter = makeReporter()
        reporter.setWaiting(true, session: makeSession())
        reporter.setWaiting(true, session: CMCDSession(contentId: "stream-1", streamType: .live, sessionId: "sid-2"))
        XCTAssertEqual(sent.map(\.sessionId), ["sid-1", "sid-2"])
    }
}
