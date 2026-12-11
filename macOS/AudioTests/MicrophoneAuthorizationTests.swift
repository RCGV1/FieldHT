import XCTest
import Foundation
@testable import FieldHTMac

private final class CompletionProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    var completed: Bool { lock.lock(); defer { lock.unlock() }; return done }
    func complete() { lock.lock(); done = true; lock.unlock() }
}

final class MicrophoneAuthorizationTests: XCTestCase {
    private func blockUI(for seconds: TimeInterval) { Foundation.Thread.sleep(forTimeInterval: seconds) }
    @MainActor func testAuthorizedDoesNotRequestPermissionAgain() async {
        var requests = 0
        let authorization = MicrophoneAuthorization(status: { .authorized }, request: { requests += 1; return true })
        let first = await authorization.authorize(), second = await authorization.authorize()
        XCTAssertTrue(first); XCTAssertTrue(second); XCTAssertEqual(requests, 0)
    }

    @MainActor func testDeniedAndRestrictedNeverReopenPermissionPrompt() async {
        for status in [MicrophoneAuthorization.Status.denied, .restricted] {
            var requests = 0
            let authorization = MicrophoneAuthorization(status: { status }, request: { requests += 1; return true })
            let granted = await authorization.authorize()
            XCTAssertFalse(granted); XCTAssertEqual(requests, 0)
        }
    }

    @MainActor func testConcurrentRequestsShareOnePromptEvenWhenOneCallerCancels() async {
        var requests = 0
        var gate: CheckedContinuation<Bool, Never>?
        let authorization = MicrophoneAuthorization(status: { .notDetermined }, request: {
            requests += 1
            return await withCheckedContinuation { gate = $0 }
        })
        let first = Task { await authorization.authorize() }
        let second = Task { await authorization.authorize() }
        for _ in 0..<100 where gate == nil { await Task.yield() }
        XCTAssertNotNil(gate)
        first.cancel(); gate?.resume(returning: true)
        let one = await first.value, two = await second.value
        XCTAssertTrue(one); XCTAssertTrue(two); XCTAssertEqual(requests, 1)
    }

    @MainActor func testRevokedPermissionIsNotCachedAsAuthorized() async {
        var status = MicrophoneAuthorization.Status.authorized
        let authorization = MicrophoneAuthorization(status: { status }, request: { XCTFail("Unexpected permission prompt"); return false })
        let before = await authorization.authorize()
        status = .denied
        let after = await authorization.authorize()
        XCTAssertTrue(before); XCTAssertFalse(after)
    }

    @MainActor func testBluetoothRunLoopKeepsServicingJobsAndTimersWhileUIIsBusy() async {
        let ready = expectation(description: "Bluetooth run loop ready")
        let timer = expectation(description: "Bluetooth timer independent of main")
        let probe = CompletionProbe()
        BluetoothRunLoop.shared.execute {
            XCTAssertFalse(Foundation.Thread.isMainThread)
            _ = Timer.scheduledTimer(withTimeInterval: 0.02, repeats: false) { _ in probe.complete(); timer.fulfill() }
            ready.fulfill()
        }
        await fulfillment(of: [ready], timeout: 1)
        blockUI(for: 0.1)
        XCTAssertTrue(probe.completed)
        await fulfillment(of: [timer], timeout: 0.1)
    }

    @MainActor func testNativeAudioSenderDoesNotHopBackToTheUIExecutor() async {
        let transport = ClassicRadioTransport()
        let sender = transport.makeAudioSender()
        let finished = expectation(description: "native send completed while UI blocked")
        let started = expectation(description: "native send started")
        let probe = CompletionProbe()
        Task.detached {
            started.fulfill()
            do { try await sender(Data([0])) } catch { }
            probe.complete()
            finished.fulfill()
        }
        await fulfillment(of: [started], timeout: 1)
        blockUI(for: 0.1)
        XCTAssertTrue(probe.completed)
        await fulfillment(of: [finished], timeout: 0.1)
    }
}
