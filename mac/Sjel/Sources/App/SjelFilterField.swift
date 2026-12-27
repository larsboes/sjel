import SjelKit
import SwiftUI

/// Shared search and filter input for Mac tool headers with a clear button and `⌘F` focus shortcut.
struct SjelFilterField: View {
    let prompt: String
    @Binding var text: String
    var maxWidth: CGFloat? = 230
    var minWidth: CGFloat? = nil
    var identifier: String? = nil
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(SjelText.secondary)
                .accessibilityHidden(true)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .focused($focused)
                .accessibilityIdentifier(identifier ?? "")
                .background {
                    Button("") { focused = true }
                        .keyboardShortcut("f", modifiers: .command)
                        .opacity(0)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(SjelText.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear filter")
            }
        }
        .padding(.horizontal, SjelSpacing.s)
        .padding(.vertical, 5)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous))
        .frame(minWidth: minWidth, maxWidth: maxWidth)
    }
}
