import Foundation

enum MacFirmwareRecoveryStoreError: LocalizedError {
    case imageMismatch
    case invalidRecord

    var errorDescription: String? {
        switch self {
        case .imageMismatch: "The saved recovery image does not match its recorded SHA-256. Select the original image again."
        case .invalidRecord: "The saved firmware recovery record is incomplete. Select the original image again."
        }
    }
}

struct MacFirmwareRecoveryStore {
    struct SavedTrial {
        let prepared: PreparedMacFirmware
        let radioAddress: String
    }

    private struct Record: Codable {
        enum Source: String, Codable { case official, custom }
        let source: Source
        let fileName: String?
        let version: Int?
        let productID: Int?
        let radioAddress: String
        let sha256: String
    }

    private let directory: URL

    init(directory: URL? = nil) throws {
        if let directory {
            self.directory = directory
        } else {
            let support = try FileManager.default.url(for: .applicationSupportDirectory,
                                                      in: .userDomainMask, appropriateFor: nil, create: true)
            self.directory = support.appendingPathComponent("FieldHT/FirmwareRecovery", isDirectory: true)
        }
    }

    func save(_ prepared: PreparedMacFirmware, radioAddress: String) throws {
        guard !radioAddress.isEmpty else { throw MacFirmwareRecoveryStoreError.invalidRecord }
        let record: Record
        switch prepared.origin {
        case .official(let version, let productID):
            record = Record(source: .official, fileName: nil, version: version, productID: productID,
                            radioAddress: radioAddress, sha256: prepared.sha256)
        case .custom(let fileName):
            record = Record(source: .custom, fileName: fileName, version: nil, productID: nil,
                            radioAddress: radioAddress, sha256: prepared.sha256)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try prepared.image.data.write(to: imageURL, options: .atomic)
        try JSONEncoder().encode(record).write(to: recordURL, options: .atomic)
    }

    func load() throws -> SavedTrial? {
        let hasImage = FileManager.default.fileExists(atPath: imageURL.path)
        let hasRecord = FileManager.default.fileExists(atPath: recordURL.path)
        if !hasImage && !hasRecord { return nil }
        guard hasImage && hasRecord else { throw MacFirmwareRecoveryStoreError.invalidRecord }
        let record = try JSONDecoder().decode(Record.self, from: Data(contentsOf: recordURL))
        guard !record.radioAddress.isEmpty else { throw MacFirmwareRecoveryStoreError.invalidRecord }
        let origin: PreparedMacFirmware.Origin
        switch record.source {
        case .official:
            guard let version = record.version, let productID = record.productID else {
                throw MacFirmwareRecoveryStoreError.invalidRecord
            }
            origin = .official(version: version, productID: productID)
        case .custom:
            guard let fileName = record.fileName, !fileName.isEmpty else {
                throw MacFirmwareRecoveryStoreError.invalidRecord
            }
            origin = .custom(fileName: fileName)
        }
        let prepared = try PreparedMacFirmware(data: Data(contentsOf: imageURL), origin: origin)
        guard prepared.sha256 == record.sha256 else { throw MacFirmwareRecoveryStoreError.imageMismatch }
        return SavedTrial(prepared: prepared, radioAddress: record.radioAddress)
    }

    func clear() throws {
        if FileManager.default.fileExists(atPath: recordURL.path) {
            try FileManager.default.removeItem(at: recordURL)
        }
        if FileManager.default.fileExists(atPath: imageURL.path) {
            try FileManager.default.removeItem(at: imageURL)
        }
    }

    private var imageURL: URL { directory.appendingPathComponent("image.bin") }
    private var recordURL: URL { directory.appendingPathComponent("record.json") }
}
