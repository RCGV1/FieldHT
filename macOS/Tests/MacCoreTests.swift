import XCTest
import Foundation
import FieldHTProtocol
@testable import FieldHTMacCore

final class MacFramingTests: XCTestCase {
    func testInvalidWideCommandGroupThrowsRatherThanTrapping() {
        XCTAssertThrowsError(try ProtocolDecoder.decodeMessage(Data([0xff, 0xff, 0, 4])))
    }

    func testGAIAFragmentationAndCoalescing() throws {
        let command = Data([0, 2, 0x80, 4, 0, 0xff, 1, 0x7e])
        let encoded = try GAIAFramer.encode(command)
        var parser = GAIAFramer()
        XCTAssertTrue(parser.append(Data([0, 0x01, 0xff])).isEmpty)
        XCTAssertTrue(parser.append(Data(encoded.prefix(3))).isEmpty)
        XCTAssertEqual(parser.append(Data(encoded.dropFirst(3)) + encoded), [command, command])
    }

    func testGAIAChecksumAndResync() throws {
        let command = Data([0, 2, 0x80, 11, 0])
        var checked = try GAIAFramer.encode(command)
        checked[2] = 1
        checked.append(checked.reduce(0, ^))
        var parser = GAIAFramer()
        XCTAssertEqual(parser.append(checked), [command])
        checked[checked.count - 1] ^= 1
        XCTAssertEqual(parser.append(checked + (try GAIAFramer.encode(command))), [command])
        XCTAssertThrowsError(try GAIAFramer.encode(Data(repeating: 0, count: 260)))
    }

    func testAudioEscapeRoundTripAtEverySplit() {
        let payload = Data([0, 0x7e, 0x7d, 0xff, 0x03, 0x00])
        let encoded = RadioAudioFramer.encode(command: 3, payload: payload)
        for split in 0...encoded.count {
            var parser = RadioAudioFramer()
            let first = parser.append(Data(encoded.prefix(split)))
            let second = parser.append(Data(encoded.dropFirst(split)))
            XCTAssertEqual(first + second, [Data([3]) + payload])
        }
    }

    func testAudioRejectsOversizeAndIncompleteEscape() {
        var parser = RadioAudioFramer()
        XCTAssertTrue(parser.append(Data([0x7e, 3, 0x7d, 0x7e])).isEmpty)
        XCTAssertTrue(parser.append(Data([3]) + Data(repeating: 1, count: 5000) + Data([0x7e])).isEmpty)
        XCTAssertEqual(parser.append(RadioAudioFramer.encode(payload: Data([1]))), [Data([0, 1])])
    }

    func testAudioEndMarkerMatchesWireFormat() {
        XCTAssertEqual(RadioAudioFramer.endTransmission, Data([0x7e, 1, 0, 1, 0, 0, 0, 0, 0, 0, 0x7e]))
    }
}

final class MacDigitalTests: XCTestCase {
    func testAX25AddressesAndRoundTrip() throws {
        let data = try DigitalPacket.build(source: "n0call-7", destination: "APFHT1", path: "WIDE1-1, WIDE2-1", information: ">FieldHT Mac")
        let frame = try XCTUnwrap(APRSFrame(ax25Data: data))
        XCTAssertEqual(frame.source.displayValue, "N0CALL-7")
        XCTAssertEqual(frame.destination.displayValue, "APFHT1")
        XCTAssertEqual(frame.path.map(\.displayValue), ["WIDE1-1", "WIDE2-1"])
        XCTAssertEqual(frame.information, ">FieldHT Mac")
    }

    func testPacketRejectsInvalidRouteCallsignAndSize() {
        for source in ["", "TOOLONGCALL", "N0CALL-x", "N0CALL-16", "N0CALL-", "NO/CALL"] {
            XCTAssertThrowsError(try DigitalPacket.build(source: source, destination: "APFHT1", path: "", information: "test"))
        }
        for path in ["WIDE1-1,", "WIDE1-x", "WIDE1-1*", "A,B,C,D,E,F,G,H,I"] {
            XCTAssertThrowsError(try DigitalPacket.build(source: "N0CALL", destination: "APFHT1", path: path, information: "test"))
        }
        XCTAssertThrowsError(try DigitalPacket.build(source: "N0CALL", destination: "APFHT1", path: "", information: "a\nb"))
        XCTAssertThrowsError(try DigitalPacket.build(source: "N0CALL", destination: "APFHT1", path: "", information: String(repeating: "a", count: 315)))
        XCTAssertEqual(try DigitalPacket.build(source: "N0CALL", destination: "APFHT1", path: "", information: String(repeating: "a", count: 314)).count, 330)
    }

    func testAFSKCRCAndStuffing() {
        XCTAssertEqual(AFSK1200.fcs(Data("123456789".utf8)), 0x906e)
        let bits = AFSK1200.bits(for: Data([0xff, 0xff]), preambleFlags: 1)
        XCTAssertEqual(Array(bits.prefix(8)), [false, true, true, true, true, true, true, false])
        XCTAssertEqual(Array(bits[8..<20]), [true, true, true, true, true, false, true, true, true, true, true, false])
    }

    func testAFSKFractionalTimingAndBounds() throws {
        let data = Data([0x03, 0xf0, 0xff])
        let pcm = try AFSK1200.encode(data)
        XCTAssertEqual(pcm.count, AFSK1200.bits(for: data).count * 32_000 / 1200 + 6400)
        XCTAssertTrue(pcm.allSatisfy { abs(Int($0)) <= 16_000 })
        XCTAssertTrue(pcm.suffix(6400).allSatisfy { $0 == 0 })
        XCTAssertThrowsError(try AFSK1200.encode(Data()))
        XCTAssertThrowsError(try AFSK1200.encode(Data(repeating: 0, count: 331)))
    }
}

final class MacSettingsTests: XCTestCase {
    func testMemorySelectionSurvivesVFOAndKeepsSidesAndGroupsSeparate() {
        var selection = MemorySelection()
        selection.remember(21, region: 0, side: .a)
        selection.remember(5, region: 0, side: .b)
        selection.remember(8, region: 1, side: .a)
        selection.remember(252, region: 0, side: .a)
        selection.remember(251, region: 0, side: .b)
        XCTAssertEqual(selection.channel(region: 0, side: .a), 21)
        XCTAssertEqual(selection.channel(region: 0, side: .b), 5)
        XCTAssertEqual(selection.channel(region: 1, side: .a), 8)
        XCTAssertNil(selection.channel(region: 1, side: .b))
    }

    func testChannelScanAndDualModePreserveOpaqueFirmwareBits() throws {
        var settings = Settings.empty()
        settings.channelA = 179
        settings.channelB = 212
        settings.doubleChannel = 2
        settings.rawExtensionData = Data([0xff, 0x7d, 0x55, 0xaa])
        var raw = ProtocolEncoder.encodeSettings(settings)
        // These bits are opaque to the current settings model and must not be normalized.
        raw[12] ^= 0x80
        let updated = try SettingsPatch.apply(to: raw) { $0.channelA = 191; $0.scan = true; $0.doubleChannel = 0 }
        let decoded = try ProtocolDecoder.decodeSettings(updated)
        XCTAssertEqual(decoded.channelA, 191)
        XCTAssertEqual(decoded.channelB, 212)
        XCTAssertTrue(decoded.scan)
        XCTAssertEqual(decoded.doubleChannel, 0)
        for index in raw.indices where index != 0 && index != 1 && index != 10 {
            XCTAssertEqual(raw[index], updated[index], "Unrelated byte \(index) was changed")
        }
        XCTAssertEqual(updated.suffix(4), settings.rawExtensionData)
        XCTAssertThrowsError(try SettingsPatch.apply(to: Data([0])) { $0.scan = true })
    }
}

final class MacSBCTests: XCTestCase {
    func testAFSKSurvivesSBCRoundTrip() throws {
        let packet = try DigitalPacket.build(source: "N0CALL-7", destination: "APFHT1", path: "", information: ">FieldHT Mac loopback")
        let expected = AFSK1200.bits(for: packet)
        var pcm = try AFSK1200.encode(packet)
        pcm.append(contentsOf: repeatElement(0, count: (128 - pcm.count % 128) % 128))
        let codec = try SBCCodec()
        codec.resetEncoder(digital: true)
        var encoded = Data()
        for offset in stride(from: 0, to: pcm.count, by: 128) { encoded.append(try codec.encode(pcm[offset..<(offset + 128)])) }
        let decoded = try codec.decode(encoded)
        func energy(_ start: Int, _ length: Int, _ frequency: Double) -> Double {
            var i = 0.0, q = 0.0
            for n in 0..<length {
                let phase = Double(n) * 2 * .pi * frequency / 32_000
                i += Double(decoded[start + n]) * cos(phase)
                q += Double(decoded[start + n]) * sin(phase)
            }
            return i * i + q * q
        }
        var fewestErrors = expected.count
        // The SBC analysis/synthesis filters delay PCM; find timing independently of the encoder.
        for offset in 0..<256 {
            var previousMark = true
            var errors = 0
            for bit in expected.indices {
                let start = bit * 32_000 / 1200
                let count = (bit + 1) * 32_000 / 1200 - start
                let mark = energy(offset + start, count, 1200) > energy(offset + start, count, 2200)
                if bit >= 8, (mark == previousMark) != expected[bit] { errors += 1 }
                previousMark = mark
            }
            fewestErrors = min(fewestErrors, errors)
            if errors == 0 { break }
        }
        XCTAssertEqual(fewestErrors, 0, "Audio modem bits must survive the actual radio SBC codec")
    }

    func testVoiceAndDigitalHeadersAndDecode() throws {
        let codec = try SBCCodec()
        for digital in [false, true] {
            codec.resetEncoder(digital: digital)
            codec.resetDecoder()
            var encoded = Data()
            for frame in 0..<20 {
                let samples = (0..<128).map { Int16(sin(Double(frame * 128 + $0) * 2 * .pi * 1200 / 32_000) * 16_000) }
                let data = try codec.encode(samples[...])
                XCTAssertEqual(data.count, 44)
                XCTAssertEqual(data[0], 0x9c)
                XCTAssertEqual(data[1], digital ? 0x73 : 0x71)
                XCTAssertEqual(data[2], 18)
                encoded.append(data)
            }
            let decoded = try codec.decode(encoded)
            XCTAssertEqual(decoded.count, 2560)
            XCTAssertTrue(decoded.dropFirst(128).contains { abs(Int($0)) > 5000 })
        }
    }

    func testRejectsTruncatedInvalidAndWrongFormat() throws {
        let codec = try SBCCodec()
        XCTAssertThrowsError(try codec.encode([Int16](repeating: 0, count: 127)[...]))
        XCTAssertThrowsError(try codec.decode(Data([0x9c])))
        var frame = try codec.encode([Int16](repeating: 0, count: 128)[...])
        XCTAssertThrowsError(try codec.decode(Data(frame.dropLast())))
        frame[1] = 0xf1
        XCTAssertThrowsError(try codec.decode(frame))
    }
}

@MainActor
private final class MockTransport: MacControlTransport {
    var isConnected = true
    var onData: ((Data) -> Void)?
    var onDisconnect: ((Error?) -> Void)?
    var writes = [Data]()
    var disconnects = 0
    var onWrite: (() throws -> Void)?
    var holdWrites = false
    var writeGate: CheckedContinuation<Void, Never>?
    func send(_ data: Data) async throws {
        writes.append(data)
        try onWrite?()
        if holdWrites { await withCheckedContinuation { writeGate = $0 } }
    }
    func disconnect() { isConnected = false; disconnects += 1; onDisconnect?(nil) }
    func reply(_ command: BasicCommand, status: UInt8 = 0, body: Data = Data()) throws {
        onData?(try GAIAFramer.encode(ProtocolEncoder.encodeMessage(commandGroup: .basic, command: command.rawValue,
                                                                   isReply: true, body: Data([status]) + body)))
    }
}

final class MacCommandTests: XCTestCase {
    @MainActor func testOptionalTimeoutKeepsConnectionAndQuarantinesLateReplies() async throws {
        let transport = MockTransport()
        let client = MacCommandClient(transport: transport, timeout: .milliseconds(30))
        do {
            _ = try await client.request(.readStatus, timeoutBehavior: .quarantineCommand)
            XCTFail("Expected timeout")
        } catch { }
        XCTAssertTrue(transport.isConnected); XCTAssertEqual(transport.disconnects, 0)
        // Deliver the delayed reply while the new command is actually outstanding.
        // A fixed number of yields could exceed the short timeout on busy runners.
        transport.onWrite = { [unowned transport] in
            try transport.reply(.readStatus, body: Data([99]))
            try transport.reply(.readSettings, body: Data([42]))
        }
        let result = try await client.request(.readSettings)
        XCTAssertEqual(result, Data([42]))
        let writes = transport.writes.count
        do { _ = try await client.request(.readStatus); XCTFail("Quarantined command reused") } catch { }
        XCTAssertEqual(transport.writes.count, writes)
        XCTAssertTrue(transport.isConnected)
    }

    @MainActor func testOptionalTimeoutFailsQueuedSameCommandButAllowsDifferentCommands() async throws {
        let transport = MockTransport()
        let client = MacCommandClient(transport: transport, timeout: .milliseconds(50))
        let one = Task { try await client.request(.readStatus, timeoutBehavior: .quarantineCommand) }
        for _ in 0..<30 { await Task.yield() }
        let same = Task { try await client.request(.readStatus) }
        let different = Task { try await client.request(.readSettings) }
        do { _ = try await one.value; XCTFail("Expected timeout") } catch { }
        do { _ = try await same.value; XCTFail("Expected quarantine") } catch { }
        for _ in 0..<30 { await Task.yield() }
        try transport.reply(.readSettings, body: Data([1]))
        let result = try await different.value; XCTAssertEqual(result, Data([1]))
        XCTAssertEqual(transport.writes.count, 2); XCTAssertTrue(transport.isConnected)
    }

    @MainActor func testOptionalTimeoutStillDisconnectsWhenWriteDidNotComplete() async throws {
        let transport = MockTransport(); transport.holdWrites = true
        let client = MacCommandClient(transport: transport, timeout: .milliseconds(20))
        do { _ = try await client.request(.readStatus, timeoutBehavior: .quarantineCommand); XCTFail("Expected timeout") } catch { }
        XCTAssertFalse(transport.isConnected)
        transport.writeGate?.resume(); transport.writeGate = nil
    }

    @MainActor func testSerialRequestsAndNotifications() async throws {
        let transport = MockTransport()
        let client = MacCommandClient(transport: transport)
        let one = Task { try await client.request(.getDevInfo) }
        for _ in 0..<30 { await Task.yield() }
        let two = Task { try await client.request(.readSettings) }
        for _ in 0..<30 { await Task.yield() }
        XCTAssertEqual(transport.writes.count, 1)
        try transport.reply(.getDevInfo, body: Data([42]))
        let firstReply = try await one.value
        XCTAssertEqual(firstReply, Data([42]))
        for _ in 0..<30 { await Task.yield() }
        XCTAssertEqual(transport.writes.count, 2)
        try transport.reply(.readSettings, body: Data([7]))
        let secondReply = try await two.value
        XCTAssertEqual(secondReply, Data([7]))
    }

    @MainActor func testTimeoutClosesConnectionBeforeAnyLateReply() async throws {
        let transport = MockTransport()
        let client = MacCommandClient(transport: transport, timeout: .milliseconds(20))
        do { _ = try await client.request(.readSettings); XCTFail("Expected timeout") } catch { }
        XCTAssertFalse(transport.isConnected)
        XCTAssertEqual(transport.disconnects, 1)
        try transport.reply(.readSettings, body: Data([8]))
        do { _ = try await client.request(.readSettings); XCTFail("Expected disconnected") } catch { }
    }

    @MainActor func testCancellingQueuedRequestKeepsActiveConnection() async throws {
        let transport = MockTransport()
        let client = MacCommandClient(transport: transport)
        let one = Task { try await client.request(.getDevInfo) }
        for _ in 0..<30 { await Task.yield() }
        let two = Task { try await client.request(.readSettings) }
        for _ in 0..<30 { await Task.yield() }
        two.cancel()
        do { _ = try await two.value; XCTFail("Expected cancellation") } catch { }
        XCTAssertTrue(transport.isConnected)
        try transport.reply(.getDevInfo)
        _ = try await one.value
        XCTAssertEqual(transport.writes.count, 1)
    }

    @MainActor func testEarlyReplyWaitsForWriteCompletionBeforeNextCommand() async throws {
        let transport = MockTransport()
        transport.holdWrites = true
        let client = MacCommandClient(transport: transport)
        let one = Task { try await client.request(.getDevInfo) }
        for _ in 0..<30 { await Task.yield() }
        let two = Task { try await client.request(.readSettings) }
        try transport.reply(.getDevInfo)
        for _ in 0..<30 { await Task.yield() }
        XCTAssertEqual(transport.writes.count, 1)
        transport.holdWrites = false
        transport.writeGate?.resume(); transport.writeGate = nil
        _ = try await one.value
        for _ in 0..<30 { await Task.yield() }
        XCTAssertEqual(transport.writes.count, 2)
        try transport.reply(.readSettings)
        _ = try await two.value
    }

    @MainActor func testCancelActiveRequestResumesQueuedRequest() async throws {
        let transport = MockTransport()
        let client = MacCommandClient(transport: transport)
        let one = Task { try await client.request(.getDevInfo) }
        for _ in 0..<30 { await Task.yield() }
        let two = Task { try await client.request(.readSettings) }
        for _ in 0..<30 { await Task.yield() }
        one.cancel()
        do { _ = try await one.value; XCTFail("Expected cancellation") } catch { }
        do { _ = try await two.value; XCTFail("Expected cancellation") } catch { }
        XCTAssertFalse(transport.isConnected)
    }
}
