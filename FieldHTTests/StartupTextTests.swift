import Foundation
import XCTest
@testable import FieldHT

final class StartupTextTests: XCTestCase {
    func testRecordPreservesColorAndAcceptsWordPadding() throws {
        let record = try StartupText(record: Data([0x12, 0x34, 0x56, 0x78, 0x41, 0]))
        XCTAssertEqual(record.color, 0x12345678)
        XCTAssertEqual(record.text, "A")
        XCTAssertThrowsError(try StartupText(record: Data([0, 0, 0])))
        XCTAssertThrowsError(try StartupText(record: Data([0, 0, 0, 0, 0xFF, 0])))
        XCTAssertThrowsError(try StartupText(record: Data([0, 0, 0, 0, 0x41, 0, 0x42, 0])))
    }

    func testMissingRecordUsesRadioNameAndDefaultColor() throws {
        let missing = try StartupText(record: Data())
        XCTAssertEqual(missing.text, "")
        XCTAssertEqual(missing.color, 0)
        let clearedWithStoredColor = try StartupText(record: Data([0x12, 0x34, 0x56, 0x78]))
        XCTAssertEqual(clearedWithStoredColor.text, "")
        XCTAssertEqual(clearedWithStoredColor.color, 0x12345678)
    }

    func testValidationLimitsBytesLinesAndControls() throws {
        try StartupText.validate(String(repeating: "é", count: 125))
        XCTAssertThrowsError(try StartupText.validate(String(repeating: "é", count: 126)))
        try StartupText.validate("1\n2\n3\n4\n5\n6")
        XCTAssertThrowsError(try StartupText.validate("1\n2\n3\n4\n5\n6\n7"))
        XCTAssertThrowsError(try StartupText.validate("abc\u{0}"))
    }
}
