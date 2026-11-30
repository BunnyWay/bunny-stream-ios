import XCTest
@testable import BunnyStreamPlayer

/// Event-mode records: one RFC 8941 dictionary per line, with the keys Bunny's spec requires.
final class CMCDEventRecordTests: XCTestCase {

    private func record(
        event: CMCDEventType = .timeInterval,
        state: CMCDPlayerState = .playing,
        streamType: CMCDStreamType = .vod
    ) -> CMCDEventRecord {
        CMCDEventRecord(
            event: event,
            timestamp: 1_732_000_000_000,
            sessionId: "6e2fb550-c457-11e9-bb97-0800200c9a66",
            contentId: "video-guid",
            state: state,
            streamType: streamType
        )
    }

    func test_minimalRecord_containsAllRequiredKeysSorted() {
        XCTAssertEqual(
            record().encoded,
            "cid=\"video-guid\",e=t,sf=h,sid=\"6e2fb550-c457-11e9-bb97-0800200c9a66\",st=v,sta=p,ts=1732000000000,v=2"
        )
    }

    func test_fullRecord_encodesListsAndOptionalKeys() {
        var record = record(event: .bitrateChange, streamType: .live)
        record.sequenceNumber = 7
        record.playheadMs = 12_345
        record.bufferLengthMs = 8_000
        record.bitrateKbps = 3_000
        record.measuredThroughputKbps = 25_400
        XCTAssertEqual(
            record.encoded,
            "bl=(8000),br=(3000),cid=\"video-guid\",e=bc,mtp=(25400),pt=12345,sf=h,"
                + "sid=\"6e2fb550-c457-11e9-bb97-0800200c9a66\",sn=7,st=l,sta=p,ts=1732000000000,v=2"
        )
    }

    func test_errorRecord_sendsErrorCodeAsStringList() {
        var record = record(event: .error, state: .fatalError)
        record.errorCode = "403"
        XCTAssertTrue(record.encoded.contains("ec=(\"403\")"))
        XCTAssertTrue(record.encoded.contains("e=e,"))
        XCTAssertTrue(record.encoded.contains("sta=f"))
    }

    func test_customWaitingRecord() {
        var record = record(event: .custom, state: .preloading, streamType: .live)
        record.customEventName = "waiting"
        XCTAssertTrue(record.encoded.contains("cen=\"waiting\""))
        XCTAssertTrue(record.encoded.contains("e=ce,"))
    }

    func test_negativeTimesAreClampedToZero() {
        var record = record()
        record.playheadMs = -5
        record.bufferLengthMs = -1
        XCTAssertTrue(record.encoded.contains("pt=0"))
        XCTAssertTrue(record.encoded.contains("bl=(0)"))
    }

    func test_extraKeysAreIncludedButNeverOverrideTypedFields() {
        var record = record()
        record.extra = ["pr": .decimal(1.25), "sid": .string("spoofed")]
        XCTAssertTrue(record.encoded.contains("pr=1.25"))
        XCTAssertTrue(record.encoded.contains("sid=\"6e2fb550-c457-11e9-bb97-0800200c9a66\""))
        XCTAssertFalse(record.encoded.contains("spoofed"))
    }

    func test_encodeBatch_isOneRecordPerLine() {
        let batch = CMCDEventRecord.encodeBatch([record(), record(event: .playState, state: .paused)])
        let lines = batch.split(separator: "\n")
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines[1].contains("e=ps"))
        XCTAssertTrue(lines[1].contains("sta=a"))
    }
}
