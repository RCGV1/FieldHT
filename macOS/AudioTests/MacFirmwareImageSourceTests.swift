import Foundation
import XCTest
@testable import FieldHTMac

final class MacFirmwareImageSourceTests: XCTestCase {
    func testRejectsMalformedCustomImage() async throws {
        let source = MacFirmwareImageSource()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("FieldHT-test-\(UUID().uuidString).bin")
        try Data(repeating: 0, count: 64 * 1024).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            _ = try await source.importImage(at: url)
            XCTFail("Malformed image was accepted")
        } catch MacFirmwareSourceError.invalidImage {
        }
    }

    func testLiveOfficialImageAssemblyWhenEnabled() async throws {
        guard ProcessInfo.processInfo.environment["FIELDHT_TEST_LIVE_FIRMWARE_CATALOG"] == "1" else {
            throw XCTSkip("Set FIELDHT_TEST_LIVE_FIRMWARE_CATALOG=1 for a live vendor download test")
        }
        let prepared = try await MacFirmwareImageSource().fetchOfficial(productID: 259)
        XCTAssertGreaterThan(prepared.image.data.count, 64 * 1024)
        if case .official(let version, let productID) = prepared.origin {
            XCTAssertGreaterThan(version, 0)
            XCTAssertEqual(productID, 259)
        } else {
            XCTFail("Expected official firmware")
        }
    }
}
