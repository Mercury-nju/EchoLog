import Foundation
import CoreAudio
import Combine

public struct AudioInputDevice: Identifiable, Hashable {
    public let id: String          // Device UID
    public let deviceID: AudioDeviceID
    public let name: String
    public let isBuiltIn: Bool
    public let isBluetooth: Bool
    public let isDefault: Bool
}

@MainActor
public final class AudioDeviceManager: ObservableObject {
    @Published public private(set) var inputDevices: [AudioInputDevice] = []
    @Published public private(set) var defaultInputDevice: AudioInputDevice?

    public var onDevicesChanged: (() -> Void)?

    private var devicesListenerBlock: AudioObjectPropertyListenerBlock?
    private var defaultInputListenerBlock: AudioObjectPropertyListenerBlock?

    public init() {
        refreshDevices()
        installListeners()
    }

    deinit {
        removeListeners()
    }

    public func refreshDevices() {
        let defaultID = Self.getDefaultInputDeviceID()
        let deviceIDs = Self.getAllDeviceIDs()

        var found: [AudioInputDevice] = []
        for devID in deviceIDs {
            guard Self.hasInputChannels(deviceID: devID) else { continue }
            guard let uid = Self.getStringProperty(deviceID: devID, selector: kAudioDevicePropertyDeviceUID),
                  let name = Self.getStringProperty(deviceID: devID, selector: kAudioDevicePropertyDeviceNameCFString) else {
                continue
            }

            let transport = Self.getTransportType(deviceID: devID)
            let isBuiltIn = (transport == kAudioDeviceTransportTypeBuiltIn)
            let isBluetooth = (transport == kAudioDeviceTransportTypeBluetooth ||
                               transport == kAudioDeviceTransportTypeBluetoothLE)

            found.append(AudioInputDevice(
                id: uid,
                deviceID: devID,
                name: name,
                isBuiltIn: isBuiltIn,
                isBluetooth: isBluetooth,
                isDefault: devID == defaultID
            ))
        }

        // Put built-in first, then default, then alphabetical
        found.sort { a, b in
            if a.isBuiltIn != b.isBuiltIn { return a.isBuiltIn }
            if a.isDefault != b.isDefault { return a.isDefault }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }

        self.inputDevices = found
        self.defaultInputDevice = found.first(where: { $0.isDefault }) ?? found.first
    }

    public func resolvePreferredDevice(preference: MicrophonePreference, specificUID: String) -> AudioInputDevice? {
        refreshDevices()
        switch preference {
        case .preferBuiltIn:
            if let builtIn = inputDevices.first(where: { $0.isBuiltIn }) {
                return builtIn
            }
            return defaultInputDevice ?? inputDevices.first
        case .systemDefault:
            return defaultInputDevice ?? inputDevices.first
        case .specificDevice:
            if let exact = inputDevices.first(where: { $0.id == specificUID }) {
                return exact
            }
            // Fallback to built-in or default if specific device is unplugged
            return inputDevices.first(where: { $0.isBuiltIn }) ?? defaultInputDevice ?? inputDevices.first
        }
    }

    private func installListeners() {
        let systemObjectID = AudioObjectID(kAudioObjectSystemObject)

        var devicesAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        let devBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.refreshDevices()
                self.onDevicesChanged?()
            }
        }
        devicesListenerBlock = devBlock
        AudioObjectAddPropertyListenerBlock(systemObjectID, &devicesAddress, DispatchQueue.main, devBlock)

        var defaultAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        let defBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.refreshDevices()
                self.onDevicesChanged?()
            }
        }
        defaultInputListenerBlock = defBlock
        AudioObjectAddPropertyListenerBlock(systemObjectID, &defaultAddress, DispatchQueue.main, defBlock)
    }

    nonisolated private func removeListeners() {
        // Listeners live for app lifetime; cleanup happens automatically on exit
    }

    // MARK: - CoreAudio Helpers

    private static func getDefaultInputDeviceID() -> AudioDeviceID {
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        )
        return status == noErr ? deviceID : 0
    }

    private static func getAllDeviceIDs() -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr,
              size > 0 else {
            return []
        }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceIDs) == noErr else {
            return []
        }
        return deviceIDs
    }

    private static func hasInputChannels(deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr,
              size > 0 else {
            return false
        }
        let rawBuffer = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { rawBuffer.deallocate() }

        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, rawBuffer) == noErr else {
            return false
        }
        let bufferList = UnsafeMutableAudioBufferListPointer(rawBuffer.assumingMemoryBound(to: AudioBufferList.self))
        var channels: UInt32 = 0
        for buffer in bufferList {
            channels += buffer.mNumberChannels
        }
        return channels > 0
    }

    private static func getStringProperty(deviceID: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfStr: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &cfStr)
        guard status == noErr, let unwrapped = cfStr else { return nil }
        return unwrapped.takeRetainedValue() as String
    }

    private static func getTransportType(deviceID: AudioDeviceID) -> UInt32 {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &transport)
        return status == noErr ? transport : 0
    }
}
