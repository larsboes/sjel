import CoreAudio
import Foundation
import SwiftUI
import Testing
@testable import Sjel

/// Invented devices and log lines. No test reads or changes the audio of this Mac.
@MainActor
struct HeadphoneSoundTests {
    private static let builtIn = AudioDevice(id: 1, uid: "BuiltIn", name: "Sample Mac Microphone", transport: kAudioDeviceTransportTypeBuiltIn, hasInput: true)
    private static let usb = AudioDevice(id: 2, uid: "USB", name: "Sample USB Microphone", transport: kAudioDeviceTransportTypeUSB, hasInput: true)
    private static let output = AudioDevice(id: 10, uid: "AA:output", name: "Sample Headphones", transport: kAudioDeviceTransportTypeBluetooth,
                                            hasOutput: true, rate: 44_100)
    private static let headset = AudioDevice(id: 11, uid: "AA:input", name: "Sample Headphones", transport: kAudioDeviceTransportTypeBluetooth,
                                             hasInput: true, rate: 16_000)
    private static let before = AudioSnapshot(devices: [builtIn, usb], defaultInput: 1)
    private static let start = Date(timeIntervalSince1970: 1_000)

    private static func connected(_ input: AudioObjectID) -> AudioSnapshot {
        AudioSnapshot(devices: [builtIn, usb, output, headset], defaultInput: input, defaultOutput: 10)
    }

    @Test static func aNewHeadsetDoesNotTakeTheMicrophone() {
        var micGuard = MicGuard()
        let change1 = micGuard.update(before, enabled: true, at: start)
        #expect(change1 == nil)
        let change2 = micGuard.update(connected(11), enabled: true, at: start + 1)
        #expect(change2 == 1)
        let change3 = micGuard.update(connected(1), enabled: true, at: start + 1)
        #expect(change3 == nil)
        // The owner picks the headset after the connection settled.
        let change4 = micGuard.update(connected(11), enabled: true, at: start + 60)
        #expect(change4 == nil)
        #expect(!micGuard.isContested)
        // The next connection counts again.
        let change5 = micGuard.update(before, enabled: true, at: start + 70)
        #expect(change5 == nil)
        let change6 = micGuard.update(connected(11), enabled: true, at: start + 71)
        #expect(change6 == 1)
    }

    @Test static func theMicrophoneInUseComesBackElseTheBuiltInOne() {
        var micGuard = MicGuard()
        var usbFirst = before
        usbFirst.defaultInput = 2
        _ = micGuard.update(usbFirst, enabled: true, at: start)
        let change7 = micGuard.update(connected(11), enabled: true, at: start)
        #expect(change7 == 2)
        var unplugged = connected(11)
        unplugged.devices.removeAll { $0.id == 2 }
        let change8 = micGuard.update(unplugged, enabled: true, at: start)
        #expect(change8 == 1)
        unplugged.devices.removeAll { $0.id == 1 }
        let change9 = micGuard.update(unplugged, enabled: true, at: start)
        #expect(change9 == nil)
    }

    @Test static func theGuardLeavesAChoiceFromBeforeTheStartAndCanBeOff() {
        var early = MicGuard()
        let change10 = early.update(connected(11), enabled: true, at: start)
        #expect(change10 == nil)
        var off = MicGuard()
        _ = off.update(before, enabled: false, at: start)
        let change11 = off.update(connected(11), enabled: false, at: start)
        #expect(change11 == nil)
    }

    @Test static func theGuardGivesUpAgainstAnotherApp() {
        var micGuard = MicGuard()
        _ = micGuard.update(before, enabled: true, at: start)
        for _ in 0..<MicGuard.limit {
            // macOS reports one change twice. It counts once.
            let change12 = micGuard.update(connected(11), enabled: true, at: start)
            #expect(change12 == 1)
            let change13 = micGuard.update(connected(11), enabled: true, at: start)
            #expect(change13 == 1)
            _ = micGuard.update(connected(1), enabled: true, at: start)
        }
        let change14 = micGuard.update(connected(11), enabled: true, at: start)
        #expect(change14 == nil)
        #expect(micGuard.isContested)
        _ = micGuard.update(connected(1), enabled: true, at: start)
        #expect(!micGuard.isContested)
    }

    @Test static func callModeComesFromTheHeadsetThatPlays() {
        var now = connected(1)
        #expect(!now.isCallMode)
        now.devices[3].isRunning = true
        now.recording = [11: ["Sample Chat"]]
        #expect(now.isCallMode)
        #expect(now.callApps == ["Sample Chat"])
        now.defaultOutput = 1
        #expect(now.headphones == nil)
        #expect(!now.isCallMode)
        // Some headsets share one clock: the output itself drops to the speech rate.
        now = connected(1)
        now.devices[2].rate = 16_000
        #expect(now.isCallMode)
        // The microphone of a second headset does not muffle this one.
        now = connected(1)
        now.devices[3] = AudioDevice(id: 12, uid: "BB:input", name: "Other", transport: kAudioDeviceTransportTypeBluetooth, hasInput: true, isRunning: true)
        #expect(!now.isCallMode)
    }

    @Test static func aHelperHasTheNameOfItsApp() {
        let helper = URL(filePath: "/Applications/Sample Chat.app/Contents/Frameworks/Sample Chat Helper (Renderer).app")
        #expect(CoreAudioReader.appName(helper) == "Sample Chat")
        #expect(CoreAudioReader.appName(URL(filePath: "/usr/bin/tool")) == nil)
    }

    private static func report(_ share: String, lost: Int = 0) -> String {
        "A2DP LinkQualityReport: Handle = 16 ReTx = \(share)% ( 48 / 149), NAK =    0, NoSync =   48, TxPwr =  6 dBm, RSSI =  -40, {50,75,90}th Noise = { -99, -98, -98} for 59 ch, TxFlush pkts =  \(lost), Tx2Flush pkts =   0, rate = 256 kbps"
    }

    @Test static func readsTheBluetoothLog() throws {
        var link = BluetoothLink()
        // The reader repeats its own filter first. It is not a report.
        let isReport = link.read("Filtering the log data using \"\(BluetoothLink.predicate)\"", device: "Sample Headphones")
        #expect(!isReport)
        #expect(link == BluetoothLink())
        link.read("A2DP configured at 44.1 KHz. Codec: SBC, something new", device: "Sample Headphones")
        #expect(link.codec == "SBC")
        #expect(link.kbps == nil)
        link.read("A2DP configured at 44.1 KHz. Codec: AAC-LC, VBR max: 256 kbps. 1 frames", device: "Sample Headphones")
        #expect(link.codec == "AAC-LC")
        #expect(link.kbps == 256)
        func entry(_ time: String, _ name: String, _ codec: String) -> String {
            "{Time: 2027-01-01 \(time), AoS 0, BtRt 128 Kbps, Codc \(codec), Freq ISM2.4, DvNm '\(name)', RtmR 36%, RSSI -40}"
        }
        link.read("GetControllerInfo: , AuLQ [\(entry("10:00:02.000", "Sample Headphones", "SBC")), \(entry("10:00:01.000", "Sample Headphones", "aptX")), \(entry("10:00:03.000", "Other", "LDAC"))], BlSt PoweredOn",
                  device: "Sample Headphones")
        #expect(link.codec == "SBC")
        #expect(link.kbps == 128)
        #expect(link.quality == nil)
        link.read(report(" 2.0"), device: "Sample Headphones")
        #expect(link.quality == .good)
        #expect(link.signal == -40)
        // Packets sent again arrive. Only a lost one is missing from the sound, and it counts for a minute.
        for _ in 0..<60 { link.read(report("40.5"), device: "Sample Headphones") }
        #expect(try #require(link.resent) == 40.5)
        #expect(link.quality == .good)
        link.read(report("40.5", lost: 3), device: "Sample Headphones")
        #expect(link.lost == 3)
        #expect(link.quality == .losing)
        for _ in 0..<60 { link.read(report("2.0"), device: "Sample Headphones") }
        #expect(link.quality == .good)
        // A new log format without the count says nothing about lost sound.
        link.forgetReports()
        link.read("A2DP LinkQualityReport: Handle = 16 ReTx = 40.5% ( 48 / 149), RSSI =  -40", device: "Sample Headphones")
        #expect(link.resent == 40.5)
        #expect(link.quality == nil)
        link.forgetReports()
        #expect(link.quality == nil)
        #expect(link.codec == "SBC")
    }

    @Test func theSwitchIsSavedAndActsAtOnce() throws {
        let suite = "HeadphoneSoundTests-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var chosen: [AudioObjectID] = []
        let sound = HeadphoneSound(watches: false, defaults: defaults) { chosen.append($0) }
        #expect(sound.keepsMicrophone)
        sound.keepsMicrophone = false
        #expect(!HeadphoneSound(watches: false, defaults: defaults) { _ in }.keepsMicrophone)
        sound.update(Self.before)
        sound.update(Self.connected(11))
        #expect(chosen.isEmpty)
        sound.keepsMicrophone = true
        #expect(chosen == [1])
    }

    @Test func drawsEachState() throws {
        let suite = "HeadphoneSoundTests-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func sound(_ snapshots: [AudioSnapshot]) -> HeadphoneSound {
            let sound = HeadphoneSound(watches: false, defaults: defaults) { _ in }
            for one in snapshots { sound.update(one) }
            return sound
        }
        var call = Self.connected(11)
        call.devices[3].isRunning = true
        call.recording = [11: ["Sample Chat"]]
        let music = sound([Self.connected(1)])
        _ = music.read("A2DP configured at 44.1 KHz. Codec: AAC-LC, VBR max: 256 kbps.", device: "Sample Headphones")
        _ = music.read(Self.report("40.5"), device: "Sample Headphones")
        let losing = sound([Self.connected(1)])
        _ = losing.read(Self.report("40.5", lost: 3), device: "Sample Headphones")
        let fight = sound([Self.before] + Array(repeating: [Self.connected(11), Self.connected(1)], count: MicGuard.limit).flatMap(\.self) + [Self.connected(11)])
        #expect(fight.isContested)
        for (name, state) in [("music", music), ("losing", losing), ("call", sound([call])), ("fight", fight), ("none", sound([Self.before]))] {
            for scheme in [ColorScheme.light, .dark] {
                let image = try #require(TodaySnapshotTests.render(HeadphoneSoundCard(sound: state).padding(), width: 640, scheme: scheme))
                #expect(TodaySnapshotTests.colors(in: image) > 8, "\(name) is empty")
                try TodaySnapshotTests.save(image, as: "headphones-\(name)-\(scheme == .dark ? "dark" : "light")")
            }
        }
    }
}
