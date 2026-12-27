import Foundation
import IOKit
import Testing
@testable import Sjel

struct SonyHeadphonesTests {
    private static let anc = SonyNoiseSettings(mode: .noiseCancelling, level: 12, voice: false)
    private static let ambient = SonyNoiseSettings(mode: .ambient, level: 10, voice: false)
    private static let ack0 = Data([0x3E, 1, 0, 0, 0, 0, 0, 1, 0x3C])
    private static let ack1 = Data([0x3E, 1, 1, 0, 0, 0, 0, 2, 0x3C])
    private static let get = Data([0x3E, 12, 1, 0, 0, 0, 2, 0x66, 2, 0x77, 0x3C])
    private static let ancReply = Data([0x3E, 12, 0, 0, 0, 0, 8, 0x67, 2, 1, 2, 2, 1, 0, 0, 0x83, 0x3C])
    private static let ambientNotice = Data([0x3E, 12, 1, 0, 0, 0, 8, 0x69, 2, 1, 2, 0, 1, 0, 10, 0x8E, 0x3C])

    @Test static func asyncPacketsLiveUntilTheirOwnCompletionOrChannelTeardown() throws {
        weak var first: NSMutableData?
        try autoreleasepool {
            let channel = NSObject()
            var pending: [UnsafeMutableRawPointer] = []
            for packet in [ack0, get] {
                let result = SonyWrites.send(packet, on: channel) { bytes, length in
                    pending.append(bytes)
                    #expect(Int(length) == packet.count)
                    return kIOReturnSuccess
                }
                try #require(result == kIOReturnSuccess)
            }
            try #require(pending.count == 2)
            SonyWrites.complete(on: channel, bytes: pending[1])
            #expect(objc_getAssociatedObject(channel, pending[1]) == nil)
            first = objc_getAssociatedObject(channel, pending[0]) as? NSMutableData
            #expect(first?.isEqual(to: ack0) == true)
        }
        #expect(first == nil)
    }

    @Test static func rejectedPacketDoesNotWaitForACallback() throws {
        let channel = NSObject()
        var key: UnsafeMutableRawPointer?
        let result = SonyWrites.send(ack0, on: channel) { bytes, _ in
            key = bytes
            return kIOReturnError
        }
        #expect(result == kIOReturnError)
        let rejected = try #require(key)
        #expect(objc_getAssociatedObject(channel, rejected) == nil)
    }

    @Test static func xm4Commands() {
        #expect(SonyMDRCodec.serviceUUID.uuidString == "96CC203E-5068-46AD-B32D-E316F5E069BA")
        #expect(anc.command == [0x68, 2, 0x11, 1, 2, 1, 0, 0])
        #expect(SonyNoiseSettings(mode: .off, level: 10, voice: false).command == [0x68, 2, 0, 1, 0, 1, 0, 0])
        #expect(SonyNoiseSettings(mode: .ambient, level: 30, voice: true).command == [0x68, 2, 0x11, 1, 0, 1, 1, 20])
        #expect(SonyNoiseSettings(mode: .ambient, level: 0, voice: false).level == 1)
        #expect(SonyMDRCodec.encodeFrame(dataType: 12, sequence: 0, payload: anc.command)
            == Data([0x3E, 12, 0, 0, 0, 0, 8, 0x68, 2, 0x11, 1, 2, 1, 0, 0, 0x93, 0x3C]))
    }

    @Test static func xm4Exchange() {
        // Replay the headset capture. Neither an open channel nor an ACK confirms a mode.
        var session = SonyMDRSession()
        var codec = SonyMDRCodec()
        func receive(_ data: Data) -> [SonyMDRSession.Action] {
            codec.receive(data).flatMap { session.receive($0) }
        }
        #expect(session.handshake == Data([0x3E, 12, 0, 0, 0, 0, 2, 0, 0, 14, 0x3C]))
        #expect(session.set(anc) == nil)
        let info = Data([0x3E, 12, 1, 0, 0, 0, 4, 1, 0, 0x70, 0, 0x82, 0x3C])
        #expect(receive(ack1 + info) == [.send(ack0), .send(get)])
        #expect(receive(ack0 + ancReply) == [.send(ack1), .report(anc)])
        #expect(session.set(ambient) == Data([0x3E, 12, 0, 0, 0, 0, 8, 0x68, 2, 0x11, 1, 0, 1, 0, 10, 0x9B, 0x3C]))
        #expect(session.set(anc) == nil)
        #expect(receive(ack0).isEmpty)
        #expect(receive(ack1 + ambientNotice) == [.send(get), .send(ack0)])
        #expect(session.set(anc) == nil)
        // A contradictory GET wins over the requested mode and intermediate notification.
        #expect(receive(ack0 + ancReply) == [.send(ack1), .report(anc)])
        #expect(receive(ambientNotice) == [.send(ack0), .report(ambient)])
    }

    @Test static func streamFraming() {
        var codec = SonyMDRCodec()
        let payload: [UInt8] = [0x3C, 0x3D, 0x3E]
        let frame = SonyMDRCodec.encodeFrame(dataType: 12, sequence: 0, payload: payload)
        #expect(frame == Data([0x3E, 12, 0, 0, 0, 0, 3, 0x3D, 0x2C, 0x3D, 0x2D, 0x3D, 0x2E, 0xC6, 0x3C]))
        #expect(frame.flatMap { codec.receive(Data([$0])) } == [.init(type: 12, sequence: 0, payload: payload)])
        let escapedChecksum = SonyMDRCodec.encodeFrame(dataType: 12, sequence: 0, payload: [0x30])
        #expect(escapedChecksum.suffix(3) == Data([0x3D, 0x2D, 0x3C]))
        var corrupt = ancReply
        corrupt[15] ^= 1
        let badLength = Data([0x3E, 1, 0, 0, 0, 0, 1, 2, 0x3C])
        #expect(codec.receive(corrupt + badLength + ack0) == [.init(type: 1, sequence: 0, payload: [])])
        #expect(SonyNoiseSettings(report: [0x67, 2]) == nil)
        #expect(SonyNoiseSettings(report: [0x67, 0x17, 1, 2, 0, 1, 0, 10]) == nil)
    }
}
