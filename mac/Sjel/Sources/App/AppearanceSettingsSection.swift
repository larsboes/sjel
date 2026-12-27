import SjelKit
import SwiftUI

/// Settings → Appearance: how see-through the window and its cards are. Changes show at once.
struct AppearanceSettingsSection: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme
    @Environment(\.sjelCardOpacity) private var effectiveOpacity
    @AppStorage(DarkGlass.storageKey) private var alwaysDark = false
    @AppStorage(WindowGlass.storageKey) private var glass = WindowGlass.standard
    @AppStorage(CardOpacity.storageKey) private var cardOpacity = CardOpacity.standard

    var body: some View {
        let forcedSolid = reduceTransparency || contrast == .increased
        let opacity = Binding(get: { effectiveOpacity }, set: { cardOpacity = $0 })
        Section {
            Picker("Window", selection: $glass) {
                ForEach(WindowGlass.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .disabled(forcedSolid)
            .accessibilityIdentifier("sjel.settings.windowGlass")

            Toggle("Always dark", isOn: $alwaysDark)
                .accessibilityIdentifier("sjel.settings.alwaysDark")

            LabeledContent("Card opacity") {
                HStack {
                    Slider(value: opacity, in: CardOpacity.range(for: scheme), step: 0.05) { Text("Card opacity") }
                        .labelsHidden()
                        .accessibilityIdentifier("sjel.settings.cardOpacity")
                    Text(effectiveOpacity, format: .percent.precision(.fractionLength(0)))
                        .monospacedDigit()
                        .foregroundStyle(SjelText.secondary)
                        .frame(width: 44, alignment: .trailing)
                }
            }
            .disabled(forcedSolid || glass == .solid)

            TodayPanel("Preview", systemImage: "eye") {} content: {
                Text("Cards look like this on the window.").foregroundStyle(SjelText.secondary)
            }

            Button("Restore Defaults") {
                glass = .standard
                cardOpacity = CardOpacity.standard
                alwaysDark = false
            }
            .disabled(glass == .standard && cardOpacity == CardOpacity.standard && !alwaysDark)
        } header: {
            Text("Appearance")
        } footer: {
            Text(forcedSolid
                ? "Reduce Transparency or Increase Contrast is on in System Settings → Accessibility → Display, so Sjel stays solid."
                : "For the look of desktop widgets, choose Clear and Always dark. In light mode, cards keep at least half their fill so that text stays readable.")
        }
    }
}
