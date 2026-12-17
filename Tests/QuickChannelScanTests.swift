import Foundation

@main
struct QuickChannelScanTests {
    static func main() throws {
        let source = try readSource("FieldHT/ViewModels/RadioManager.swift")

        let controller = try readSource("FieldHT/RadioController.swift")
        let scan = controller.components(separatedBy: "func setMemoryScanning(").dropFirst().first?
            .components(separatedBy: "    // MARK:").first ?? ""
        try expect(source.contains("try await setScanningAndVerify(shouldScan)") &&
                   source.contains("try await controller.setMemoryScanning(requested)"),
                   "Quick Scan must use the verified memory scan path.")
        try expect(scan.contains("guard desired != current.isScan"),
                   "An already matching scan state must not be toggled again.")
        try expect(scan.components(separatedBy: "try await connection.executePFAction(12)").count == 2,
                   "Quick Scan must issue exactly one v147 scan action.")
        try expect(scan.contains("if status.isScan == desired"),
                   "Quick Scan must confirm live scan status before reporting success.")
        try expect(!source.contains("updatedSettings.scan = shouldScan"),
                   "Quick Scan must not fake scanning by only rewriting the settings bit.")
        try expect(!source.contains("try await controller.setRadioMode(0)"),
                   "Quick Scan must not force the radio into a different mode.")
        try expect(source.contains("radioController?.state?.status.isScan ?? radioController?.state?.settings.scan"),
                   "The scan indicator must prefer the radio's live scan state over stored settings.")
    }

    private static func readSource(_ path: String) throws -> String {
        try String(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(path), encoding: .utf8)
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        guard condition else { throw TestFailure(message: message) }
    }
}

private struct TestFailure: Error, LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
