import AVFoundation
import XCTest
@testable import Sjel

final class VanMoofTests: XCTestCase {
    func testOwnerAuthenticationMatchesPublicAESVector() throws {
        // FIPS 197 AES-128 example, not a bike key.
        let key = try VanMoofOwnerKey(hex: "000102030405060708090A0B0C0D0E0F", id: "7")
        let input = Data([0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88, 0x99, 0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff])
        let encrypted = Data([0x69, 0xc4, 0xe0, 0xd8, 0x6a, 0x7b, 0x04, 0x30, 0xd8, 0xcd, 0xb7, 0x80, 0x70, 0xb4, 0xc5, 0x5a])
        XCTAssertEqual(try key.authenticate(nonce: input), encrypted + Data([0, 0, 0, 7]))
        XCTAssertEqual(try key.open(encrypted), input)

        let nonce = input.prefix(4)
        let sealed = try key.seal(Data([1]), nonce: nonce)
        XCTAssertEqual(try key.open(sealed), nonce + Data([1]) + Data(repeating: 0, count: 11))
        XCTAssertEqual(try key.seal(Data([1]), nonce: input.prefix(15)).count, 32)
        XCTAssertThrowsError(try key.authenticate(nonce: Data()))
        XCTAssertThrowsError(try key.open(Data([0])))
    }

    func testRejectsMalformedKeysAndIDs() {
        let sample = "000102030405060708090a0b0c0d0e0f"
        for badKey in ["", String(sample.dropLast()), String(sample.dropLast()) + "x", "＋" + sample] {
            XCTAssertThrowsError(try VanMoofOwnerKey(hex: badKey, id: "7"))
        }
        for badID in ["", "-1", "256", "1.0"] {
            XCTAssertThrowsError(try VanMoofOwnerKey(hex: sample, id: badID))
        }
    }

    func testFactoryRegionsAndShiftingUseExpectedBytes() {
        XCTAssertEqual(VanMoofAssistProfile.allCases.map(\.payload), [Data([0, 1]), Data([1, 1]), Data([2, 1])])
        XCTAssertNil(VanMoofAssistProfile(rawValue: 3))
        XCTAssertNil(VanMoofAssistProfile(rawValue: 255))
        XCTAssertEqual(VanMoofShiftMode.allCases.map(\.rawValue), [0, 1])
        XCTAssertEqual(VanMoofBell.factoryDefault.payload, Data([0x16, 1]))
        XCTAssertEqual(VanMoofBell.custom.payload, Data([0x18, 1]))
    }

    func testAssistReadingRecognizesActiveProfileLockAndLegacyModes() throws {
        let stock = try XCTUnwrap(VanMoofAssistReading(Data([1, 0])))
        XCTAssertEqual(stock.active, .unitedStates)
        XCTAssertFalse(stock.locked)
        XCTAssertEqual(VanMoofAssistReading(Data([0, 2]))?.locked, true)
        for legacy: UInt8 in [3, 255] {
            let reading = try XCTUnwrap(VanMoofAssistReading(Data([legacy, 1])))
            XCTAssertNil(reading.active)
            XCTAssertFalse(reading.locked)
        }
        XCTAssertNil(VanMoofAssistReading(Data([1])))
        XCTAssertNil(VanMoofAssistReading(Data([1, 3])))
        XCTAssertNil(VanMoofAssistReading(Data([7, 0])))
    }

    func testBellContainerAndTransferHeader() throws {
        let pcm = Data([0, 0, 0xff, 0x7f, 0, 0x80])
        let clip = try VanMoofBellClip(pcm: pcm)
        XCTAssertEqual(clip.wave.count, 50)
        XCTAssertEqual(clip.wave.prefix(12), Data([0x52, 0x49, 0x46, 0x46, 42, 0, 0, 0, 0x57, 0x41, 0x56, 0x45]))
        XCTAssertEqual(clip.wave.suffix(pcm.count), pcm)
        XCTAssertEqual(clip.container.prefix(8), Data("VM_SOUND".utf8))
        XCTAssertEqual(clip.container[24..<28], Data([50, 0, 0, 0]))
        XCTAssertEqual(clip.container.dropFirst(28), clip.wave)
        XCTAssertEqual(clip.metadata, Data([0x19, 0, 0, 0, 78, 0x04, 0x99, 0xa1, 0x60]))
        XCTAssertThrowsError(try VanMoofBellClip(pcm: Data([1])))
        XCTAssertThrowsError(try VanMoofBellClip(pcm: Data(count: 160_002)))
    }

    func testAudioFileConvertsStereo48kToMono16k() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("wav")
        defer { try? FileManager.default.removeItem(at: url) }
        try writeStereoWave(to: url)

        let prepared = try VanMoofBellClip.prepare(url: url)
        XCTAssertEqual(prepared.wave[22..<24], Data([1, 0]))
        XCTAssertEqual(prepared.wave[24..<28], Data([0x80, 0x3e, 0, 0]))
        XCTAssertEqual(prepared.wave[34..<36], Data([16, 0]))
        let samples = prepared.wave.dropFirst(44)
        XCTAssertEqual(samples.count, 3_200) // 0.1 seconds of mono PCM16.
        XCTAssertTrue(samples.contains { $0 != 0 })
    }

    func testAudioFileAtDurationLimitConvertsButLongerFileIsRejected() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }

        let atLimit = folder.appendingPathComponent("five-seconds.wav")
        try writeStereoWave(to: atLimit, frames: 240_000)
        XCTAssertEqual(try VanMoofBellClip.prepare(url: atLimit).wave.count, 160_044)

        let overLimit = folder.appendingPathComponent("too-long.wav")
        try writeStereoWave(to: overLimit, frames: 240_001)
        XCTAssertThrowsError(try VanMoofBellClip.prepare(url: overLimit)) { error in
            XCTAssertEqual(error.localizedDescription, VanMoofError.clipLength.localizedDescription)
        }
    }

    private func writeStereoWave(to url: URL, frames: AVAudioFrameCount = 4_800) throws {
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16
        ])
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames))
        buffer.frameLength = frames
        let channels = try XCTUnwrap(buffer.floatChannelData)
        for index in 0..<Int(frames) {
            channels[0][index] = Float(sin(Double(index) * 0.05)) * 0.25
            channels[1][index] = channels[0][index]
        }
        try file.write(from: buffer)
    }
}
