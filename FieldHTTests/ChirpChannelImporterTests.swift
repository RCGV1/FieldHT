import XCTest
@testable import FieldHT

final class ChirpChannelImporterTests: XCTestCase {
    private let headers = "Location,Name,Frequency,Duplex,Offset,Tone,rToneFreq,cToneFreq,CrossMode,Mode,Skip,Comment"

    func testChirpExportPreservesTxOnlyRxOnlySplitAndSimplex() throws {
        let csv = [
            "\u{FEFF}" + headers,
            #"1,"Local, VHF",146.940000,-,0.600000,Tone,100.0,88.5,,FM,,"quoted ""and"#,
            #"multiline"" comment""#,
            "2,Monitor,162.550000,off,0.000000,Cross,100.0,123.0,->Tone,NFM,S,",
            "3,Split,145.612500,split,145.012500,Cross,88.5,123.0,Tone->Tone,NFM,,",
            "4,Simplex,146.520000,,0.600000,,88.5,88.5,,FM,,",
            "5,RPT,147.360000,+,0.600000,TSQL,88.5,100.0,,FM,,"
        ].joined(separator: "\r\n")
        let plan = try XCTUnwrap(ChirpChannelImporter.parse(csv))
        XCTAssertEqual(plan.notes, [])
        XCTAssertEqual(plan.channels.count, 5)
        XCTAssertEqual(plan.channels[0].name, "Local, VHF")
        XCTAssertEqual(plan.channels[0].txFreq, 146.34, accuracy: 0.000001)
        XCTAssertEqual(plan.channels[0].txSubAudio, .frequency(100))
        XCTAssertNil(plan.channels[0].rxSubAudio)
        XCTAssertTrue(plan.channels[1].txDisable)
        XCTAssertFalse(plan.channels[1].scan)
        XCTAssertEqual(plan.channels[1].rxSubAudio, .frequency(123))
        XCTAssertNil(plan.channels[1].txSubAudio)
        XCTAssertEqual(plan.channels[2].txFreq, 145.0125)
        XCTAssertEqual(plan.channels[2].txSubAudio, .frequency(88.5))
        XCTAssertEqual(plan.channels[2].rxSubAudio, .frequency(123))
        XCTAssertEqual(plan.channels[3].txFreq, 146.52)
        XCTAssertNil(plan.channels[3].txSubAudio)
        XCTAssertEqual(plan.channels[4].txFreq, 147.96, accuracy: 0.000001)
        XCTAssertEqual(plan.channels[4].txSubAudio, .frequency(100))
        XCTAssertEqual(plan.channels[4].rxSubAudio, .frequency(100))
    }

    func testUnsupportedRowsAreReportedWithoutChangingTheirMeaning() throws {
        let csv = [
            headers,
            "1,Digital,433.1000,+,1.600,DTCS,88.5,88.5,,DMR,,",
            "2,Tone,146.9400,-,0.600,DTCS,88.5,88.5,,FM,,",
            "3,Invalid,146.9400,-,,Tone,88.5,88.5,,FM,,"
        ].joined(separator: "\n")
        let plan = try XCTUnwrap(ChirpChannelImporter.parse(csv))
        XCTAssertTrue(plan.channels.isEmpty)
        XCTAssertEqual(plan.notes.count, 3)
    }

    func testFieldHTCSVRemainsAvailableToItsOwnImporter() throws {
        XCTAssertNil(try ChirpChannelImporter.parse("title,tx_freq,rx_freq\nTest,14652000,14652000"))
    }
}
