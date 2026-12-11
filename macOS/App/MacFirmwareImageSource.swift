import CryptoKit
import Foundation
import FieldHTMacCore

enum MacFirmwareSourceError: LocalizedError {
    case invalidFile
    case invalidImage
    case downloadFailed
    case toolFailed
    case unsafeArchive

    var errorDescription: String? {
        switch self {
        case .invalidFile: "Choose a .bin image between 64 KB and 16 MB."
        case .invalidImage: "The image is not a recognized Benshi APPUHDR2 update container."
        case .downloadFailed: "The official firmware download failed or exceeded 16 MB."
        case .toolFailed: "The official base and patch could not be assembled."
        case .unsafeArchive: "The official base archive contains an unexpected file."
        }
    }
}

struct PreparedMacFirmware {
    enum Origin { case official(version: Int, productID: Int), custom(fileName: String) }

    let image: FirmwareImage
    let origin: Origin
    let sha256: String

    var description: String {
        switch origin {
        case .official(let version, let productID): "Official build \(version) for product \(productID)"
        case .custom(let fileName): "Custom image: \(fileName)"
        }
    }

    init(data: Data, origin: Origin) throws {
        guard data.count >= 64 * 1024, data.count <= FirmwareCatalog.maximumDownloadBytes,
              data.prefix(8).elementsEqual("APPUHDR2".utf8),
              data[0x800..<0x804].elementsEqual("iFel".utf8) else {
            throw MacFirmwareSourceError.invalidImage
        }
        image = try FirmwareImage(data: data)
        self.origin = origin
        sha256 = FirmwareCatalog.sha256(data)
    }
}

private final class FirmwareNoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

actor MacFirmwareImageSource {
    func importImage(at url: URL) throws -> PreparedMacFirmware {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard url.pathExtension.lowercased() == "bin",
              let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              (64 * 1024...FirmwareCatalog.maximumDownloadBytes).contains(size) else {
            throw MacFirmwareSourceError.invalidFile
        }
        return try PreparedMacFirmware(data: Data(contentsOf: url, options: .mappedIfSafe),
                                       origin: .custom(fileName: url.lastPathComponent))
    }

    func fetchOfficial(productID: Int) async throws -> PreparedMacFirmware {
        let response = try await download(FirmwareCatalog.request(productID: productID), limit: 1_048_576, grpc: true)
        let catalog = try FirmwareCatalog.decode(response, productID: productID)
        let patch = try await download(URLRequest(url: catalog.firmware.url), limit: FirmwareCatalog.maximumDownloadBytes)
        let archive = try await download(URLRequest(url: catalog.base.url), limit: FirmwareCatalog.maximumDownloadBytes)
        let expectedSize = try FirmwareCatalog.validateBSDiffHeader(patch)

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("FieldHT-Firmware-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let archiveURL = directory.appendingPathComponent("base.zip")
        let baseURL = directory.appendingPathComponent("base.bin")
        let patchURL = directory.appendingPathComponent("patch.bin")
        let imageURL = directory.appendingPathComponent("image.bin")
        try archive.write(to: archiveURL, options: .atomic)
        try patch.write(to: patchURL, options: .atomic)

        let members = try runTool("/usr/bin/unzip", ["-Z1", archiveURL.path], limit: 4096)
        guard String(data: members, encoding: .utf8)?.split(separator: "\n") == ["upgrade_base.bin"] else {
            throw MacFirmwareSourceError.unsafeArchive
        }
        let base = try runTool("/usr/bin/unzip", ["-p", archiveURL.path, "upgrade_base.bin"])
        try FirmwareCatalog.verify(base, descriptor: catalog.base)
        try base.write(to: baseURL, options: .atomic)
        _ = try runTool("/usr/bin/bspatch", [baseURL.path, imageURL.path, patchURL.path], limit: 4096)
        guard let size = try imageURL.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size == expectedSize else { throw MacFirmwareSourceError.invalidImage }
        let image = try Data(contentsOf: imageURL)
        try FirmwareCatalog.verify(image, descriptor: catalog.firmware)
        return try PreparedMacFirmware(data: image,
                                       origin: .official(version: catalog.firmware.version, productID: productID))
    }

    private func download(_ request: URLRequest, limit: Int, grpc: Bool = false) async throws -> Data {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 90
        let session = URLSession(configuration: configuration, delegate: FirmwareNoRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (stream, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              response.expectedContentLength <= limit,
              !grpc || http.value(forHTTPHeaderField: "Content-Type")?.lowercased().hasPrefix("application/grpc") == true else {
            throw MacFirmwareSourceError.downloadFailed
        }
        var data = Data()
        for try await byte in stream {
            guard data.count < limit else { throw MacFirmwareSourceError.downloadFailed }
            data.append(byte)
        }
        return data
    }

    private func runTool(_ executable: String, _ arguments: [String],
                         limit: Int = FirmwareCatalog.maximumDownloadBytes) throws -> Data {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        var result = Data()
        while true {
            let chunk = output.fileHandleForReading.readData(ofLength: 65_536)
            if chunk.isEmpty { break }
            guard chunk.count <= limit - result.count else {
                process.terminate()
                process.waitUntilExit()
                throw MacFirmwareSourceError.toolFailed
            }
            result.append(chunk)
        }
        process.waitUntilExit()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            throw MacFirmwareSourceError.toolFailed
        }
        return result
    }
}
