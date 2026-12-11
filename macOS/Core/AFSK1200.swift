import Foundation

/// Bell 202 / AX.25 UI waveform for the Mac's audio transport, not a new radio firmware mode.
public enum AFSK1200 {
    public static let sampleRate = 32_000

    public static func fcs(_ data: Data) -> UInt16 {
        var crc: UInt16 = 0xffff
        for byte in data {
            crc ^= UInt16(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ (crc & 1 == 1 ? 0x8408 : 0) }
        }
        return ~crc
    }

    public static func bits(for packet: Data, preambleFlags: Int = 45) -> [Bool] {
        func byteBits(_ byte: UInt8) -> [Bool] { (0..<8).map { byte & (1 << $0) != 0 } }
        let flag = byteBits(0x7e)
        var result = Array(repeating: flag, count: max(1, min(300, preambleFlags))).flatMap { $0 }
        let checksum = fcs(packet)
        var ones = 0
        for byte in packet + Data([UInt8(checksum & 0xff), UInt8(checksum >> 8)]) {
            for bit in byteBits(byte) {
                result.append(bit)
                ones = bit ? ones + 1 : 0
                if ones == 5 { result.append(false); ones = 0 }
            }
        }
        result.append(contentsOf: flag + flag + flag)
        return result
    }

    public static func encode(_ packet: Data) throws -> [Int16] {
        guard !packet.isEmpty, packet.count <= 330 else { throw MacRadioError.invalidPacket }
        let dataBits = bits(for: packet)
        var output = [Int16]()
        output.reserveCapacity(dataBits.count * 27)
        var mark = true
        var phase = 0.0
        var sampleIndex = 0
        for (bitIndex, bit) in dataBits.enumerated() {
            if !bit { mark.toggle() }
            // Fractional symbol timing avoids drifting at 32000 / 1200 samples per bit.
            let end = (bitIndex + 1) * sampleRate / 1200
            let increment = 2 * Double.pi * (mark ? 1200.0 : 2200.0) / Double(sampleRate)
            while sampleIndex < end {
                output.append(Int16(sin(phase) * 16_000))
                phase += increment
                if phase >= 2 * .pi { phase -= 2 * .pi }
                sampleIndex += 1
            }
        }
        output.append(contentsOf: repeatElement(0, count: 6400))
        return output
    }
}
