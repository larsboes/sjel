import CommonCrypto
import Foundation
import Security
import zlib

struct VanMoofOwnerKey {
    let bytes: Data
    let id: UInt8

    init(hex: String, id: String) throws {
        let text = Array(hex.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        guard text.count == 32, text.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }),
              let keyID = UInt8(id.trimmingCharacters(in: .whitespacesAndNewlines)) else { throw VanMoofError.invalidKey }
        bytes = Data(stride(from: 0, to: text.count, by: 2).compactMap {
            UInt8(String(decoding: text[$0...$0 + 1], as: UTF8.self), radix: 16)
        })
        self.id = keyID
    }

    fileprivate init(stored: Data) throws {
        guard stored.count == 17, let id = stored.last else { throw VanMoofError.invalidKey }
        self.bytes = Data(stored.prefix(16))
        self.id = id
    }

    func authenticate(nonce: Data) throws -> Data {
        try validate(nonce)
        let block = nonce + Data(repeating: 0, count: 16 - nonce.count)
        return try crypt(block, operation: kCCEncrypt) + Data([0, 0, 0, id])
    }

    func seal(_ payload: Data, nonce: Data) throws -> Data {
        try validate(nonce)
        let message = nonce + payload
        return try crypt(message + Data(repeating: 0, count: 16 - message.count % 16), operation: kCCEncrypt)
    }

    func open(_ data: Data) throws -> Data { try crypt(data, operation: kCCDecrypt) }

    private func validate(_ nonce: Data) throws {
        guard (1...16).contains(nonce.count) else { throw VanMoofError.invalidResponse }
    }

    // The bike protocol uses AES-128/ECB, with its own nonce and padding.
    private func crypt(_ input: Data, operation: Int) throws -> Data {
        guard !input.isEmpty, input.count.isMultiple(of: 16), bytes.count == 16 else { throw VanMoofError.invalidResponse }
        let length = input.count
        var output = Data(count: length)
        var written = 0
        let result = bytes.withUnsafeBytes { key in
            input.withUnsafeBytes { source in
                output.withUnsafeMutableBytes { destination in
                    CCCrypt(CCOperation(operation), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode),
                            key.baseAddress, key.count, nil, source.baseAddress, source.count,
                            destination.baseAddress, destination.count, &written)
                }
            }
        }
        guard result == kCCSuccess, written == length else { throw VanMoofError.invalidResponse }
        return output
    }
}

enum VanMoofKeychain {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "io.github.larsboes.sjel.vanmoof",
         kSecAttrAccount as String: "sx3-owner"]
    }

    static func load() throws -> VanMoofOwnerKey? {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query.merging([kSecReturnData as String: true]) { _, value in value } as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw VanMoofError.keychain(status) }
        guard let bytes = result as? Data else { throw VanMoofError.invalidKey }
        return try VanMoofOwnerKey(stored: bytes)
    }

    static func save(_ key: VanMoofOwnerKey) throws {
        let bytes = key.bytes + Data([key.id])
        let attributes = [kSecValueData as String: bytes,
                          kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly] as [String: Any]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(attributes) { _, value in value } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw VanMoofError.keychain(status) }
    }

    static func forget() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw VanMoofError.keychain(status) }
    }
}

enum VanMoofShiftMode: UInt8, CaseIterable {
    case automatic = 0, manual = 1
    var title: String { self == .manual ? "Manual" : "Automatic" }
}

enum VanMoofAssistProfile: UInt8, CaseIterable {
    case europe = 0, unitedStates = 1, japan = 2

    var title: String {
        switch self {
        case .europe: "EU · 25 km/h"
        case .unitedStates: "US · 32 km/h"
        case .japan: "Japan · 24 km/h"
        }
    }

    var payload: Data { Data([rawValue, 1]) }
}

struct VanMoofAssistReading: Equatable {
    let active: VanMoofAssistProfile?
    let locked: Bool

    init?(_ bytes: Data) {
        guard let mode = bytes.first, let lock = bytes.dropFirst().first, lock <= 2 else { return nil }
        active = VanMoofAssistProfile(rawValue: mode)
        // Recognize legacy readbacks so an unlocked bike can return to a factory profile.
        // They are deliberately absent from VanMoofAssistProfile, so they cannot be written.
        guard active != nil || mode == 3 || mode == 255 else { return nil }
        locked = lock == 2
    }
}

enum VanMoofBell: UInt8, CaseIterable {
    case sonar = 0x0a, bell = 0x16, party = 0x17, custom = 0x18
    static let factoryDefault = Self.bell

    var title: String {
        switch self {
        case .sonar: "Sonar"
        case .bell: "Bell"
        case .party: "Party"
        case .custom: "Foghorn / Ping / Custom"
        }
    }

    var payload: Data { Data([rawValue, 1]) }
}

struct VanMoofBellClip: Sendable {
    static let sampleRate: UInt32 = 16_000
    static let maxSeconds = 5

    let wave: Data
    let container: Data

    init(pcm: Data) throws {
        guard !pcm.isEmpty, pcm.count.isMultiple(of: 2), pcm.count <= Int(Self.sampleRate) * 2 * Self.maxSeconds else {
            throw VanMoofError.clipLength
        }
        let length = UInt32(pcm.count)
        var wave = Data("RIFF".utf8)
        wave.append(Self.encoded((36 + length).littleEndian))
        wave.append(Data("WAVEfmt ".utf8))
        wave.append(Self.encoded(UInt32(16).littleEndian)) // PCM header length
        wave.append(Self.encoded(UInt16(1).littleEndian)) // PCM format
        wave.append(Self.encoded(UInt16(1).littleEndian)) // mono
        wave.append(Self.encoded(Self.sampleRate.littleEndian))
        wave.append(Self.encoded((Self.sampleRate * 2).littleEndian))
        wave.append(Self.encoded(UInt16(2).littleEndian)) // block align
        wave.append(Self.encoded(UInt16(16).littleEndian))
        wave.append(Data("data".utf8))
        wave.append(Self.encoded(length.littleEndian))
        wave.append(pcm)
        self.wave = wave

        // VM_SOUND prefix for the Foghorn/Ping slot, as documented by Mooovy.
        var header = Data("VM_SOUND".utf8)
        header.append(contentsOf: [0xff, 0xff, 0xff, 0xff, 1, 0x58, 0x58, 0x58, 0x58, 0, 0x58, 0x58, 0x58, 0x58, 0x58, 0x58])
        header.append(Self.encoded(UInt32(wave.count).littleEndian))
        self.container = header + wave
    }

    var metadata: Data {
        let crc = container.withUnsafeBytes { crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, UInt32($0.count)) }
        // 0x19 is the only transfer type this app can send (custom bell, not firmware).
        return Data([0x19]) + Self.encoded(UInt32(container.count).bigEndian) + Self.encoded(UInt32(crc).bigEndian)
    }

    private static func encoded<T: FixedWidthInteger>(_ value: T) -> Data {
        withUnsafeBytes(of: value) { Data($0) }
    }
}
