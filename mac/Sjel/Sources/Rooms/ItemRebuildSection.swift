import Observation
import SjelKit
import SwiftUI

/// One rebuild at a time. It runs for minutes, so the state is shared and survives a change to another section.
@MainActor
@Observable
final class ItemRebuildModel {
    static let shared = ItemRebuildModel()

    private(set) var item: String?
    private(set) var fraction = 0.0
    /// The outcome of the last rebuild and its item.
    private(set) var outcome: (item: String, message: String)?
    /// Rises after each stored model, so that a view can read the items again.
    private(set) var storedCount = 0
    private var task: Task<Void, Never>?

    func start(_ capture: ItemCapture, detail: ItemRebuild.Detail, vault: URL = SjelPaths.vault) {
        guard item == nil else { return }
        item = capture.item
        fraction = 0
        outcome = nil
        task = Task {
            let message = await rebuild(capture, detail: detail, vault: vault)
            outcome = (capture.item, message)
            item = nil
            task = nil
        }
    }

    func cancel() { task?.cancel() }

    private func rebuild(_ capture: ItemCapture, detail: ItemRebuild.Detail, vault: URL) async -> String {
        do {
            let day = ItemRebuild.day()
            _ = try ItemRebuild.destination(item: capture.item, day: day, vault: vault)
            let model = try await ItemRebuild.build(capture, detail: detail) { fraction in
                Task { @MainActor in self.fraction = max(self.fraction, fraction) }
            }
            defer { try? FileManager.default.removeItem(at: model.deletingLastPathComponent()) }
            let stored = try await Task.detached {
                try ItemRebuild.store(model, item: capture.item, day: day, vault: vault)
            }.value
            storedCount += 1
            return "Saved \(stored.lastPathComponent)."
        } catch is CancellationError {
            return "Rebuild cancelled."
        } catch {
            return "Could not rebuild the model: \(error.localizedDescription)"
        }
    }
}

/// “Rebuild in higher detail” for an item whose photos are on this Mac.
struct ItemRebuildSection: View {
    let itemName: String
    @State private var model = ItemRebuildModel.shared
    @State private var capture: ItemCapture?
    @State private var detail = ItemRebuild.Detail.medium

    var body: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.s) {
            if model.item == itemName {
                HStack {
                    Text("Building the 3D model…").font(.callout)
                    Spacer()
                    Button("Cancel") { model.cancel() }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                }
                ProgressView(value: model.fraction)
            } else if let capture {
                HStack(spacing: SjelSpacing.s) {
                    Button("Rebuild in Higher Detail") { model.start(capture, detail: detail) }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                        .disabled(model.item != nil)
                        .accessibilityIdentifier("sjel.gear.rebuild")
                    Picker("Detail", selection: $detail) {
                        ForEach(ItemRebuild.Detail.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .fixedSize()
                    .help("Full takes longer and makes a much larger file")
                }
                Text("\(capture.imageCount.formatted()) photos from \(capture.stamp)")
                    .font(.caption)
                    .foregroundStyle(SjelText.secondary)
            }
            if let outcome = model.outcome, outcome.item == itemName {
                Text(outcome.message).font(.callout).foregroundStyle(SjelText.secondary)
            }
        }
        .task(id: itemName) {
            let name = itemName
            capture = await Task.detached { ItemCapture.newest(for: name) }.value
        }
    }
}
