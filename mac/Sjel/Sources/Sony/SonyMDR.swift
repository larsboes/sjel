import Foundation

enum SonyANCMode: String, CaseIterable, Identifiable, Sendable {
    case noiseCancelling = "Noise Cancelling"
    case ambient = "Ambient Sound"
    case off = "Off"

    var id: String { rawValue }
}

/// Sony MDR v1, combined noise cancelling and ambient sound (NC/ASM type 02).
struct SonyNoiseSettings: Equatable, Sendable {
    let mode: SonyANCMode
    let level: Int
    let voice: Bool

    init(mode: SonyANCMode, level: Int, voice: Bool) {
        self.mode = mode
        self.level = mode == .ambient ? min(20, max(1, level)) : 0
        self.voice = voice
    }

    init?(report p: [UInt8]) {
        guard p.count == 8, p[0] == 0x67 || p[0] == 0x69, p[1] == 2,
              p[2] <= 1, p[4] <= 2, p[6] <= 1, p[7] <= 20 else { return nil }
        // Single (wind reduction) and dual both belong to the ANC family.
        mode = p[2] == 0 ? .off : (p[4] == 0 ? .ambient : .noiseCancelling)
        level = Int(p[7])
        voice = p[6] == 1
    }

    var command: [UInt8] {
        [0x68, 0x02, mode == .off ? 0 : 0x11, 1, mode == .noiseCancelling ? 2 : 0,
         1, voice ? 1 : 0, UInt8(level)]
    }

    var description: String {
        mode == .ambient ? "Ambient Sound \(level)\(voice ? " · Voice" : "")" : mode.rawValue
    }
}

struct SonyMDRCodec {
    static let serviceUUID = UUID(uuidString: "96CC203E-5068-46AD-B32D-E316F5E069BA")!
    static let dataTypeMDR: UInt8 = 0x0C
    static let dataTypeAck: UInt8 = 0x01
    private static let start: UInt8 = 0x3E
    private static let end: UInt8 = 0x3C
    private static let escape: UInt8 = 0x3D

    struct Frame: Equatable {
        let type: UInt8
        let sequence: UInt8
        let payload: [UInt8]
    }

    static func encodeFrame(dataType: UInt8, sequence: UInt8, payload: [UInt8]) -> Data {
        var body = [dataType, sequence & 1]
        withUnsafeBytes(of: UInt32(payload.count).bigEndian) { body.append(contentsOf: $0) }
        body += payload
        body.append(body.reduce(0, &+))
        var frame = Data([start])
        for byte in body {
            if (end...start).contains(byte) {
                frame.append(escape)
                frame.append(byte & 0xEF)
            } else {
                frame.append(byte)
            }
        }
        frame.append(end)
        return frame
    }

    static func ackFrame(sequence: UInt8) -> Data {
        encodeFrame(dataType: dataTypeAck, sequence: sequence ^ 1, payload: [])
    }

    // RFCOMM can split a frame anywhere or deliver several in one callback.
    private var body: [UInt8] = []
    private var collecting = false
    private var escaped = false

    mutating func receive(_ data: Data) -> [Frame] {
        var frames: [Frame] = []
        for byte in data {
            if byte == Self.start {
                body.removeAll(keepingCapacity: true)
                collecting = true
                escaped = false
            } else if collecting {
                if byte == Self.end {
                    if !escaped, let frame = decode() { frames.append(frame) }
                    collecting = false
                } else if body.count >= 4096 {
                    collecting = false
                } else if escaped {
                    guard (0x2C...0x2E).contains(byte) else { collecting = false; continue }
                    body.append(byte | 0x10)
                    escaped = false
                } else if byte == Self.escape {
                    escaped = true
                } else {
                    body.append(byte)
                }
            }
        }
        return frames
    }

    private func decode() -> Frame? {
        guard body.count >= 7, body[1] <= 1,
              body[2..<6].reduce(0, { ($0 << 8) | Int($1) }) == body.count - 7,
              body.dropLast().reduce(0, &+) == body.last else { return nil }
        return Frame(type: body[0], sequence: body[1], payload: Array(body.dropFirst(6).dropLast()))
    }
}

/// Keep one command in flight. A SET acknowledgement permits a GET, not a success message.
struct SonyMDRSession {
    private enum Phase { case handshake, reading, ready, writing }
    private var phase = Phase.handshake
    private var sequence: UInt8 = 0
    private static let getNoise: [UInt8] = [0x66, 0x02]

    enum Action: Equatable {
        case send(Data)
        case report(SonyNoiseSettings)
    }

    var handshake: Data { packet([0, 0]) }

    private func packet(_ payload: [UInt8]) -> Data {
        SonyMDRCodec.encodeFrame(dataType: SonyMDRCodec.dataTypeMDR, sequence: sequence, payload: payload)
    }

    mutating func set(_ settings: SonyNoiseSettings) -> Data? {
        guard phase == .ready else { return nil }
        phase = .writing
        return packet(settings.command)
    }

    mutating func receive(_ frame: SonyMDRCodec.Frame) -> [Action] {
        let payload = frame.payload
        if frame.type == SonyMDRCodec.dataTypeAck {
            guard payload.isEmpty, frame.sequence == sequence ^ 1 else { return [] }
            sequence = frame.sequence
            guard phase == .writing else { return [] }
            phase = .reading
            return [.send(packet(Self.getNoise))]
        }
        var actions: [Action] = [.send(SonyMDRCodec.ackFrame(sequence: frame.sequence))]
        guard frame.type == SonyMDRCodec.dataTypeMDR else { return actions }
        if phase == .handshake, payload.count == 4, payload.starts(with: [1, 0]) {
            phase = .reading
            actions.append(.send(packet(Self.getNoise)))
        } else if let settings = SonyNoiseSettings(report: payload),
                  (phase == .reading && payload[0] == 0x67) || (phase == .ready && payload[0] == 0x69) {
            phase = .ready
            actions.append(.report(settings))
        }
        return actions
    }
}
