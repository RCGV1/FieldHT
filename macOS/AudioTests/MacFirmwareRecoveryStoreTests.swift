import Foundation
import XCTest
@testable import FieldHTMac

final class MacFirmwareRecoveryStoreTests: XCTestCase {
    func testSavedTrialRoundTripsWithRadioAndOrigin() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try MacFirmwareRecoveryStore(directory: directory)
        let prepared = try makeImage(origin: .custom(fileName: "trial.bin"))

        try store.save(prepared, radioAddress: "00-11-22-33-44-55")
        let saved = try XCTUnwrap(store.load())

        XCTAssertEqual(saved.prepared.sha256, prepared.sha256)
        XCTAssertEqual(saved.prepared.image.data, prepared.image.data)
        XCTAssertEqual(saved.radioAddress, "00-11-22-33-44-55")
        XCTAssertEqual(saved.prepared.description, "Custom image: trial.bin")
    }

    func testOfficialOriginRoundTripsAndClearRemovesTrial() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try MacFirmwareRecoveryStore(directory: directory)
        let prepared = try makeImage(origin: .official(version: 147, productID: 260))

        try store.save(prepared, radioAddress: "AA-BB-CC-DD-EE-FF")
        XCTAssertEqual(try store.load()?.prepared.description, "Official build 147 for product 260")
        try store.clear()
        XCTAssertNil(try store.load())
    }

    func testRejectsAlteredSavedImage() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try MacFirmwareRecoveryStore(directory: directory)
        try store.save(makeImage(origin: .custom(fileName: "trial.bin")), radioAddress: "AA-BB")
        let imageURL = directory.appendingPathComponent("image.bin")
        var data = try Data(contentsOf: imageURL)
        data[data.count - 1] ^= 1
        try data.write(to: imageURL)

        XCTAssertThrowsError(try store.load()) { error in
            guard case MacFirmwareRecoveryStoreError.imageMismatch = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
    }

    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("FieldHT-Recovery-\(UUID().uuidString)")
    }

    private func makeImage(origin: PreparedMacFirmware.Origin) throws -> PreparedMacFirmware {
        var data = Data(repeating: 0, count: 64 * 1024)
        data.replaceSubrange(0..<8, with: "APPUHDR2".utf8)
        data.replaceSubrange(0x800..<0x804, with: "iFel".utf8)
        return try PreparedMacFirmware(data: data, origin: origin)
    }
}
