import AVFoundation
import SjelKit
import SwiftUI

protocol ComparisonItem: Sendable {
    var id: String { get }
    var kind: Shot.Kind { get }
    var preview: CGImage? { get }
    var primaryFace: CGRect? { get }
    var blink: Bool { get }
    var isLensSmudged: Bool { get }
    func metadata(allowDownload: Bool) async -> ComparisonMetadata
    func fullImage(allowDownload: Bool) async -> CGImage?
    @MainActor func motion(allowDownload: Bool) async -> ReviewMotion?
}

extension Shot: ComparisonItem {
    var primaryFace: CGRect? { signal?.primaryFaceRect }
    var blink: Bool { (signal?.closedEyesCount ?? 0) > 0 }

    func metadata(allowDownload: Bool) async -> ComparisonMetadata {
        await comparisonMetadata(shot: self, allowDownload: allowDownload)
    }

    func fullImage(allowDownload: Bool) async -> CGImage? {
        await comparisonImage(id: id, allowDownload: allowDownload, fullSize: true)
    }

    @MainActor func motion(allowDownload: Bool) async -> ReviewMotion? {
        await ReviewMotion.load(self, allowDownload: allowDownload)
    }
}

/// The host owns navigation and decisions. Both sources use the same media, transport and facts.
struct ComparisonSurface<Item: ComparisonItem, Header: View, Footer: View>: View {
    let items: [Item]
    let previews: ComparisonPreviews
    let allowDownload: Bool
    @Binding var zoom: ComparisonZoom
    var rotations: [String: Int] = [:]
    @ViewBuilder let header: (Item, Bool) -> Header
    @ViewBuilder let footer: (Item, Bool) -> Footer

    @State private var metadata: [String: ComparisonMetadata] = [:]
    @State private var playback: ComparisonPlayback?
    @State private var playingIDs: [String] = []
    @State private var unavailable = false
    @State private var fallback: [String: AVPlayer] = [:]

    private var videoIDs: [String] {
        items.count == 2 && items.allSatisfy { $0.kind == .video } ? items.map(\.id) : []
    }

    var body: some View {
        VStack {
            HStack(spacing: SjelSpacing.m) {
                ForEach(items, id: \.id) { item in
                    let lead = item.id == items.first?.id
                    let other = items.first { $0.id != item.id }
                    SjelCard(spacing: SjelSpacing.s, padding: SjelSpacing.s) {
                        header(item, lead)
                        preview(item, lead: lead)
                        ComparisonMetadataView(metadata: metadata[item.id], other: other.flatMap { metadata[$0.id] })
                            .task {
                                let facts = await item.metadata(allowDownload: allowDownload)
                                if !Task.isCancelled { metadata[item.id] = facts }
                            }
                        footer(item, lead)
                    }
                    .environment(\.sjelCardOpacity, 1)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            if !videoIDs.isEmpty {
                if let playback, playingIDs == videoIDs {
                    ComparisonTransport(playback: playback)
                } else if unavailable {
                    Text("Paired playback unavailable")
                } else {
                    ProgressView("Loading both videos…")
                }
            }
        }
        .onChange(of: items.map(\.id)) { _, ids in
            metadata = metadata.filter { ids.contains($0.key) }
        }
        .onChange(of: zoom.detail) { _, active in
            if active { playback?.pause() }
        }
        .task(id: videoIDs) { await prepareVideos() }
        .onDisappear { playback?.pause(); fallback.values.forEach { $0.pause() } }
    }

    private func prepareVideos() async {
        playback?.pause()
        playback = nil
        fallback.values.forEach { $0.pause() }
        fallback.removeAll()
        unavailable = false
        guard !videoIDs.isEmpty else { return }
        async let left = items[0].motion(allowDownload: allowDownload)
        async let right = items[1].motion(allowDownload: allowDownload)
        let pair = await (left, right)
        guard !Task.isCancelled else { return }
        guard case .video(let first) = pair.0, case .video(let second) = pair.1 else {
            if case .video(let player) = pair.0 { fallback[items[0].id] = player }
            if case .video(let player) = pair.1 { fallback[items[1].id] = player }
            unavailable = true
            return
        }
        let transport = ComparisonPlayback(left: first, right: second)
        playingIDs = videoIDs
        playback = transport
        defer { transport.pause() }
        while !Task.isCancelled && !transport.failed {
            transport.tick()
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private func preview(_ item: Item, lead: Bool) -> some View {
        let player = playback?.timeline != nil && playback?.failed == false && playingIDs == videoIDs ? (lead ? playback?.left : playback?.right) : nil
        return LargePreview(shot: item, previews: previews, allowDownload: allowDownload, zoom: $zoom,
                            paired: !videoIDs.isEmpty, player: player, fallback: fallback[item.id],
                            quarters: rotations[item.id, default: 0])
            .onTapGesture(count: 2) {
                if !zoom.detail && items.contains(where: { $0.primaryFace != nil }) { zoom.face = true }
                else { zoom.detail.toggle() }
            }
            .overlay(alignment: .bottomLeading) {
                HStack(spacing: SjelSpacing.s) {
                    if item.blink { Label("Eyes closed?", systemImage: "eye.slash") }
                    if item.isLensSmudged { Label("Smudged lens", systemImage: "aqi.medium") }
                }
                .font(.caption.weight(.semibold))
                .padding(SjelSpacing.s)
                .background(SjelSurface.card, in: Capsule())
                .opacity(item.blink || item.isLensSmudged ? 1 : 0)
                .padding(SjelSpacing.s)
                .allowsHitTesting(false)
            }
            .overlay {
                if items.count > 1 {
                    RoundedRectangle(cornerRadius: SjelRadius.inset)
                        .strokeBorder(lead ? Color.accentColor.opacity(0.65) : Color.orange.opacity(0.55),
                                      lineWidth: lead ? 2 : 1.5)
                        .allowsHitTesting(false)
                }
            }
    }
}
