import Foundation
import RadioSBC

/// Call only from the single audio worker queue. The upstream encoder has global filter state.
public final class SBCCodec {
    private let codec: OpaquePointer

    public init() throws {
        guard let codec = fieldht_sbc_create() else { throw MacRadioError.unsupported("Could not allocate the audio codec.") }
        self.codec = codec
    }

    deinit { fieldht_sbc_destroy(codec) }

    public func resetEncoder(digital: Bool) { fieldht_sbc_reset_encoder(codec, digital ? 1 : 0) }
    public func resetDecoder() { fieldht_sbc_reset_decoder(codec) }

    public func encode(_ samples: ArraySlice<Int16>) throws -> Data {
        guard samples.count == 128 else { throw MacRadioError.invalidPacket }
        var output = [UInt8](repeating: 0, count: 512)
        let count = Array(samples).withUnsafeBufferPointer { pcm in
            fieldht_sbc_encode(codec, pcm.baseAddress, &output, output.count)
        }
        guard count == 44 else { throw MacRadioError.invalidPacket }
        return Data(output.prefix(count))
    }

    public func decode(_ data: Data) throws -> [Int16] {
        var offset = 0
        var result = [Int16]()
        while offset < data.count {
            var pcm = [Int16](repeating: 0, count: 128)
            var consumed = 0
            let count = data.withUnsafeBytes { bytes in
                fieldht_sbc_decode(codec, bytes.baseAddress!.advanced(by: offset).assumingMemoryBound(to: UInt8.self),
                                   data.count - offset, &pcm, pcm.count, &consumed)
            }
            guard count > 0, consumed > 0 else { throw MacRadioError.invalidPacket }
            result.append(contentsOf: pcm.prefix(count))
            offset += consumed
        }
        return result
    }
}
