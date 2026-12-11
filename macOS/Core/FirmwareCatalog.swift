import CryptoKit
import Foundation

public enum FirmwareCatalogError: LocalizedError, Equatable {
    case invalidProduct, invalidResponse, invalidDescriptor, unsafeURL, checksumMismatch, invalidPatch

    public var errorDescription: String? {
        switch self {
        case .invalidProduct: "Product ID must be in 1...65535."
        case .invalidResponse: "The firmware service response is malformed or incomplete."
        case .invalidDescriptor: "The firmware descriptor has an invalid version or MD5."
        case .unsafeURL: "Firmware downloads require the expected HTTPS vendor storage host without credentials or redirects."
        case .checksumMismatch: "The reconstructed image does not match its server MD5 or exceeds the size limit."
        case .invalidPatch: "The download is not a bounded BSDIFF40 patch."
        }
    }
}

public struct FirmwareDescriptor: Codable, Equatable, Sendable {
    public let version: Int
    public let url: URL
    public let md5: String
    public let releaseNotes: String
    public let releaseDate: UInt64?
}

public struct FirmwareCatalog: Codable, Equatable, Sendable {
    public static let endpoint = URL(string: "https://rpc.benshikj.com:800/benshikj.DeviceManagement/CheckFirmwareUpdate")!
    public static let maximumDownloadBytes = 16 * 1024 * 1024
    public let productID: Int
    public let checkedAt: Date
    public let firmware: FirmwareDescriptor
    public let base: FirmwareDescriptor

    public static func request(productID: Int) throws -> URLRequest {
        guard (1...65535).contains(productID) else { throw FirmwareCatalogError.invalidProduct }
        var number = productID
        var protobuf: [UInt8] = [8]
        repeat {
            let byte = UInt8(number & 127)
            number >>= 7
            protobuf.append(byte | (number > 0 ? 128 : 0))
        } while number > 0
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/grpc", forHTTPHeaderField: "Content-Type")
        request.setValue("trailers", forHTTPHeaderField: "TE")
        request.setValue("identity", forHTTPHeaderField: "grpc-accept-encoding")
        request.httpBody = Data([0, 0, 0, 0, UInt8(protobuf.count)] + protobuf)
        return request
    }

    public static func decode(_ data: Data, productID: Int, checkedAt: Date = Date()) throws -> Self {
        guard (1...65535).contains(productID) else { throw FirmwareCatalogError.invalidProduct }
        let bytes = Array(data)
        guard bytes.count >= 5, bytes.count <= 1_048_576, bytes[0] == 0 else {
            throw FirmwareCatalogError.invalidResponse
        }
        let length = bytes[1..<5].reduce(0) { ($0 << 8) | Int($1) }
        guard length == bytes.count - 5 else { throw FirmwareCatalogError.invalidResponse }
        let fields = try ProtoFields(Array(bytes.dropFirst(5)))
        let firmware = try descriptor(fields.uniqueBytes(1))
        let base = try descriptor(fields.uniqueBytes(2))
        guard firmware.version > 0 else { throw FirmwareCatalogError.invalidDescriptor }
        return Self(productID: productID, checkedAt: checkedAt, firmware: firmware, base: base)
    }

    private static func descriptor(_ data: [UInt8]) throws -> FirmwareDescriptor {
        let fields = try ProtoFields(data)
        let version = try fields.uniqueInteger(1) ?? 0
        guard version <= UInt64(Int32.max),
              let url = URL(string: try fields.string(2)) else { throw FirmwareCatalogError.invalidDescriptor }
        try validateDownloadURL(url)
        let md5 = try fields.string(3).lowercased()
        guard md5.count == 32, md5.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw FirmwareCatalogError.invalidDescriptor
        }
        return FirmwareDescriptor(version: Int(version), url: url, md5: md5,
                                  releaseNotes: try fields.string(4, optional: true),
                                  releaseDate: try fields.uniqueInteger(5))
    }

    public static func validateDownloadURL(_ url: URL) throws {
        guard url.scheme == "https", url.host == "pubdatas.oss-cn-shenzhen.aliyuncs.com",
              url.port == nil || url.port == 443, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil else { throw FirmwareCatalogError.unsafeURL }
    }

    public static func verify(_ data: Data, descriptor: FirmwareDescriptor) throws {
        guard !data.isEmpty, data.count <= maximumDownloadBytes,
              md5(data) == descriptor.md5 else { throw FirmwareCatalogError.checksumMismatch }
    }

    public static func md5(_ data: Data) -> String {
        Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public static func validateBSDiffHeader(_ data: Data) throws -> Int {
        let bytes = Array(data.prefix(32))
        guard bytes.count == 32, bytes.prefix(8) == Array("BSDIFF40".utf8)[...] else {
            throw FirmwareCatalogError.invalidPatch
        }
        func positive(_ offset: Int) throws -> Int {
            guard bytes[offset + 7] & 128 == 0 else { throw FirmwareCatalogError.invalidPatch }
            let number = bytes[offset..<(offset + 8)].reversed().reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            guard number > 0, number <= UInt64(maximumDownloadBytes) else { throw FirmwareCatalogError.invalidPatch }
            return Int(number)
        }
        let control = try positive(8)
        let diff = try positive(16)
        let size = try positive(24)
        guard control <= data.count - 32, diff <= data.count - 32 - control else {
            throw FirmwareCatalogError.invalidPatch
        }
        return size
    }
}

private struct ProtoFields {
    struct Field { let number: Int; let wire: Int; let integer: UInt64; let bytes: [UInt8] }
    let fields: [Field]

    init(_ data: [UInt8]) throws {
        var index = 0
        func varint() throws -> UInt64 {
            var value: UInt64 = 0
            for shift in stride(from: 0, through: 63, by: 7) {
                guard index < data.count else { throw FirmwareCatalogError.invalidResponse }
                let byte = data[index]
                index += 1
                guard shift != 63 || byte <= 1 else { throw FirmwareCatalogError.invalidResponse }
                value |= UInt64(byte & 127) << shift
                if byte & 128 == 0 { return value }
            }
            throw FirmwareCatalogError.invalidResponse
        }
        var result: [Field] = []
        while index < data.count {
            let key = try varint()
            guard key >> 3 > 0, key >> 3 <= 0x1FFF_FFFF else { throw FirmwareCatalogError.invalidResponse }
            let wire = Int(key & 7)
            var integer: UInt64 = 0
            var bytes: [UInt8] = []
            switch wire {
            case 0: integer = try varint()
            case 1, 2, 5:
                let length = wire == 2 ? try varint() : UInt64(wire == 1 ? 8 : 4)
                guard length <= UInt64(data.count - index) else { throw FirmwareCatalogError.invalidResponse }
                bytes = Array(data[index..<(index + Int(length))])
                index += Int(length)
            default: throw FirmwareCatalogError.invalidResponse
            }
            result.append(Field(number: Int(key >> 3), wire: wire, integer: integer, bytes: bytes))
        }
        fields = result
    }

    func uniqueBytes(_ number: Int) throws -> [UInt8] {
        let matches = fields.filter { $0.number == number }
        guard matches.count == 1, matches[0].wire == 2 else { throw FirmwareCatalogError.invalidResponse }
        return matches[0].bytes
    }

    func uniqueInteger(_ number: Int) throws -> UInt64? {
        let matches = fields.filter { $0.number == number }
        guard matches.count <= 1, matches.first == nil || matches[0].wire == 0 else {
            throw FirmwareCatalogError.invalidResponse
        }
        return matches.first?.integer
    }

    func string(_ number: Int, optional: Bool = false) throws -> String {
        if optional && !fields.contains(where: { $0.number == number }) { return "" }
        guard let text = String(bytes: try uniqueBytes(number), encoding: .utf8) else {
            throw FirmwareCatalogError.invalidResponse
        }
        return text
    }
}
