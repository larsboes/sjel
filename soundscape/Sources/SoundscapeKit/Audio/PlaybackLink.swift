import Foundation
import Observation

/// Frame one bounded JSON message. NSUserActivity may split it across several stream events.
struct TransferFrame {
    private static let limit = 16_384
    private var bytes = Data()

    static func encode(_ transfer: SessionTransfer) throws -> Data {
        var data = try JSONEncoder().encode(transfer)
        guard data.count < limit else { throw CocoaError(.coderInvalidValue) }
        data.append(10)
        return data
    }

    mutating func receive(_ chunk: Data) throws -> SessionTransfer? {
        guard bytes.count + chunk.count <= Self.limit else { throw CocoaError(.coderInvalidValue) }
        bytes.append(chunk)
        guard bytes.contains(10) else { return nil }
        guard bytes.last == 10 else { throw CocoaError(.coderReadCorrupt) }
        return try JSONDecoder().decode(SessionTransfer.self, from: bytes)
    }
}

/// Foundation delivers unopened streams on its callback thread. Only the main run loop uses them.
struct UnopenedStreams: @unchecked Sendable {
    let input: InputStream
    let output: OutputStream
}

@MainActor @Observable
public final class PlaybackLink: NSObject, NSUserActivityDelegate, @preconcurrency StreamDelegate {
    private static let marker = "sjel.moveMusic.v1"
    private var activity: NSUserActivity?
    private var channel: UnopenedStreams?
    private var frame = TransferFrame()
    private var outbound = Data()
    @ObservationIgnored private var timeout: Task<Void, Never>?
    private var sending: Task<Void, Never>?
    private var eligible: (() -> Bool)?
    private weak var player: SoundscapePlayer?
    private static let claim: UInt8 = 1
    private static let received: UInt8 = 6
    private var claimed = false
    private var resumed = false
    public private(set) var needsConfirmation = false
    private var source = false
    public private(set) var message: String?
    public var offered: Bool { activity != nil }

    public static func isMove(_ activity: NSUserActivity) -> Bool {
        activity.userInfo?[marker] as? String == "1"
    }

    package func offer(type: String, player: SoundscapePlayer, eligible: @escaping () -> Bool) {
        cancel()
        guard eligible(), player.isPlaying, player.canTransfer else { return }
        configure(source: true, player: player, eligible: eligible)
        let offer = NSUserActivity(activityType: type)
        offer.title = "Move Soundscape to iPhone"
        offer.userInfo = [Self.marker: "1"]
        offer.requiredUserInfoKeys = [Self.marker]
        offer.isEligibleForHandoff = true
        offer.isEligibleForSearch = false
        offer.isEligibleForPublicIndexing = false
        offer.supportsContinuationStreams = true
        offer.delegate = self
        activity = offer
        offer.becomeCurrent()
        expire()
    }

    public nonisolated func userActivity(_ userActivity: NSUserActivity, didReceive inputStream: InputStream,
                                         outputStream: OutputStream) {
        let streams = UnopenedStreams(input: inputStream, output: outputStream)
        let id = ObjectIdentifier(userActivity)
        Task { @MainActor [weak self] in
            guard let self, self.activity.map(ObjectIdentifier.init) == id, self.channel == nil, self.source,
                  self.eligible?() == true, let player = self.player, player.isPlaying, player.canTransfer else {
                streams.input.close()
                streams.output.close()
                return
            }
            self.open(streams)
        }
    }

    /// Request the live source. No resumable audio state is present in the advertised activity.
    public func request(_ activity: NSUserActivity, player: SoundscapePlayer,
                        eligible: @escaping () -> Bool) {
        guard Self.isMove(activity), self.activity == nil else { return }
        guard eligible(), player.canReceivePlayback else {
            message = "Finish your current session or alarm before moving music."
            return
        }
        configure(source: false, player: player, eligible: eligible)
        self.activity = activity
        let id = ObjectIdentifier(activity)
        expire()
        activity.getContinuationStreams { [weak self] input, output, _ in
            let streams = input.flatMap { i in output.map { UnopenedStreams(input: i, output: $0) } }
            Task { @MainActor in
                guard let self, self.activity.map(ObjectIdentifier.init) == id else {
                    streams?.input.close()
                    streams?.output.close()
                    return
                }
                guard let streams else { self.fail(); return }
                self.open(streams)
            }
        }
    }

    func configure(source: Bool, player: SoundscapePlayer, eligible: @escaping () -> Bool) {
        self.source = source
        self.player = player
        self.eligible = eligible
    }

    func open(_ streams: UnopenedStreams) {
        channel = streams
        needsConfirmation = !source
        for stream in [streams.input as Stream, streams.output] {
            stream.delegate = self
            stream.schedule(in: .main, forMode: .common)
            stream.open()
        }
    }

    public func stream(_ stream: Stream, handle eventCode: Stream.Event) {
        guard let channel, stream === channel.input || stream === channel.output else { return }
        switch eventCode {
        case .hasSpaceAvailable:
            flush()
        case .hasBytesAvailable:
            var bytes = [UInt8](repeating: 0, count: 4096)
            let count = channel.input.read(&bytes, maxLength: bytes.count)
            guard count > 0 else { fail(); return }
            if source {
                if bytes[0] == Self.received, sending != nil, outbound.isEmpty {
                    cancel()
                    message = "Playing on iPhone. This Mac is paused."
                    return
                }
                guard bytes[0] == Self.claim, sending == nil else { fail(); return }
                guard eligible?() == true, let player, let transfer = player.surrenderPlayback() else {
                    fail()
                    return
                }
                sending = Task { [weak self] in
                    // Let the source finish its fade before the receiver can start.
                    try? await Task.sleep(for: .milliseconds(260))
                    guard let self, !Task.isCancelled else { return }
                    guard self.eligible?() == true, player.canTransfer, !player.isPlaying,
                          player.mode == transfer.mode, let payload = try? TransferFrame.encode(transfer)
                    else { self.fail(); return }
                    self.outbound = payload
                    self.flush()
                }
            } else {
                do {
                    if let transfer = try frame.receive(Data(bytes.prefix(count))) {
                        guard claimed, eligible?() == true,
                              player?.receivePlayback(transfer) == true else { fail(); return }
                        claimed = false
                        resumed = true
                        outbound = Data([Self.received])
                        flush()
                    }
                } catch { fail() }
            }
        case .endEncountered, .errorOccurred: fail()
        default: break
        }
    }

    private func flush() {
        guard let output = channel?.output, !outbound.isEmpty, output.hasSpaceAvailable else { return }
        if source && (player?.isPlaying != false || player?.canTransfer != true || eligible?() != true) {
            fail()
            return
        }
        // Keep both streams open until the sender reads the acknowledgement.
        let count = outbound.withUnsafeBytes { bytes in
            output.write(bytes.bindMemory(to: UInt8.self).baseAddress!, maxLength: bytes.count)
        }
        guard count > 0 else { fail(); return }
        outbound.removeFirst(count)
    }

    public func accept() {
        guard needsConfirmation, eligible?() == true, player?.canReceivePlayback == true else {
            fail()
            return
        }
        needsConfirmation = false
        claimed = true
        outbound = Data([Self.claim])
        flush()
    }

    private func expire() {
        timeout?.cancel()
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(SessionTransfer.lifetime))
            if !Task.isCancelled { self?.fail() }
        }
    }

    private func disconnect() {
        timeout?.cancel()
        sending?.cancel()
        sending = nil
        if let channel {
            self.channel = nil
            for stream in [channel.input as Stream, channel.output] {
                stream.delegate = nil
                stream.remove(from: .main, forMode: .common)
                stream.close()
            }
        }
        if source { activity?.invalidate() }
        activity = nil
        frame = TransferFrame()
        outbound = Data()
    }

    public func cancel() {
        disconnect()
        player = nil
        eligible = nil
        claimed = false
        needsConfirmation = false
        resumed = false
        message = nil
    }

    private func fail() {
        let playingHere = resumed
        cancel()
        guard !playingHere else { return }
        message = "Could not move this session. Check playback on the Mac and try again."
    }
}
