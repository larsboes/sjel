import SwiftUI

/// Says at the bottom of a page what just happened, and takes it back. Without `undo` it only says it.
public struct SjelUndoBar: View {
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    /// How long the bar stays. With VoiceOver it stays until the person closes it.
    public static let duration: Duration = .seconds(10)

    let text: String
    let isProblem: Bool
    let id: String
    let undo: (() -> Void)?
    let dismiss: () -> Void

    public init(_ text: String, isProblem: Bool = false, id: String, undo: (() -> Void)? = nil, dismiss: @escaping () -> Void) {
        (self.text, self.isProblem, self.id, self.undo, self.dismiss) = (text, isProblem, id, undo, dismiss)
    }

    public var body: some View {
        HStack(spacing: SjelSpacing.m) {
            if isProblem { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityLabel("Problem") }
            Text(text).font(.callout).lineLimit(3)
            if let undo { Button("Undo", action: undo).fontWeight(.semibold).accessibilityIdentifier(id) }
            Button("Dismiss", systemImage: "xmark", action: dismiss).labelStyle(.iconOnly)
        }
        .padding(.horizontal, SjelSpacing.l)
        .padding(.vertical, SjelSpacing.m)
        .glassEffect(.regular, in: .rect(cornerRadius: SjelRadius.tile, style: .continuous))
        .padding(.horizontal, SjelSpacing.l)
        .padding(.bottom, SjelSpacing.s)
        .task(id: text) {
            // A problem stays, because the person has to act on it.
            guard !isProblem, !voiceOver else { return }
            try? await Task.sleep(for: Self.duration)
            if !Task.isCancelled { dismiss() }
        }
    }
}
