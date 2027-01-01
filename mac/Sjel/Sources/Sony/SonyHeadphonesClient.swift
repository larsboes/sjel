import Foundation
@preconcurrency import IOBluetooth

struct PairedBluetoothHeadphone: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let address: String
    let isConnected: Bool
}

/// The channel owns each packet until its callback, even if the controller disconnects first.
/// If closing drops the callback, destroying the channel releases its remaining buffers.
enum SonyWrites {
    static func send(_ packet: Data, on channel: NSObject, write: (UnsafeMutableRawPointer, UInt16) -> IOReturn) -> IOReturn {
        let buffer = NSMutableData(data: packet)
        let bytes = buffer.mutableBytes
        objc_setAssociatedObject(channel, bytes, buffer, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        let result = write(bytes, UInt16(buffer.length))
        if result != kIOReturnSuccess { complete(on: channel, bytes: bytes) }
        return result
    }

    static func complete(on channel: NSObject, bytes: UnsafeMutableRawPointer) {
        objc_setAssociatedObject(channel, bytes, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }
}

@MainActor
@Observable
final class SonyHeadphonesController: NSObject, IOBluetoothRFCOMMChannelDelegate {
    var devices: [PairedBluetoothHeadphone] = []
    var selectedDeviceAddress: String?
    var autoSyncWithSoundscape = true
    let sound: HeadphoneSound
    private(set) var statusText = "Select paired Sony headphones to connect."
    private(set) var confirmed: SonyNoiseSettings?
    var isRFCOMMConnected: Bool { confirmed != nil }
    var isConnecting: Bool { (rfcommChannel != nil || pendingOpen != nil) && confirmed == nil }
    private var pendingOpen: Task<Void, Never>?
    private var reopenAfter: ContinuousClock.Instant = .now

    private var rfcommChannel: IOBluetoothRFCOMMChannel?
    private var codec = SonyMDRCodec()
    private var session = SonyMDRSession()
    private var timeout: Task<Void, Never>?
    private var debounceTask: Task<Void, Never>?
    private var inFlight: SonyNoiseSettings?
    private var queued: SonyNoiseSettings?
    private var lastAmbientLevel = 10

    // Only user edits go through these setters. Device reports must not trigger writes.
    private var selection: SonyNoiseSettings? { queued ?? inFlight ?? confirmed }
    var ancMode: SonyANCMode {
        get { selection?.mode ?? .noiseCancelling }
        set { setMode(newValue) }
    }
    var ambientLevel: Double {
        get {
            if let selection, selection.mode == .ambient { return Double(selection.level) }
            return Double(lastAmbientLevel)
        }
        set { setMode(.ambient, level: Int(newValue.rounded()), debounce: true) }
    }
    var focusOnVoice: Bool {
        get { selection?.voice ?? false }
        set { setMode(.ambient, voice: newValue) }
    }

    @ObservationIgnored nonisolated(unsafe) private var connectNotification: IOBluetoothUserNotification?

    deinit {
        connectNotification?.unregister()
    }

    /// True while paired Sony headphones have a Bluetooth link. The menu bar shows its
    /// Sony card only then.
    var hasConnectedSony: Bool {
        isRFCOMMConnected || devices.contains { $0.isConnected && Self.isSony($0.name) }
    }

    override convenience init() { self.init(watchesBluetooth: true) }

    /// Tests pass false: macOS ends a process that opens Bluetooth without a usage description.
    init(watchesBluetooth: Bool) {
        sound = HeadphoneSound(watches: watchesBluetooth)
        super.init()
        guard watchesBluetooth else { return }
        refreshDevices()
        // IOBluetooth calls these on the main run loop. Each connect also registers a
        // disconnect notification for that device.
        connectNotification = IOBluetoothDevice.register(
            forConnectNotifications: self, selector: #selector(bluetoothDeviceConnected(_:device:)))
    }

    @objc private nonisolated func bluetoothDeviceConnected(
        _ note: IOBluetoothUserNotification, device: IOBluetoothDevice
    ) {
        device.register(forDisconnectNotification: self, selector: #selector(bluetoothDeviceDisconnected(_:device:)))
        Task { @MainActor in self.refreshDevices() }
    }

    @objc private nonisolated func bluetoothDeviceDisconnected(
        _ note: IOBluetoothUserNotification, device: IOBluetoothDevice
    ) {
        note.unregister()
        Task { @MainActor in self.refreshDevices() }
    }

    nonisolated static func isSony(_ name: String) -> Bool {
        ["sony", "wh-", "wf-"].contains { name.localizedCaseInsensitiveContains($0) }
    }

    func refreshDevices() {
        let paired = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
        devices = paired.compactMap { dev in
            guard let addr = dev.addressString else { return nil }
            let name = dev.name ?? addr
            return PairedBluetoothHeadphone(
                id: addr,
                name: name,
                address: addr,
                isConnected: dev.isConnected()
            )
        }
        .sorted {
            let aSony = Self.isSony($0.name), bSony = Self.isSony($1.name)
            if aSony != bSony { return aSony && !bSony }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        guard !isConnecting, !isRFCOMMConnected else { return }
        if let connected = devices.first(where: { $0.isConnected && Self.isSony($0.name) }) {
            selectedDeviceAddress = connected.address
        } else if selectedDeviceAddress == nil {
            selectedDeviceAddress = devices.first?.address
        }
    }

    func connect() {
        guard !isConnecting, !isRFCOMMConnected else { return }
        // IOBluetooth can return the closing channel if we reopen in the same run-loop turn.
        if reopenAfter > .now {
            pendingOpen = Task { [weak self, reopenAfter] in
                do { try await Task.sleep(until: reopenAfter, clock: .continuous) } catch { return }
                self?.pendingOpen = nil
                self?.connect()
            }
            return
        }
        guard let address = selectedDeviceAddress,
              let device = IOBluetoothDevice(addressString: address) else {
            statusText = "No Bluetooth device selected."
            return
        }
        let uuid = withUnsafeBytes(of: SonyMDRCodec.serviceUUID.uuid) {
            IOBluetoothSDPUUID(bytes: $0.baseAddress!, length: $0.count)
        }
        var channelID: BluetoothRFCOMMChannelID = 0
        guard let service = device.getServiceRecord(for: uuid),
              service.getRFCOMMChannelID(&channelID) == kIOReturnSuccess, channelID > 0 else {
            statusText = "No Sony MDR v1 service found. Check the Bluetooth connection and model."
            return
        }
        statusText = "Connecting to \(device.name ?? address)…"
        // Open on the main run loop so IOBluetooth delivers the channel callbacks there.
        var channel: IOBluetoothRFCOMMChannel?
        let status = device.openRFCOMMChannelAsync(&channel, withChannelID: channelID, delegate: self)
        guard status == kIOReturnSuccess, let channel else {
            statusText = Self.openFailure(channelID: channelID, status: status)
            return
        }
        rfcommChannel = channel
        startTimeout()
    }

    private static func openFailure(channelID: BluetoothRFCOMMChannelID, status: IOReturn) -> String {
        "Could not open Sony channel \(channelID) (\(status)). Check the Bluetooth connection."
    }

    private func startTimeout() {
        timeout?.cancel()
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            self?.close("No reply from the headphones. Reconnect to check the mode.")
        }
    }

    func disconnect() {
        close("Disconnected.")
    }

    private func close(_ message: String) {
        timeout?.cancel()
        debounceTask?.cancel()
        debounceTask = nil
        pendingOpen?.cancel()
        pendingOpen = nil
        let channel = rfcommChannel
        rfcommChannel = nil
        reopenAfter = .now + .milliseconds(500)
        channel?.setDelegate(nil)
        channel?.close()
        confirmed = nil
        queued = nil
        inFlight = nil
        codec = SonyMDRCodec()
        session = SonyMDRSession()
        statusText = message
    }

    func setMode(_ mode: SonyANCMode, level: Int? = nil, voice: Bool? = nil, debounce: Bool = false) {
        guard isRFCOMMConnected else { return }
        queued = SonyNoiseSettings(mode: mode, level: level ?? Int(ambientLevel), voice: voice ?? focusOnVoice)
        debounceTask?.cancel()
        debounceTask = nil
        if debounce {
            debounceTask = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
                self?.debounceTask = nil
                self?.sendQueued()
            }
        } else {
            sendQueued()
        }
    }

    private func sendQueued() {
        guard debounceTask == nil, let queued, let packet = session.set(queued) else { return }
        inFlight = queued
        self.queued = nil
        statusText = "Checking \(queued.description)…"
        startTimeout()
        write(packet)
    }

    private func write(_ packet: Data) {
        guard let channel = rfcommChannel else { return }
        guard !packet.isEmpty, packet.count <= Int(channel.getMTU()) else {
            close("Sony write failed (invalid packet length). Reconnect to check the mode.")
            return
        }
        let result = SonyWrites.send(packet, on: channel) { bytes, length in
            channel.writeAsync(bytes, length: length, refcon: bytes)
        }
        if result != kIOReturnSuccess {
            close("Sony write failed (\(result)). Reconnect to check the mode.")
        }
    }

    private func receive(_ data: Data) {
        for frame in codec.receive(data) {
            for action in session.receive(frame) {
                guard rfcommChannel != nil else { return }
                switch action {
                case .send(let packet):
                    write(packet)
                case .report(let actual):
                    timeout?.cancel()
                    confirmed = actual
                    if actual.level > 0 { lastAmbientLevel = actual.level }
                    if let expected = inFlight, expected.mode != actual.mode || (expected.mode == .ambient && expected != actual) {
                        statusText = "Requested \(expected.description). Headphones report \(actual.description)."
                    } else {
                        statusText = "Headphones report \(actual.description)."
                    }
                    inFlight = nil
                    sendQueued()
                }
            }
        }
    }

    nonisolated func rfcommChannelOpenComplete(_ channel: IOBluetoothRFCOMMChannel!, status error: IOReturn) {
        nonisolated(unsafe) let opened = channel
        MainActor.assumeIsolated {
            guard let opened, opened === self.rfcommChannel else { return }
            guard error == kIOReturnSuccess else {
                close(Self.openFailure(channelID: opened.getID(), status: error))
                return
            }
            statusText = "Reading noise control…"
            write(session.handshake)
        }
    }

    nonisolated func rfcommChannelData(
        _ channel: IOBluetoothRFCOMMChannel!, data pointer: UnsafeMutableRawPointer!, length: Int
    ) {
        guard let pointer, length > 0 else { return }
        let data = Data(bytes: pointer, count: length)
        nonisolated(unsafe) let source = channel
        MainActor.assumeIsolated {
            guard let source, source === self.rfcommChannel else { return }
            receive(data)
        }
    }

    nonisolated func rfcommChannelWriteComplete(
        _ channel: IOBluetoothRFCOMMChannel!, refcon: UnsafeMutableRawPointer!, status error: IOReturn
    ) {
        guard let channel, let refcon else { return }
        SonyWrites.complete(on: channel, bytes: refcon)
        nonisolated(unsafe) let source = channel
        MainActor.assumeIsolated {
            guard source === self.rfcommChannel else { return }
            if error != kIOReturnSuccess {
                close("Sony write failed (\(error)). Reconnect to check the mode.")
            }
        }
    }

    nonisolated func rfcommChannelClosed(_ channel: IOBluetoothRFCOMMChannel!) {
        nonisolated(unsafe) let closed = channel
        MainActor.assumeIsolated {
            guard let closed, closed === self.rfcommChannel else { return }
            close("Sony control disconnected.")
        }
    }
}
