import Foundation
@preconcurrency import IOBluetooth
import FieldHTMacCore

/// IOBluetooth needs a live run loop. A dispatch queue alone does not service its delegates.
final class BluetoothRunLoop: @unchecked Sendable {
    static let shared = BluetoothRunLoop()
    private let thread: Foundation.Thread
    private final class Job: NSObject {
        let body: @Sendable () -> Void
        init(_ body: @escaping @Sendable () -> Void) { self.body = body }
        @objc func run() { body() }
    }
    init() {
        thread = Foundation.Thread {
            let port = Port()
            RunLoop.current.add(port, forMode: .default)
            while !Foundation.Thread.current.isCancelled {
                autoreleasepool { _ = RunLoop.current.run(mode: .default, before: .distantFuture) }
            }
        }
        thread.name = "FieldHT Bluetooth IO"
        thread.qualityOfService = .userInteractive
        thread.start()
    }
    func execute(_ body: @escaping @Sendable () -> Void) {
        if Foundation.Thread.current === thread { body() }
        else { Job(body).perform(#selector(Job.run), on: thread, with: nil, waitUntilDone: false) }
    }
}

/// All mutable endpoint state and native calls are confined to BluetoothRunLoop.
final class RadioRFCOMMEndpoint: NSObject, IOBluetoothRFCOMMChannelDelegate {
    private final class Write {
        let bytes: Data
        var offset = 0
        let completion: (Result<Void, Error>) -> Void
        init(_ bytes: Data, _ completion: @escaping (Result<Void, Error>) -> Void) {
            self.bytes = bytes; self.completion = completion
        }
    }
    let loop: BluetoothRunLoop
    private(set) var channel: IOBluetoothRFCOMMChannel?
    private(set) var ready = false
    private var opening: ((Result<Void, Error>) -> Void)?
    private var openTimer: Timer?
    private var writeTimer: Timer?
    private var writes = [Write]()
    private var buffer: UnsafeMutableRawPointer?
    private var chunkSize = 0
    var onData: ((Data) -> Void)?
    var onClose: ((Error?) -> Void)?

    init(loop: BluetoothRunLoop) { self.loop = loop; super.init() }

    func open(device: IOBluetoothDevice, channelID: BluetoothRFCOMMChannelID, audio: Bool,
              completion: @escaping (Result<Void, Error>) -> Void) {
        if ready { completion(.success(())); return }
        guard opening == nil else { completion(.failure(MacRadioError.transport("The Bluetooth service is already opening."))); return }
        opening = completion
        let status = device.openRFCOMMChannelAsync(&channel, withChannelID: channelID, delegate: self)
        guard status == kIOReturnSuccess, channel != nil else {
            close(error: MacRadioError.transport("Could not open Bluetooth service \(channelID) (\(status)).")); return
        }
        guard opening != nil else { return }
        let deadline = ProcessInfo.processInfo.systemUptime + 8
        openTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.channel?.isOpen() == true || (audio && (self.channel?.getMTU() ?? 0) > 0) { self.finishOpen() }
            else if ProcessInfo.processInfo.systemUptime >= deadline {
                self.close(error: MacRadioError.transport("Timed out opening Bluetooth service \(channelID). Check that the radio is on and in range."))
            }
        }
    }

    func send(_ data: Data, completion: @escaping (Result<Void, Error>) -> Void) {
        guard ready, channel != nil else { completion(.failure(MacRadioError.notConnected)); return }
        guard !data.isEmpty else { completion(.success(())); return }
        guard writes.count < 32 else { completion(.failure(MacRadioError.transport("The Bluetooth write queue is full."))); return }
        writes.append(Write(Data(data), completion))
        writeNext()
    }

    private func writeNext() {
        guard buffer == nil, let job = writes.first, let channel, ready else { return }
        let mtu = Int(channel.getMTU())
        guard mtu > 0 else { close(error: MacRadioError.notConnected); return }
        chunkSize = min(mtu, min(Int(UInt16.max), job.bytes.count - job.offset))
        let bytes = UnsafeMutableRawPointer.allocate(byteCount: chunkSize, alignment: 1)
        job.bytes.copyBytes(to: bytes.assumingMemoryBound(to: UInt8.self), from: job.offset..<(job.offset + chunkSize))
        buffer = bytes
        let result = channel.writeAsync(bytes, length: UInt16(chunkSize), refcon: bytes)
        guard result == kIOReturnSuccess else { close(error: MacRadioError.transport("Bluetooth write failed (\(result)).")); return }
        guard buffer == bytes else { return }
        writeTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: false) { [weak self] _ in self?.close(error: MacRadioError.timedOut) }
    }

    private func finishOpen() {
        guard opening != nil else { return }
        openTimer?.invalidate(); openTimer = nil
        ready = true
        let callback = opening; opening = nil
        callback?(.success(()))
    }

    func close(error: Error? = nil) {
        openTimer?.invalidate(); openTimer = nil
        writeTimer?.invalidate(); writeTimer = nil
        let previous = channel
        channel = nil; ready = false
        previous?.setDelegate(nil); previous?.close()
        buffer?.deallocate(); buffer = nil
        let callback = opening; opening = nil
        let pending = writes; writes.removeAll()
        if previous != nil { onClose?(error) }
        callback?(.failure(error ?? MacRadioError.notConnected))
        for write in pending { write.completion(.failure(error ?? MacRadioError.notConnected)) }
    }

    func rfcommChannelOpenComplete(_ channel: IOBluetoothRFCOMMChannel!, status: IOReturn) {
        loop.execute { [weak self] in
            guard let self, channel === self.channel else { return }
            if status == kIOReturnSuccess { self.finishOpen() }
            else { self.close(error: MacRadioError.transport("Bluetooth open failed (\(status)).")) }
        }
    }
    func rfcommChannelClosed(_ channel: IOBluetoothRFCOMMChannel!) {
        loop.execute { [weak self] in
            guard let self, channel === self.channel, !channel.isOpen() else { return }
            self.close(error: MacRadioError.notConnected)
        }
    }
    func rfcommChannelData(_ channel: IOBluetoothRFCOMMChannel!, data pointer: UnsafeMutableRawPointer!, length: Int) {
        guard let pointer, length > 0 else { return }
        let bytes = Data(bytes: pointer, count: length)
        loop.execute { [weak self] in
            guard let self, channel === self.channel else { return }
            self.finishOpen()
            self.onData?(bytes)
        }
    }
    func rfcommChannelWriteComplete(_ channel: IOBluetoothRFCOMMChannel!, refcon: UnsafeMutableRawPointer!, status: IOReturn) {
        let token = refcon.map { UInt(bitPattern: $0) }
        loop.execute { [weak self] in
            guard let self, channel === self.channel, token == self.buffer.map({ UInt(bitPattern: $0) }), let job = self.writes.first else { return }
            self.writeTimer?.invalidate(); self.writeTimer = nil
            self.buffer?.deallocate(); self.buffer = nil
            guard status == kIOReturnSuccess else { self.close(error: MacRadioError.transport("Bluetooth write failed (\(status)).")); return }
            job.offset += self.chunkSize
            if job.offset == job.bytes.count {
                self.writes.removeFirst()
                job.completion(.success(()))
            }
            self.writeNext()
        }
    }
}
