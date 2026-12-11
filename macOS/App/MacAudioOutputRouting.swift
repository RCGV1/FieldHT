import AudioToolbox
import CoreAudio
import Foundation
import Observation

@MainActor @Observable
final class MacAudioOutputRouting {
    struct Device: Identifiable, Equatable {
        let id: String
        let objectID: AudioDeviceID
        let name: String
    }

    private(set) var devices: [Device] = []
    private(set) var current: Device?
    private(set) var selectedUID: String?
    var onChange: ((AudioDeviceID?) -> Void)?

    private let defaults: UserDefaults
    private let object = AudioObjectID(kAudioObjectSystemObject)
    @ObservationIgnored private var listener: DeviceListener?
    private static let preference = "FieldHT.mac.receiveOutputUID"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        selectedUID = defaults.string(forKey: Self.preference)
        listener = DeviceListener(object: object) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }
        refresh()
    }

    private final class DeviceListener {
        let object: AudioObjectID
        let block: AudioObjectPropertyListenerBlock
        let properties: [AudioObjectPropertySelector]

        init(object: AudioObjectID, block: @escaping AudioObjectPropertyListenerBlock) {
            self.object = object
            self.block = block
            properties = [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice].filter { selector in
                var address = MacAudioOutputRouting.address(selector)
                return AudioObjectAddPropertyListenerBlock(object, &address, .main, block) == noErr
            }
        }

        deinit {
            for property in properties {
                var address = MacAudioOutputRouting.address(property)
                AudioObjectRemovePropertyListenerBlock(object, &address, .main, block)
            }
        }
    }

    func select(_ uid: String?) {
        selectedUID = uid
        defaults.set(uid, forKey: Self.preference)
        refresh()
    }

    func refresh() {
        updateDevices(inventory(), defaultOutputID: systemDefaultOutputID())
    }

    func updateDevices(_ devices: [Device], defaultOutputID: AudioDeviceID?) {
        let previous = current
        self.devices = devices
        current = selectedUID.flatMap { uid in devices.first { $0.id == uid } }
            ?? devices.first { $0.objectID == defaultOutputID }
        if previous?.id != current?.id || previous?.objectID != current?.objectID { onChange?(current?.objectID) }
    }

    private func systemDefaultOutputID() -> AudioDeviceID? {
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &id) == noErr else { return nil }
        return id
    }

    private func inventory() -> [Device] {
        var address = Self.address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        let width = MemoryLayout<AudioDeviceID>.size
        var ids = Array(repeating: AudioDeviceID(0), count: Int(size) / width)
        guard ids.withUnsafeMutableBytes({
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0.baseAddress!)
        }) == noErr else { return [] }

        return ids.prefix(Int(size) / width).compactMap { id in
            var streams = Self.address(kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeOutput)
            var streamSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &streamSize) == noErr, streamSize > 0,
                  let uid = stringProperty(kAudioDevicePropertyDeviceUID, on: id),
                  let name = stringProperty(kAudioObjectPropertyName, on: id) else { return nil }
            return Device(id: uid, objectID: id, name: name)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func stringProperty(_ selector: AudioObjectPropertySelector, on id: AudioDeviceID) -> String? {
        var address = Self.address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    nonisolated private static func address(_ selector: AudioObjectPropertySelector,
                                            scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    nonisolated static func bind(_ unit: AudioUnit, to id: AudioDeviceID) throws {
        var requested = id
        var actual = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let setResult = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global,
                                             0, &requested, size)
        guard setResult == noErr,
              AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global,
                                   0, &actual, &size) == noErr, actual == requested else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(setResult),
                          userInfo: [NSLocalizedDescriptionKey: "The selected receive output could not be opened."])
        }
    }
}
