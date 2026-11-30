import XCTest
@testable import BunnyStreamPlayer

/// CMCD payloads are RFC 8941 dictionaries; Bunny's CDN and `/cmcd` endpoint reject anything else.
final class CMCDEncoderTests: XCTestCase {

    // MARK: - Bare items

    func test_integer_serializesPlainDigits() {
        XCTAssertEqual(CMCDValue.integer(0).serialized, "0")
        XCTAssertEqual(CMCDValue.integer(-42).serialized, "-42")
        XCTAssertEqual(CMCDValue.integer(1_732_000_000_000).serialized, "1732000000000")
    }

    func test_integer_clampsToFifteenDigits() {
        XCTAssertEqual(CMCDValue.integer(Int64.max).serialized, "999999999999999")
        XCTAssertEqual(CMCDValue.integer(Int64.min).serialized, "-999999999999999")
    }

    func test_decimal_keepsAtMostThreeFractionalDigitsAndAtLeastOne() {
        XCTAssertEqual(CMCDValue.decimal(1.5).serialized, "1.5")
        XCTAssertEqual(CMCDValue.decimal(2).serialized, "2.0")
        XCTAssertEqual(CMCDValue.decimal(0.12345).serialized, "0.123")
        XCTAssertEqual(CMCDValue.decimal(-0.0001).serialized, "0.0")
        XCTAssertEqual(CMCDValue.decimal(.nan).serialized, "0.0")
    }

    func test_string_isQuotedAndEscapesQuoteAndBackslash() {
        XCTAssertEqual(CMCDValue.string("abc").serialized, "\"abc\"")
        XCTAssertEqual(CMCDValue.string("a\"b\\c").serialized, "\"a\\\"b\\\\c\"")
    }

    func test_string_dropsNonPrintableAndNonASCII() {
        XCTAssertEqual(CMCDValue.string("za\u{17C}\u{F3}\u{142}\u{107} a\tb\n").serialized, "\"za ab\"")
    }

    func test_token_isUnquoted() {
        XCTAssertEqual(CMCDValue.token("ps").serialized, "ps")
    }

    func test_boolean_serializesAsRFC8941Boolean() {
        XCTAssertEqual(CMCDValue.boolean(true).serialized, "?1")
        XCTAssertEqual(CMCDValue.boolean(false).serialized, "?0")
    }

    func test_innerList_isSpaceSeparatedInParentheses() {
        XCTAssertEqual(CMCDValue.innerList([.integer(3000), .integer(1500)]).serialized, "(3000 1500)")
        XCTAssertEqual(CMCDValue.innerList([.string("403")]).serialized, "(\"403\")")
        XCTAssertEqual(CMCDValue.innerList([]).serialized, "()")
    }

    // MARK: - Dictionary

    func test_encode_sortsKeysAlphabetically() {
        let encoded = CMCDEncoder.encode(["sid": .string("s"), "bl": .integer(100), "cid": .string("c")])
        XCTAssertEqual(encoded, "bl=100,cid=\"c\",sid=\"s\"")
    }

    func test_encode_sendsTrueAsBareKeyAndOmitsFalse() {
        let encoded = CMCDEncoder.encode(["su": .boolean(true), "bs": .boolean(false), "ot": .token("v")])
        XCTAssertEqual(encoded, "ot=v,su")
    }

    func test_encode_emptyWhenNothingToSend() {
        XCTAssertEqual(CMCDEncoder.encode([:]), "")
        XCTAssertEqual(CMCDEncoder.encode(["bs": .boolean(false)]), "")
    }

    func test_isValidKey() {
        XCTAssertTrue(CMCDEncoder.isValidKey("mtp"))
        XCTAssertTrue(CMCDEncoder.isValidKey("com.example-key_2"))
        XCTAssertFalse(CMCDEncoder.isValidKey("Br"))
        XCTAssertFalse(CMCDEncoder.isValidKey("1st"))
        XCTAssertFalse(CMCDEncoder.isValidKey(""))
    }
}
