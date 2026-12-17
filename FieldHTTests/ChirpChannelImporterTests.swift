import XCTest
import UIKit
@testable import FieldHT

final class ChirpChannelImporterTests: XCTestCase {
    private let headers = "Location,Name,Frequency,Duplex,Offset,Tone,rToneFreq,cToneFreq,CrossMode,Mode,Skip,Comment"

    private func parseDocument(_ text: String, extension ext: String = "csv") throws -> [Channel] {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + ext)
        defer { try? FileManager.default.removeItem(at: url) }
        try text.write(to: url, atomically: true, encoding: .utf8)
        let parsed = try AIChannelImporter.parseDeterministicChannels(from: url)
        return try XCTUnwrap(parsed)
    }

    func testDocumentPreservesHertzAndIndependentTones() throws {
        let text = #"""
        Name,Frequency,TX Tone,RX Tone,TX MHz,Mode
        "A, ""B""",145.0125,100,CSQ,145.6125,NFM
        123,146.52,,123.0,146.52,FM
        """#
        let rows = try parseDocument(text)
        XCTAssertEqual(rows.count, 2)
        let first = try XCTUnwrap(rows.first)
        XCTAssertEqual(first.name, #"A, "B""#)
        XCTAssertEqual(first.rxFreq, 145.0125)
        XCTAssertEqual(first.txFreq, 145.6125)
        XCTAssertEqual(first.txSubAudio, .frequency(100))
        XCTAssertNil(first.rxSubAudio)
        XCTAssertEqual(first.bandwidth, .narrow)
        let second = try XCTUnwrap(rows.last)
        XCTAssertEqual(second.name, "123")
        XCTAssertEqual(second.rxSubAudio, .frequency(123))
        XCTAssertNil(second.txSubAudio)
    }

    func testDocumentDoesNotInventTransmitFrequencies() throws {
        let rows = try parseDocument("Name;RX;TX\r\nA;146.52;OFF\r\nB;146.52;N/A\r\nC;146.52;\r\nD;146.52;435.125")
        XCTAssertEqual(rows.map(\.txDisable), [true, true, true, false])
        XCTAssertEqual(rows.last?.txFreq, 435.125)
        let receiveOnly = try parseDocument("Name|Frequency|TX Tone\nSky|146.520|100.0", extension: "txt")
        XCTAssertEqual(receiveOnly.first?.txDisable, true)
        XCTAssertEqual(receiveOnly.first?.txFreq, 146.52)
    }

    func testDocumentFullHeadersPreserveSharedToneAndRejectOutOfRangeRows() throws {
        let text = "Name,Receive Frequency (MHz),Transmit Frequency (MHz),CTCSS (Hz)\nLocal,146.52,146.52,88.5\nInvalid,1073.741824,146.52,100"
        let rows = try parseDocument(text)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.txDisable, false)
        XCTAssertEqual(rows.first?.txSubAudio, .frequency(88.5))
        XCTAssertEqual(rows.first?.rxSubAudio, .frequency(88.5))
        XCTAssertThrowsError(try parseDocument("Name,Frequency,TX\nBad,NaN,146.52")) { error in
            guard case AIImportError.noChannelsFound = error else {
                return XCTFail("Recognized invalid tables must not enter model fallback.")
            }
        }
    }

    func testDocumentKeepsEmptyTSVColumnsAndSignedOffsets() throws {
        let rows = try parseDocument("Name\tRX MHz\tOffset\tTX Tone\n\t146.9375 MHz\t-0.600\t100.0\nCafé東京1\t146.52\t0\t", extension: "tsv")
        XCTAssertEqual(rows.count, 2)
        let first = try XCTUnwrap(rows.first)
        XCTAssertEqual(first.txFreq, 146.3375, accuracy: 0.000001)
        XCTAssertNil(first.rxSubAudio)
        XCTAssertEqual(rows.last?.name, "Café東")
        XCTAssertEqual(rows.last?.txFreq, 146.52)
        XCTAssertEqual(rows.last?.txDisable, false)
    }

    func testICS205DocumentPreservesFractionalKilohertzAndReceiveOnly() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        let pdf = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 800, height: 240))
        try pdf.writePDF(to: url) { context in
            context.beginPage()
            let lines = ["ICS 205 RX Freq TX Freq",
                         "1 OPS ALPHA 145.0125 N CSQ 145.6125 N 100.0 A",
                         "2 OPS BRAVO 146.5200 W CSQ N/A W CSQ A"]
            for (index, line) in lines.enumerated() {
                (line as NSString).draw(at: CGPoint(x: 20, y: 20 + index * 32), withAttributes: [.font: UIFont.systemFont(ofSize: 14)])
            }
        }
        let rows = try XCTUnwrap(AIChannelImporter.parseStructuredPDFChannels(from: url))
        XCTAssertEqual(rows.map(\.name), ["ALPHA", "BRAVO"])
        XCTAssertEqual(rows.first?.rxFreq, 145.0125)
        XCTAssertEqual(rows.first?.txFreq, 145.6125)
        XCTAssertEqual(rows.first?.txSubAudio, .frequency(100))
        XCTAssertEqual(rows.last?.txDisable, true)
    }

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

    func testDTCSUsesStockDecimalLabelsAndIndependentPolarities() throws {
        let csv = [
            headers + ",DtcsCode,RxDtcsCode,DtcsPolarity",
            "1,DCS,146.520000,,0.0,Cross,88.5,88.5,DTCS->DTCS,FM,,,023,754,RN"
        ].joined(separator: "\n")
        let plan = try XCTUnwrap(ChirpChannelImporter.parse(csv))
        XCTAssertEqual(plan.notes, [])
        let channel = try XCTUnwrap(plan.channels.first)
        XCTAssertEqual(channel.txSubAudio, .dcs(DCS(n: 47)))
        XCTAssertEqual(channel.rxSubAudio, .dcs(DCS(n: 754)))
        XCTAssertEqual(DCS.inverseCodes.count, 104)
        for (code, inverse) in DCS.inverseCodes {
            XCTAssertEqual(DCS.inverseCodes[inverse], code)
        }
        let readback = try ProtocolDecoder.decodeChannel(ProtocolEncoder.encodeChannel(channel))
        XCTAssertEqual(readback.txSubAudio, channel.txSubAudio)
        XCTAssertEqual(readback.rxSubAudio, channel.rxSubAudio)
    }

    func testMacCSVPreservesSparseSlotsAndUnspecifiedOptions() throws {
        let csv = "\u{FEFF}Slot,RX MHz,TX MHz,Name\r\n" + #"7,,,"Local, ""7""""# + "\r\n2,146.52,,"
        XCTAssertTrue(try SlotChannelCSV.hasSlotHeader(csv))
        let rows = try SlotChannelCSV.parse(csv, slotCount: 30)
        XCTAssertEqual(rows.map(\.id), [6, 1])
        var existing = Channel.empty(channelID: 6)
        existing.rxFreq = 146.94
        existing.txFreq = 146.34
        existing.txSubAudio = .dcs(DCS(n: 754))
        existing.reverseFrequency = true
        let updated = try rows[0].applying(to: existing)
        XCTAssertEqual(updated.name, #"Local, "7""#)
        XCTAssertEqual(updated.txFreq, existing.txFreq)
        XCTAssertEqual(updated.txSubAudio, existing.txSubAudio)
        XCTAssertTrue(updated.reverseFrequency == true)
        let new = try rows[1].applying(to: .empty(channelID: 1))
        XCTAssertTrue(new.txDisable)
        XCTAssertEqual(new.rxFreq, 146.52)
        XCTAssertThrowsError(try SlotChannelCSV.parse(csv + "\r\n7,,,Again", slotCount: 30))
    }

    func testFieldHTCSVRemainsAvailableToItsOwnImporter() throws {
        XCTAssertNil(try ChirpChannelImporter.parse("title,tx_freq,rx_freq\nTest,14652000,14652000"))
    }
}
