import Foundation
import XCTest
@testable import FieldHTMacCore

final class MacUpdateProtocolTests: XCTestCase {
    private func begin(_ policy: FirmwareUpdateSession.Policy = .trialBoot) throws -> FirmwareUpdateSession {
        let image = try FirmwareImage(data: Data([1, 2, 3]))
        var session = FirmwareUpdateSession(image: image, policy: policy)
        _ = try session.start()
        _ = try session.receive(.init(command: .syncConfirmation, payload: Data([0]) + image.syncIdentifier + Data([3])))
        _ = try session.receive(.init(command: .startConfirmation, payload: Data([0, 6, 0x66])))
        return session
    }

    private func staged(_ policy: FirmwareUpdateSession.Policy = .trialBoot) throws -> FirmwareUpdateSession {
        var session = try begin(policy)
        _ = try session.receive(.init(command: .dataBytesRequest, payload: Data([0, 0, 0, 3, 0, 0, 0, 0])))
        _ = try session.receive(.init(command: .transferComplete))
        return session
    }

    func testTwoConnectionsAndTwoExplicitConfirmations() throws {
        for startCode: UInt8 in [0, 9] {
            var session = try staged()
            XCTAssertThrowsError(try session.confirmCommit())
            XCTAssertEqual(try session.confirmTransfer().payload, Data([0]))
            XCTAssertEqual(session.state, .awaitingReboot)
            XCTAssertThrowsError(try session.resumeAfterReconnect())
            session.connectionLost()
            session.connectionLost()
            let sync = try session.resumeAfterReconnect()
            _ = try session.receive(.init(command: .syncConfirmation, payload: Data([3]) + sync.payload + Data([3])))
            XCTAssertEqual(try session.receive(.init(command: .startConfirmation, payload: Data([startCode, 6, 0x66]))), [])
            XCTAssertEqual(session.state, .awaitingCommitConfirmation)
            XCTAssertThrowsError(try session.receive(.init(command: .complete)))
            XCTAssertEqual(try session.confirmCommit(), .init(command: .updateInProgressResponse, payload: Data([0])))
            _ = try session.receive(.init(command: .complete))
            XCTAssertEqual(session.state, .completed)
            XCTAssertThrowsError(try session.confirmCommit())
        }
    }

    func testValidationOnlyCanNeverActivate() throws {
        var session = try staged(.validationOnly)
        XCTAssertThrowsError(try session.confirmTransfer()) { error in
            XCTAssertEqual(error as? FirmwareUpdateError, .policyProhibitsActivation)
        }
        XCTAssertThrowsError(try session.confirmCommit())
        XCTAssertEqual(session.state, .awaitingTransferConfirmation)
        XCTAssertEqual(session.abort().command, .abortRequest)
        _ = try session.receive(.init(command: .abortConfirmation))
        XCTAssertEqual(session.state, .aborted)
    }

    func testSyncRequiresMatchingImageAndKnownResumeState() throws {
        let image = try FirmwareImage(data: Data([1]))
        var session = FirmwareUpdateSession(image: image)
        _ = try session.start()
        XCTAssertThrowsError(try session.start())
        XCTAssertThrowsError(try session.receive(.init(command: .syncConfirmation, payload: Data([0, 0, 0, 0, 0, 3]))))
        for point: UInt8 in [3, 4, 255] {
            XCTAssertThrowsError(try session.receive(.init(command: .syncConfirmation, payload: Data([point]) + image.syncIdentifier + Data([3]))))
        }
        XCTAssertEqual(session.state, .awaitingSync)
    }

    func testPostRebootRejectsWrongResumeAndDifferentImage() throws {
        var session = try staged()
        _ = try session.confirmTransfer()
        session.connectionLost()
        let sync = try session.resumeAfterReconnect()
        XCTAssertThrowsError(try session.receive(.init(command: .syncConfirmation, payload: Data([0]) + sync.payload + Data([3])))) { error in
            XCTAssertEqual(error as? FirmwareUpdateError, .unexpectedTrialResumeState(0))
            XCTAssertTrue(error.localizedDescription.contains("state 0"))
        }
        XCTAssertEqual(session.state, .awaitingSync)
        XCTAssertThrowsError(try session.confirmCommit())
        XCTAssertThrowsError(try session.receive(.init(command: .syncConfirmation, payload: Data([3, 0, 0, 0, 0, 3]))))
    }

    func testValidationStartsAfterFinalBytesAndUnknownBackoffFailsClosed() throws {
        var session = try begin()
        XCTAssertThrowsError(try session.receive(.init(command: .transferComplete)))
        let packets = try session.receive(.init(command: .dataBytesRequest, payload: Data([0, 0, 0, 9, 0, 0, 0, 0])))
        XCTAssertEqual(packets.map(\.command), [.data, .validationDoneRequest])
        XCTAssertThrowsError(try session.receive(.init(command: .dataBytesRequest, payload: Data(repeating: 0, count: 8))))
        XCTAssertThrowsError(try session.receive(.init(command: .validationDoneConfirmation, payload: Data([1, 244])))) { error in
            XCTAssertEqual(error as? FirmwareUpdateError, .unsupportedValidationReply)
        }
        XCTAssertEqual(session.state, .aborted)
        XCTAssertThrowsError(try session.receive(.init(command: .transferComplete)))
    }

    func testLargeRequestSplitsWithoutDiscardingBytes() throws {
        let bytes = Data((0..<601).map { UInt8($0 & 255) })
        var transfer = FirmwareTransfer(image: try FirmwareImage(data: bytes))
        let packets = try transfer.packets(for: .init(maxBytes: Int.max, resumeAdvance: 1))
        XCTAssertEqual(packets.map { $0.payload.count }, [251, 251, 101])
        XCTAssertEqual(packets.map { $0.payload.first! }, [0, 0, 1])
        XCTAssertEqual(packets.reduce(into: Data()) { $0.append($1.payload.dropFirst()) }, bytes.dropFirst())
        XCTAssertTrue(transfer.isComplete)
    }

    func testLowBatteryErrorPreservesCodeAndStopsSession() throws {
        var session = try begin()
        XCTAssertThrowsError(try session.receive(.init(command: .error, payload: Data([0, 33])))) { error in
            XCTAssertEqual(error as? FirmwareUpdateError, .deviceReportedError(33))
        }
        XCTAssertEqual(session.state, .aborted)
        XCTAssertThrowsError(try session.confirmTransfer())
    }

    func testPacketLengthCannotWrapAndSlicedDataDecodes() throws {
        let packet = VMUpdatePacket(command: .data, payload: Data(repeating: 0, count: 65536))
        XCTAssertThrowsError(try packet.encoded)
        XCTAssertThrowsError(try VMUpdatePacket(encoded: Data([4, 0, 2, 1])))
        let data = Data([99, 19, 0, 1, 2]).dropFirst()
        XCTAssertEqual(try VMUpdatePacket(encoded: data).payload, Data([2]))
    }

    func testFragmentedAndConcatenatedControlFramesWithChecksum() throws {
        let frame = try FirmwareControlFrame(command: .eventNotification, payload: Data([18, 11, 0, 0]))
        var checksumFrame = frame.encoded
        checksumFrame[2] = 1
        checksumFrame.append(checksumFrame.reduce(0, ^))
        var stream = FirmwareControlStream()
        var decoded: [FirmwareControlFrame] = []
        for byte in checksumFrame { decoded += try stream.append(Data([byte])) }
        XCTAssertEqual(decoded, [frame])
        XCTAssertEqual(try stream.append(frame.encoded + frame.encoded), [frame, frame])
        try stream.finish()
        _ = try stream.append(Data([0xFF]))
        XCTAssertThrowsError(try stream.finish())
        XCTAssertThrowsError(try stream.append(Data([0])))
        checksumFrame[checksumFrame.count - 1] ^= 1
        XCTAssertThrowsError(try FirmwareControlFrame(encoded: checksumFrame))
    }

    func testDriverDecodesRealVMUNotificationAndRejectsRegistrationAsEvent() throws {
        let image = try FirmwareImage(data: Data("abc".utf8))
        var driver = FirmwareUpdateDriver(image: image)
        _ = try driver.connectionFrames()
        let ack = try FirmwareControlFrame(encoded: Data([255, 1, 0, 1, 0, 10, 0x86, 0x40, 0]))
        _ = try driver.receive(ack)
        _ = try driver.beginUpdate()
        let sync = Data([18, 20, 0, 6, 0]) + image.syncIdentifier + Data([3])
        XCTAssertThrowsError(try driver.receive(FirmwareControlFrame(command: .notification, payload: sync)))
        let result = try driver.receive(FirmwareControlFrame(command: .eventNotification, payload: sync))
        XCTAssertEqual(try VMUpdatePacket(encoded: result[0].payload).command, .startRequest)
    }

    func testDriverExposesUnverifiedValidationErrorAndConnectionGuards() throws {
        let image = try FirmwareImage(data: Data([1, 2, 3]))
        var driver = FirmwareUpdateDriver(image: image)
        XCTAssertThrowsError(try driver.confirmTransfer())
        XCTAssertThrowsError(try driver.confirmCommit())
        XCTAssertThrowsError(try driver.abort())
        _ = try driver.connectionFrames()
        _ = try driver.receive(FirmwareControlFrame(command: .connect, payload: Data([0]), isReply: true))
        _ = try driver.beginUpdate()
        _ = try driver.receive(.init(command: .syncConfirmation, payload: Data([0]) + image.syncIdentifier + Data([3])))
        _ = try driver.receive(.init(command: .startConfirmation, payload: Data([0, 6, 0x66])))
        _ = try driver.receive(.init(command: .dataBytesRequest, payload: Data([0, 0, 0, 3, 0, 0, 0, 0])))
        XCTAssertThrowsError(try driver.receive(.init(command: .validationDoneConfirmation, payload: Data([0, 100]))))
        XCTAssertEqual(driver.state, .aborted)
        XCTAssertEqual(try VMUpdatePacket(encoded: driver.abort().payload).command, .abortRequest)
    }

    func testControlFrameSupportsFullUInt8PayloadLength() throws {
        let frame = try FirmwareControlFrame(command: .control, payload: Data(repeating: 0, count: 255))
        XCTAssertEqual(try FirmwareControlFrame(encoded: frame.encoded), frame)
        XCTAssertThrowsError(try FirmwareControlFrame(command: .control, payload: Data(repeating: 0, count: 256)))
    }

    func testFinalBlockIsNotPaddedOrRestarted() throws {
        var transfer = FirmwareTransfer(image: try FirmwareImage(data: Data([1, 2, 3])))
        let request = FirmwareDataRequest(maxBytes: 250, resumeAdvance: 0)
        XCTAssertEqual(try transfer.packet(for: request).payload, Data([1, 1, 2, 3]))
        XCTAssertEqual(transfer.offset, 3)
        XCTAssertThrowsError(try transfer.packet(for: request))
    }

    func testOutOfRangeResumeCannotRestartOrOverflow() throws {
        var transfer = FirmwareTransfer(image: try FirmwareImage(data: Data([1, 2, 3])))
        for skip in [-1, 3, Int.max] {
            XCTAssertThrowsError(try transfer.packet(for: .init(maxBytes: 250, resumeAdvance: skip)))
            XCTAssertEqual(transfer.offset, 0)
        }
    }

    func testMalformedSyncDoesNotDefaultToDataTransfer() throws {
        var session = FirmwareUpdateSession(image: try FirmwareImage(data: Data([1])))
        _ = try session.start()
        XCTAssertThrowsError(try session.receive(.init(command: .syncConfirmation)))
        XCTAssertEqual(session.state, .awaitingSync)
    }

    func testUnknownControlFlagsAreRejected() throws {
        XCTAssertThrowsError(try FirmwareControlFrame(encoded: Data([0xFF, 1, 2, 0, 0, 10, 6, 64])))
    }

    func testImageUsesMD5TailForSync() throws {
        let image = try FirmwareImage(data: Data("abc".utf8))

        XCTAssertEqual(image.md5Hex, "900150983cd24fb0d6963f7d28e17f72")
        XCTAssertEqual(image.syncIdentifier, Data([0x28, 0xE1, 0x7F, 0x72]))
    }

    func testControlFrameWrapsVMUpdatePacket() throws {
        let update = VMUpdatePacket(command: .syncRequest, payload: Data([0x28, 0xE1, 0x7F, 0x72]))
        let frame = try FirmwareControlFrame(command: .control, payload: update.encoded)

        XCTAssertEqual(
            frame.encoded,
            Data([0xFF, 0x01, 0x00, 0x07, 0x00, 0x0A, 0x06, 0x42, 0x13, 0x00, 0x04, 0x28, 0xE1, 0x7F, 0x72])
        )
        XCTAssertEqual(try FirmwareControlFrame(encoded: frame.encoded), frame)
    }

    func testTransferWaitsForExplicitConfirmations() throws {
        let image = try FirmwareImage(data: Data([0x01, 0x02, 0x03]))
        var session = FirmwareUpdateSession(image: image, policy: .trialBoot)

        XCTAssertEqual(try session.start().command, .syncRequest)
        XCTAssertEqual(
            try session.receive(VMUpdatePacket(command: .syncConfirmation, payload: Data([0]) + image.syncIdentifier + Data([3]))),
            [VMUpdatePacket(command: .startRequest)]
        )
        XCTAssertEqual(
            try session.receive(VMUpdatePacket(command: .startConfirmation, payload: Data([0, 6, 0x66]))),
            [VMUpdatePacket(command: .startDataRequest)]
        )
        let packets = try session.receive(.init(command: .dataBytesRequest, payload: Data([0, 0, 0, 3, 0, 0, 0, 0])))
        XCTAssertEqual(packets.map(\.command), [.data, .validationDoneRequest])
        XCTAssertEqual(
            try session.receive(VMUpdatePacket(command: .transferComplete)),
            []
        )
        XCTAssertEqual(session.state, .awaitingTransferConfirmation)
        XCTAssertEqual(
            try session.confirmTransfer(),
            VMUpdatePacket(command: .transferCompleteResponse, payload: Data([0]))
        )
    }

    func testDriverProducesControlFramesForConnectionAndUpdate() throws {
        var driver = try FirmwareUpdateDriver(image: FirmwareImage(data: Data("abc".utf8)))
        let connect = try FirmwareControlFrame(command: .connect)
        let sync = try FirmwareControlFrame(
            command: .control,
            payload: VMUpdatePacket(command: .syncRequest, payload: Data([0x28, 0xE1, 0x7F, 0x72])).encoded
        )

        XCTAssertEqual(
            try driver.connectionFrames(),
            [connect]
        )
        XCTAssertThrowsError(try driver.beginUpdate())
        _ = try driver.receive(FirmwareControlFrame(command: .connect, payload: Data([0]), isReply: true))
        XCTAssertEqual(try driver.beginUpdate(), sync)
    }
}
