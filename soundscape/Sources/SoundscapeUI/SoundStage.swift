import SjelKit
import SoundscapeKit
import SwiftUI

/// The top of the Sound tab: the artwork of the sound, its name and Play. A tap opens the player.
public struct SoundStage: View {
    private let player: SoundscapePlayer
    private let title: String
    private let detail: String
    private let suggests: Bool
    private let open: () -> Void
    @Binding private var isShown: Bool
    @ScaledMetric(relativeTo: .largeTitle) private var height: CGFloat = 400
    /// The row of scenes is open.
    @State private var choosing = false

    /// `suggests`: offers the sound that fits this moment. `isShown` says whether the artwork is on the screen.
    public init(player: SoundscapePlayer, title: String, detail: String, suggests: Bool, isShown: Binding<Bool>, open: @escaping () -> Void) {
        self.player = player
        self.title = title
        self.detail = detail
        self.suggests = suggests
        _isShown = isShown
        self.open = open
    }

    public var body: some View {
        ZStack(alignment: .bottom) {
            Button(action: open) {
                SoundscapeVisualizerBridge(player: player, focus: nil, dimmed: false, isShown: isShown, vivid: true)
                    .background(MotionArtwork.ground(dark: true))
                    .overlay(alignment: .bottom) {
                        // The words keep their contrast on every scene.
                        LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom)
                            .frame(height: choosing ? 300 : 190)
                    }
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(title), \(detail)")
            .accessibilityHint("Opens the player")
            .accessibilityIdentifier("soundscape.home.open")

            VStack(alignment: .leading, spacing: SjelSpacing.m) {
                if choosing {
                    SceneStrip(player: player).foregroundStyle(.white)
                } else {
                    suggestion
                }
                HStack(alignment: .center, spacing: SjelSpacing.m) {
                    VStack(alignment: .leading, spacing: SjelSpacing.xs) {
                        Text(title).font(.largeTitle.weight(.bold)).lineLimit(2).minimumScaleFactor(0.7)
                        Text(detail).font(.subheadline).foregroundStyle(.white.opacity(0.82)).lineLimit(2)
                    }
                    .foregroundStyle(.white)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    Spacer(minLength: 0)
                    Button {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { choosing.toggle() }
                    } label: {
                        Image(systemName: choosing ? "checkmark" : "swirl.circle.righthalf.filled")
                            .font(.title3.weight(.semibold))
                            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                            .foregroundStyle(.white)
                            .contentTransition(.symbolEffect(.replace))
                            .frame(width: 48, height: 48)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .accessibilityLabel(choosing ? "Close the scenes" : "Change the scene")
                    .accessibilityIdentifier("soundscape.home.scene")
                    Button {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) { player.togglePlayPause() }
                    } label: {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.title2.weight(.semibold))
                            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                            .foregroundStyle(.white)
                            .contentTransition(.symbolEffect(.replace))
                            .frame(width: 60, height: 60)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.tint(player.mode.accentColor.opacity(0.55)).interactive(), in: .circle)
                    .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                    .accessibilityIdentifier("soundscape.home.play")
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
        }
        .frame(height: min(height, 560))
        .clipped()
        .environment(\.colorScheme, .dark)
        // Behind the page or scrolled away, the artwork stands still and costs nothing.
        .onScrollVisibilityChange(threshold: 0.15) { isShown = $0 }
        .onAppear { isShown = true }
        .onDisappear { isShown = false }
    }

    @ViewBuilder private var suggestion: some View {
        let next = player.personalSuggestion
        if suggests, next.mode != player.mode, !player.isPlaying {
            Button {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { player.applyPersonalSuggestion() }
            } label: {
                Label("For you now: \(next.title)", systemImage: "wand.and.stars")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 40)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .capsule)
            .accessibilityHint(next.reason)
        }
    }
}
