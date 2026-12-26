import CoreBluetooth
import Foundation
import Observation

// S3/X3 GATT layout: VanMoofKit and YABA (protocol references in the README).
enum VanMoofField: UInt16, CaseIterable {
    case challenge = 0x5501, keyIndex = 0x5502
    case bellMetadata = 0x5511, bellBlock = 0x5512, transferStatus = 0x5513
    case speed = 0x5532, profile = 0x5535, shiftPoints = 0x5537, shiftMode = 0x5538
    case battery = 0x5541, firmware = 0x554A, shifterFirmware = 0x554F
    case bell = 0x5574

    private static func uuid(_ prefix: UInt16) -> CBUUID {
        CBUUID(string: String(format: "6ACC%04X-E631-4069-944D-B8CA7598AD50", Int(prefix)))
    }

    var uuid: CBUUID { Self.uuid(rawValue) }
    var service: CBUUID { Self.uuid(rawValue & 0xFFF0) }
}

enum VanMoofError: LocalizedError {
    case bluetooth, permission, disconnected, timeout, unavailable, invalidResponse, invalidKey, keychain(OSStatus)
    case notParked, profileLocked, rejected, lowBattery, bellTransfer, audio, clipLength

    var errorDescription: String? {
        switch self {
        case .bluetooth: "Bluetooth is off or unavailable."
        case .permission: "Allow Bluetooth for Sjel in Settings."
        case .disconnected: "The bike disconnected. Wake it and scan again."
        case .timeout: "The bike didn't respond in time. Wake it and scan again."
        case .unavailable: "This setting is unavailable on the connected bike."
        case .invalidResponse: "The bike returned an unexpected response."
        case .invalidKey: "Enter the bike’s 32-character hex key and its user key ID (0–255)."
        case .keychain(let code): "Could not access the bike key in Keychain (\(code))."
        case .notParked: "Stop the bike before changing its settings."
        case .profileLocked: "The bike firmware has locked its assist region."
        case .rejected: "The bike did not confirm the change. Refresh before riding."
        case .lowBattery: "Charge the bike to at least 20% before uploading a bell."
        case .bellTransfer: "The bike reported a bell transfer error. Select a built-in bell or retry while parked."
        case .audio: "Couldn't prepare audio. Try a WAV, MP3 or M4A file."
        case .clipLength: "Choose a clip no longer than five seconds."
        }
    }
}

struct NearbyVanMoof: Identifiable {
    let id: UUID
    let name: String
}

@MainActor
protocol VanMoofTransport: AnyObject {
    var nearby: [NearbyVanMoof] { get }
    var scanning: Bool { get }
    var notice: String? { get }
    var connected: Bool { get }
    var maxWrite: Int { get }
    var onTransferStatus: ((Data) -> Void)? { get set }

    func scan()
    func connect(to id: UUID) async throws
    func close(_ reason: (any Error)?)
    func supports(_ field: VanMoofField, _ operation: CBCharacteristicProperties) -> Bool
    func read(_ field: VanMoofField) async throws -> Data
    func write(_ data: Data, to field: VanMoofField) async throws
    func observeTransferStatus() async throws
}

@MainActor @Observable
final class VanMoofLink: NSObject, VanMoofTransport, @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate {
    private enum Event: Equatable {
        case connect, services, characteristics(CBUUID), read(CBUUID), write(CBUUID), subscribe(CBUUID)
    }

    private(set) var nearby: [NearbyVanMoof] = []
    private(set) var scanning = false
    private(set) var notice: String?
    private(set) var connected = false

    @ObservationIgnored private var central: CBCentralManager?
    @ObservationIgnored private var peripherals: [UUID: CBPeripheral] = [:]
    @ObservationIgnored private var bike: CBPeripheral?
    @ObservationIgnored private var fields: [CBUUID: CBCharacteristic] = [:]
    @ObservationIgnored private var scanDeadline: Task<Void, Never>?
    @ObservationIgnored private var pending: (event: Event, reply: CheckedContinuation<Data, any Error>)?
    @ObservationIgnored private var deadline: Task<Void, Never>?
    @ObservationIgnored var onTransferStatus: ((Data) -> Void)?

    func scan() {
        guard bike == nil, !scanning else { return }
        nearby = []
        peripherals = [:]
        notice = nil
        scanning = true
        if let central { centralManagerDidUpdateState(central) }
        else { central = CBCentralManager(delegate: self, queue: nil) }
        scanDeadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(12))
            guard !Task.isCancelled, let self, scanning else { return }
            stopScan()
            if nearby.isEmpty { notice = "No S3 or X3 found. Wake the bike and close other bike apps." }
        }
    }

    private func stopScan() {
        central?.stopScan()
        scanning = false
        scanDeadline?.cancel()
        scanDeadline = nil
    }

    func connect(to id: UUID) async throws {
        guard let central, let target = peripherals[id], bike == nil else { throw VanMoofError.disconnected }
        stopScan()
        notice = nil
        bike = target
        target.delegate = self
        _ = try await request(.connect, limit: .seconds(12)) { central.connect(target) }
        let fieldsByService = Dictionary(grouping: VanMoofField.allCases, by: \.service)
        _ = try await request(.services) { target.discoverServices(Array(fieldsByService.keys)) }
        for service in target.services ?? [] {
            guard let wanted = fieldsByService[service.uuid] else { continue }
            _ = try await request(.characteristics(service.uuid)) { target.discoverCharacteristics(wanted.map(\.uuid), for: service) }
            for field in service.characteristics ?? [] { fields[field.uuid] = field }
        }
        connected = true
    }

    func close(_ reason: (any Error)? = nil) {
        stopScan()
        finish(.failure(reason ?? VanMoofError.disconnected))
        if let bike { central?.cancelPeripheralConnection(bike); bike.delegate = nil }
        central?.delegate = nil
        central = nil
        bike = nil
        connected = false
        nearby = []
        peripherals = [:]
        fields = [:]
        notice = reason?.localizedDescription
        onTransferStatus = nil
    }

    func supports(_ field: VanMoofField, _ operation: CBCharacteristicProperties) -> Bool {
        fields[field.uuid]?.properties.contains(operation) == true
    }

    var maxWrite: Int {
        guard let bike else { return 0 }
        // Use the short ATT payload limit, even though the writes request a GATT acknowledgement.
        return min(bike.maximumWriteValueLength(for: .withResponse), bike.maximumWriteValueLength(for: .withoutResponse))
    }

    func read(_ field: VanMoofField) async throws -> Data {
        guard let bike else { throw VanMoofError.disconnected }
        guard let characteristic = fields[field.uuid], supports(field, .read) else { throw VanMoofError.unavailable }
        return try await request(.read(field.uuid)) { bike.readValue(for: characteristic) }
    }

    func write(_ data: Data, to field: VanMoofField) async throws {
        guard let bike else { throw VanMoofError.disconnected }
        guard let characteristic = fields[field.uuid], supports(field, .write), data.count <= maxWrite else {
            throw VanMoofError.unavailable
        }
        _ = try await request(.write(field.uuid)) { bike.writeValue(data, for: characteristic, type: .withResponse) }
    }

    func observeTransferStatus() async throws {
        guard let bike, let status = fields[VanMoofField.transferStatus.uuid],
              status.properties.contains(.notify) || status.properties.contains(.indicate), !status.isNotifying else { return }
        _ = try await request(.subscribe(status.uuid)) { bike.setNotifyValue(true, for: status) }
    }

    private func request(_ event: Event, limit: Duration = .seconds(5), start: () -> Void) async throws -> Data {
        try Task.checkCancellation()
        guard pending == nil else { throw VanMoofError.unavailable }
        return try await withCheckedThrowingContinuation { reply in
            pending = (event, reply)
            deadline = Task { [weak self] in
                try? await Task.sleep(for: limit)
                guard !Task.isCancelled else { return }
                // A late delegate callback must never be mistaken for the next request.
                self?.close(VanMoofError.timeout)
            }
            start()
        }
    }

    private func complete(_ event: Event, error: (any Error)?, value: Data = Data()) {
        guard pending?.event == event else { return }
        if let error { finish(.failure(error)) }
        else { finish(.success(value)) }
    }

    private func finish(_ result: Result<Data, any Error>) {
        deadline?.cancel()
        deadline = nil
        let reply = pending?.reply
        pending = nil
        reply?.resume(with: result)
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central === self.central else { return }
        switch central.state {
        case .poweredOn:
            // Some SX3 firmware advertises a name but not the security service UUID.
            if scanning { central.scanForPeripherals(withServices: nil) }
        case .unknown, .resetting: break
        case .unauthorized: close(VanMoofError.permission)
        default: close(VanMoofError.bluetooth)
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard central === self.central, scanning,
              let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name)?.uppercased(),
              name.hasPrefix("ES3-") || name.hasPrefix("EX3-"), peripherals[peripheral.identifier] == nil else { return }
        peripherals[peripheral.identifier] = peripheral
        nearby.append(NearbyVanMoof(id: peripheral.identifier, name: name))
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peripheral === bike else { return }
        complete(.connect, error: nil)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: (any Error)?) {
        if peripheral === bike { close(error ?? VanMoofError.disconnected) }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: (any Error)?) {
        if peripheral === bike { close(error ?? VanMoofError.disconnected) }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: (any Error)?) {
        if peripheral === bike { complete(.services, error: error) }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: (any Error)?) {
        if peripheral === bike { complete(.characteristics(service.uuid), error: error) }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: (any Error)?) {
        guard peripheral === bike else { return }
        if characteristic.uuid == VanMoofField.transferStatus.uuid {
            if error == nil, let value = characteristic.value { onTransferStatus?(value) }
        } else {
            complete(.read(characteristic.uuid), error: error ?? (characteristic.value == nil ? VanMoofError.invalidResponse : nil),
                     value: characteristic.value ?? Data())
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: (any Error)?) {
        if peripheral === bike { complete(.write(characteristic.uuid), error: error) }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: (any Error)?) {
        if peripheral === bike { complete(.subscribe(characteristic.uuid), error: error) }
    }
}
