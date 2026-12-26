import SwiftUI
import SjelKit

/// The full decision queue (`DecisionQueue`): every source, cleared or not. Today's **Needs you** shows
/// the daily part of the same list. The sweep ignores Today's snoozes, so nothing stays hidden for a week.
struct WeeklySweepView: View {
    @Bindable var updater: AppUpdateChecker
    let actions: DecisionQueueActions
    let onOpenCalendar: () -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var facts: DecisionQueue.Facts?

    private var items: [DecisionQueue.Item] {
        guard var facts else { return [] }
        facts.sjelUpdate = updater.updateAvailable ? (updater.readyToInstall ? .readyToInstall : .changesAvailable) : nil
        return DecisionQueue.items(facts)
    }

    var body: some View {
        let open = items
        let openSources = Set(open.map(\.source))
        let clear = DecisionQueue.Source.allCases.filter { !openSources.contains($0) }
        let total = DecisionQueue.Source.allCases.count
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Label("Weekly Sweep", systemImage: "checklist").font(.title2.bold())
                        if facts != nil {
                            SjelStatusPill(
                                text: open.isEmpty ? "All clear" : "\(clear.count) of \(total) clear",
                                systemImage: open.isEmpty ? "checkmark.circle.fill" : nil,
                                tint: open.isEmpty ? .green : .accentColor
                            )
                        }
                    }
                    Text("Everything that waits for a decision. Today shows the daily part of this list.")
                        .font(.callout)
                        .foregroundStyle(SjelText.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(.glass)
                    .keyboardShortcut(.cancelAction)
            }

            ProgressView(value: Double(clear.count), total: Double(total))

            if facts == nil {
                ProgressView("Checking every source…").frame(maxWidth: .infinity, minHeight: 180)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(open) { item in
                            row(icon: item.source.systemImage, tint: item.tint, title: item.title, detail: item.detail,
                                badge: item.source.isDaily ? nil : "Weekly") {
                                Button(item.source.actionLabel) {
                                    if item.source != .backup && item.source != .vaultInbox { dismiss() }
                                    actions.perform(item.source)
                                }
                                .buttonStyle(ActionButtonStyle(isPrimary: item.id == open.first?.id))
                                .controlSize(.small)
                            }
                        }
                        if !clear.isEmpty {
                            Text("Clear").font(.caption.weight(.semibold)).foregroundStyle(SjelText.secondary).padding(.top, SjelSpacing.xs)
                            ForEach(clear, id: \.self) { source in
                                HStack(spacing: 10) {
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).frame(width: 20)
                                    Text(source.title).fontWeight(.medium)
                                    Text(source.clearText).foregroundStyle(SjelText.secondary).lineLimit(1)
                                }
                                .font(.callout)
                            }
                        }
                        Divider().padding(.vertical, SjelSpacing.xs)
                        row(icon: "calendar", tint: .secondary, title: "Calendar duplicates",
                            detail: "Check for overlapping or duplicate events.", badge: nil) {
                            Button("Open Calendar") {
                                dismiss()
                                onOpenCalendar()
                            }
                            .buttonStyle(.glass)
                            .controlSize(.small)
                        }
                    }
                }
            }
        }
        .padding(SjelSpacing.xl)
        .frame(width: 620, height: 520)
        .task {
            updater.checkForUpdates()
            facts = await DecisionQueueSnapshot.load(weekly: true).facts
        }
    }

    private func row(
        icon: String, tint: Color, title: String, detail: String, badge: String?,
        @ViewBuilder action: () -> some View
    ) -> some View {
        SjelCard(padding: SjelSpacing.m) {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.title3).foregroundStyle(tint).frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(title).font(.headline)
                        if let badge { SjelStatusPill(text: badge) }
                    }
                    Text(detail).font(.callout).foregroundStyle(SjelText.secondary)
                }
                Spacer(minLength: 8)
                action()
            }
        }
    }
}
