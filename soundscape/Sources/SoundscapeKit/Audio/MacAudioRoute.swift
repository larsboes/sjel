#if os(macOS)
import CoreAudio
import Foundation

/// Inspects the macOS default audio output device via CoreAudio for headphone and stereo-channel detection.
enum MacAudioRoute {
    // The same device can switch between its headphone jack and built-in speakers.
    struct Output: Codable, Equatable {
        let device: AudioDeviceID
        let source: UInt32
        let headphones: Bool
    }

    static func currentOutput() -> Output? {
        guard let id = defaultOutputDeviceID() else { return nil }
        let status = currentStatus()
        guard status.channelCount > 0, id == defaultOutputDeviceID() else { return nil }
        return Output(device: id, source: dataSource(id), headphones: status.isHeadphones)
    }

    static func currentStatus() -> AudioRouteStatus {
        guard let deviceID = defaultOutputDeviceID() else {
            return AudioRouteStatus(outputName: "No Output", isHeadphones: false, channelCount: 0)
        }

        let name = deviceName(deviceID) ?? "Unknown Output"
        let channels = outputChannelCount(deviceID)
        let transport = transportType(deviceID)
        let source = dataSource(deviceID)
        return classify(
            name: name,
            transport: transport,
            dataSource: source,
            channelCount: channels,
            isMonoAudio: isSystemMonoAudioEnabled()
        )
    }

    static func classify(
        name: String,
        transport: UInt32,
        dataSource: UInt32,
        channelCount: Int,
        isMonoAudio: Bool = false
    ) -> AudioRouteStatus {
        let isHeadphones = detectHeadphones(name: name, transport: transport, dataSource: dataSource)
        let clampedChannels = max(0, channelCount)
        let effectiveChannels = isMonoAudio ? min(clampedChannels, 1) : clampedChannels
        return AudioRouteStatus(
            outputName: name,
            isHeadphones: isHeadphones,
            channelCount: effectiveChannels
        )
    }

    private static func isSystemMonoAudioEnabled() -> Bool {
        CFPreferencesCopyAppValue("stereoAsMono" as CFString, "com.apple.universalaccess" as CFString) as? Bool ?? false
    }

    static func defaultOutputDeviceID() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        )
        guard status == noErr, deviceID != kAudioObjectUnknown else { return nil }
        return deviceID
    }

    private static func deviceName(_ deviceID: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfName: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &cfName)
        guard status == noErr, let str = cfName?.takeRetainedValue() else { return nil }
        return str as String
    }

    private static func transportType(_ deviceID: AudioDeviceID) -> UInt32 {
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

    private static func dataSource(_ deviceID: AudioDeviceID) -> UInt32 {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDataSource,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var source: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &source)
        return status == noErr ? source : 0
    }

    private static func outputChannelCount(_ deviceID: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr, size > 0 else {
            return 0
        }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, raw) == noErr else {
            return 0
        }
        let list = raw.assumingMemoryBound(to: AudioBufferList.self)
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        let total = buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
        return max(0, total)
    }

    private static func detectHeadphones(name: String, transport: UInt32, dataSource: UInt32) -> Bool {
        // CoreAudio four-char codes: 'hdpn' (headphones), 'ispk' (internal speakers)
        let headphoneSource: UInt32 = 0x6864_706E
        let internalSpeakerSource: UInt32 = 0x6973_706B
        let lower = name.lowercased()

        let looksLikeSpeaker = lower.contains("speaker")
            || lower.contains("soundbar")
            || lower.contains("homepod")
            || lower.contains("display")
            || lower.contains("monitor")
            || lower.contains("television")

        if transport == kAudioDeviceTransportTypeBuiltIn {
            if dataSource == headphoneSource { return true }
            if dataSource == internalSpeakerSource { return false }
        }
        if transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE {
            return !looksLikeSpeaker
        }
        if transport == kAudioDeviceTransportTypeUSB {
            return !looksLikeSpeaker
        }
        if looksLikeSpeaker {
            return false
        }
        return lower.contains("headphone")
            || lower.contains("airpods")
            || lower.contains("wh-1000")
            || lower.contains("earpods")
            || lower.contains("beats")
            || lower.contains("buds")
    }
}

/// Observes CoreAudio default output device, data-source, and output stream configuration changes on macOS.
final class MacAudioRouteObserver: @unchecked Sendable {
    private let queue = DispatchQueue(label: "io.github.larsboes.sjel.audio-route")
    private var defaultDeviceBlock: AudioObjectPropertyListenerBlock?
    private var observedDeviceID: AudioDeviceID?
    private var dataSourceBlock: AudioObjectPropertyListenerBlock?
    private var streamConfigBlock: AudioObjectPropertyListenerBlock?
    private let onChange: @Sendable () -> Void

    init(onChange: @escaping @Sendable () -> Void) {
        self.onChange = onChange
        start()
    }

    deinit {
        stop()
    }

    private func start() {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.attachDeviceListeners()
            self?.onChange()
        }
        defaultDeviceBlock = block
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            queue,
            block
        )
        attachDeviceListeners()
    }

    private func attachDeviceListeners() {
        detachDeviceListeners()
        guard let deviceID = MacAudioRoute.defaultOutputDeviceID() else { return }
        var dataSourceAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDataSource,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var streamConfigAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        let dsBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.onChange()
        }
        let scBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.onChange()
        }
        observedDeviceID = deviceID
        dataSourceBlock = dsBlock
        streamConfigBlock = scBlock
        AudioObjectAddPropertyListenerBlock(deviceID, &dataSourceAddress, queue, dsBlock)
        AudioObjectAddPropertyListenerBlock(deviceID, &streamConfigAddress, queue, scBlock)
    }

    private func detachDeviceListeners() {
        guard let deviceID = observedDeviceID else { return }
        if let block = dataSourceBlock {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDataSource,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(deviceID, &address, queue, block)
        }
        if let block = streamConfigBlock {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreamConfiguration,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(deviceID, &address, queue, block)
        }
        observedDeviceID = nil
        dataSourceBlock = nil
        streamConfigBlock = nil
    }

    private func stop() {
        if let block = defaultDeviceBlock {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                queue,
                block
            )
            defaultDeviceBlock = nil
        }
        detachDeviceListeners()
    }
}
#endif
