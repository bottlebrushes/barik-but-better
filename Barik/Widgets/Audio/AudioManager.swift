import AudioToolbox
import CoreAudio
import Foundation

/// An audio device that can be chosen as the default output or input.
struct AudioDevice: Identifiable, Equatable {
    let id: AudioObjectID
    let name: String
    /// SF Symbol shown for the device in the popup and, for headphones, in the bar.
    let symbolName: String
    let isHeadphones: Bool
}

/// Follows the default output and input devices, the output volume and mute state, and the
/// list of devices through CoreAudio property listeners; nothing is polled.
final class AudioManager: ObservableObject {
    static let shared = AudioManager()

    /// Output volume between 0 and 1, or nil when the output device exposes no volume (e.g. some HDMI displays).
    @Published private(set) var volume: Float?
    @Published private(set) var isMuted = false
    /// Whether the output device lets apps change its volume; some report a volume they do not let apps set.
    @Published private(set) var canSetVolume = false
    /// Whether the output device has a mute control that apps can set.
    @Published private(set) var canMute = false
    @Published private(set) var outputDevices: [AudioDevice] = []
    @Published private(set) var inputDevices: [AudioDevice] = []
    @Published private(set) var defaultOutputID = AudioObjectID(kAudioObjectUnknown)
    @Published private(set) var defaultInputID = AudioObjectID(kAudioObjectUnknown)

    var currentOutput: AudioDevice? {
        outputDevices.first { $0.id == defaultOutputID }
    }

    /// The device whose volume listeners are installed, so they can be removed from it after the
    /// default output changes.
    private var observedOutputID = AudioObjectID(kAudioObjectUnknown)
    private let listenerQueue = DispatchQueue.main
    private let systemObject = AudioObjectID(kAudioObjectSystemObject)

    private static let headphonesDataSource: UInt32 = 0x6864_706E  // 'hdpn'

    private static var devicesAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDevices,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
    private static var defaultOutputAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
    private static var defaultInputAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultInputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
    /// The virtual main volume also covers devices that only expose per-channel volumes.
    private static var volumeAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
        mScope: kAudioDevicePropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain)
    private static var muteAddress = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyMute,
        mScope: kAudioDevicePropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain)
    private static var dataSourceAddress = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyDataSource,
        mScope: kAudioDevicePropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain)

    private lazy var devicesListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        self?.refreshDevices()
    }
    private lazy var defaultOutputListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        self?.attachToDefaultOutput()
    }
    private lazy var defaultInputListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        self?.readDefaultInput()
    }
    private lazy var valueListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        self?.readValues()
    }
    /// A data source change (e.g. headphones plugged into the built-in jack) changes the device's symbol.
    private lazy var dataSourceListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        self?.refreshDevices()
    }

    private init() {
        AudioObjectAddPropertyListenerBlock(systemObject, &Self.devicesAddress, listenerQueue, devicesListener)
        AudioObjectAddPropertyListenerBlock(
            systemObject, &Self.defaultOutputAddress, listenerQueue, defaultOutputListener)
        AudioObjectAddPropertyListenerBlock(
            systemObject, &Self.defaultInputAddress, listenerQueue, defaultInputListener)
        refreshDevices()
        readDefaultInput()
        attachToDefaultOutput()
    }

    // MARK: - Actions

    /// Sets the output volume between 0 and 1, unmuting when the new volume is audible.
    func setVolume(_ newValue: Float) {
        guard observedOutputID != kAudioObjectUnknown, canSetVolume else { return }
        var value = min(max(newValue, 0), 1)
        if isMuted && canMute && value > 0 { setMuted(false) }
        let status = AudioObjectSetPropertyData(
            observedOutputID, &Self.volumeAddress, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
        if status == noErr {
            // Published right away so quick successive adjustments (scrolling) build on the new value
            // instead of one the listener has not delivered yet.
            if volume != value { volume = value }
        } else {
            // No listener reports an unchanged value, so publish the device's actual state.
            readValues()
        }
    }

    func adjustVolume(by delta: Float) {
        guard let volume else { return }
        setVolume(volume + delta)
    }

    func setMuted(_ muted: Bool) {
        guard observedOutputID != kAudioObjectUnknown, canMute else { return }
        var value: UInt32 = muted ? 1 : 0
        let status = AudioObjectSetPropertyData(
            observedOutputID, &Self.muteAddress, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
        if status != noErr {
            readValues()
        }
    }

    func setDefaultOutput(_ device: AudioDevice) {
        setDefaultDevice(device.id, address: &Self.defaultOutputAddress)
    }

    func setDefaultInput(_ device: AudioDevice) {
        setDefaultDevice(device.id, address: &Self.defaultInputAddress)
    }

    private func setDefaultDevice(_ deviceID: AudioObjectID, address: inout AudioObjectPropertyAddress) {
        var value = deviceID
        AudioObjectSetPropertyData(
            systemObject, &address, 0, nil, UInt32(MemoryLayout<AudioObjectID>.size), &value)
    }

    // MARK: - Reading state

    private func attachToDefaultOutput() {
        if observedOutputID != kAudioObjectUnknown {
            AudioObjectRemovePropertyListenerBlock(
                observedOutputID, &Self.volumeAddress, listenerQueue, valueListener)
            AudioObjectRemovePropertyListenerBlock(
                observedOutputID, &Self.muteAddress, listenerQueue, valueListener)
            AudioObjectRemovePropertyListenerBlock(
                observedOutputID, &Self.dataSourceAddress, listenerQueue, dataSourceListener)
        }
        observedOutputID = readDefaultDevice(&Self.defaultOutputAddress)
        if observedOutputID != kAudioObjectUnknown {
            AudioObjectAddPropertyListenerBlock(
                observedOutputID, &Self.volumeAddress, listenerQueue, valueListener)
            AudioObjectAddPropertyListenerBlock(
                observedOutputID, &Self.muteAddress, listenerQueue, valueListener)
            AudioObjectAddPropertyListenerBlock(
                observedOutputID, &Self.dataSourceAddress, listenerQueue, dataSourceListener)
        }
        if defaultOutputID != observedOutputID { defaultOutputID = observedOutputID }
        readValues()
    }

    private func readDefaultInput() {
        let deviceID = readDefaultDevice(&Self.defaultInputAddress)
        if defaultInputID != deviceID { defaultInputID = deviceID }
    }

    private func readDefaultDevice(_ address: inout AudioObjectPropertyAddress) -> AudioObjectID {
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(systemObject, &address, 0, nil, &size, &deviceID)
        return status == noErr ? deviceID : AudioObjectID(kAudioObjectUnknown)
    }

    private func readValues() {
        let deviceID = observedOutputID
        var newVolume: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        let hasVolume = deviceID != kAudioObjectUnknown
            && AudioObjectHasProperty(deviceID, &Self.volumeAddress)
            && AudioObjectGetPropertyData(deviceID, &Self.volumeAddress, 0, nil, &size, &newVolume) == noErr
        var muted: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        let hasMute = deviceID != kAudioObjectUnknown
            && AudioObjectHasProperty(deviceID, &Self.muteAddress)
            && AudioObjectGetPropertyData(deviceID, &Self.muteAddress, 0, nil, &size, &muted) == noErr

        let volumeValue: Float? = hasVolume ? newVolume : nil
        if volume != volumeValue { volume = volumeValue }
        let mutedValue = hasMute && muted != 0
        if isMuted != mutedValue { isMuted = mutedValue }
        let canSetVolumeValue = hasVolume && isSettable(deviceID, &Self.volumeAddress)
        if canSetVolume != canSetVolumeValue { canSetVolume = canSetVolumeValue }
        let canMuteValue = hasMute && isSettable(deviceID, &Self.muteAddress)
        if canMute != canMuteValue { canMute = canMuteValue }
    }

    private func isSettable(_ deviceID: AudioObjectID, _ address: inout AudioObjectPropertyAddress) -> Bool {
        var settable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(deviceID, &address, &settable) == noErr && settable.boolValue
    }

    // MARK: - Device list

    private func refreshDevices() {
        let deviceIDs = allDeviceIDs()
        let outputs = deviceIDs.compactMap { device($0, scope: kAudioDevicePropertyScopeOutput) }
        let inputs = deviceIDs.compactMap { device($0, scope: kAudioDevicePropertyScopeInput) }
        if outputDevices != outputs { outputDevices = outputs }
        if inputDevices != inputs { inputDevices = inputs }
    }

    private func allDeviceIDs() -> [AudioObjectID] {
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(systemObject, &Self.devicesAddress, 0, nil, &size) == noErr,
            size > 0
        else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(systemObject, &Self.devicesAddress, 0, nil, &size, &ids) == noErr
        else { return [] }
        return ids
    }

    /// Builds the device for the given scope, or nil when it cannot be the default device there,
    /// as the Sound settings and Control Center list only such devices.
    private func device(_ id: AudioObjectID, scope: AudioObjectPropertyScope) -> AudioDevice? {
        guard hasStreams(id, scope: scope),
            uint32(id, kAudioDevicePropertyDeviceCanBeDefaultDevice, scope: scope) == 1,
            uint32(id, kAudioDevicePropertyIsHidden, scope: kAudioObjectPropertyScopeGlobal) != 1,
            let name = name(id)
        else { return nil }

        let transport = uint32(id, kAudioDevicePropertyTransportType, scope: kAudioObjectPropertyScopeGlobal) ?? 0
        let isOutput = scope == kAudioDevicePropertyScopeOutput
        let lowercasedName = name.lowercased()

        let symbolName: String
        let isHeadphones: Bool
        switch transport {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            if lowercasedName.contains("airpods max") {
                symbolName = "airpodsmax"
            } else if lowercasedName.contains("airpods pro") {
                symbolName = "airpodspro"
            } else if lowercasedName.contains("airpods") {
                symbolName = "airpods"
            } else if lowercasedName.contains("beats") {
                symbolName = "beats.headphones"
            } else if lowercasedName.contains("speaker") {
                symbolName = "hifispeaker.fill"
            } else {
                symbolName = "headphones"
            }
            isHeadphones = isOutput && symbolName != "hifispeaker.fill"
        case kAudioDeviceTransportTypeBuiltIn:
            // Wired headphones show up either as a data source of the built-in output or, on Apple
            // silicon, as a separate built-in "External Headphones" device.
            let wiredHeadphones = isOutput
                && (uint32(id, kAudioDevicePropertyDataSource, scope: scope) == Self.headphonesDataSource
                    || lowercasedName.contains("headphone"))
            symbolName = wiredHeadphones ? "headphones" : (isOutput ? "laptopcomputer" : "mic.fill")
            isHeadphones = wiredHeadphones
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort:
            symbolName = "tv"
            isHeadphones = false
        case kAudioDeviceTransportTypeAirPlay:
            symbolName = "airplayaudio"
            isHeadphones = false
        case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate,
            kAudioDeviceTransportTypeAutoAggregate:
            symbolName = "waveform"
            isHeadphones = false
        default:
            symbolName = isOutput ? "hifispeaker.fill" : "mic.fill"
            isHeadphones = false
        }
        return AudioDevice(id: id, name: name, symbolName: symbolName, isHeadphones: isHeadphones)
    }

    private func hasStreams(_ id: AudioObjectID, scope: AudioObjectPropertyScope) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr && size > 0
    }

    private func uint32(
        _ id: AudioObjectID, _ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope
    ) -> UInt32? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(id, &address) else { return nil }
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private func name(_ id: AudioObjectID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &name) == noErr,
            let value = name?.takeRetainedValue()
        else { return nil }
        return value as String
    }
}
