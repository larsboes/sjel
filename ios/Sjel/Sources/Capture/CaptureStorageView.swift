import RoomsKit
import SjelKit
import SwiftUI

/// Raw room and item captures on this iPhone, with their size. Deleting one leaves the vault and the Mac alone.
struct CaptureStorageView: View {
    var store = CaptureStore.phone
    @State private var captures: [StoredCapture]?
    @State private var toDelete: StoredCapture?
    @State private var failure: String?

    var body: some View {
        SjelForm(hour: TodayClock.hour) {
            if let captures {
                if captures.isEmpty {
                    ContentUnavailableView(
                        "No Raw Captures", systemImage: "photo.stack",
                        description: Text("Room and item scans keep their photos here for a better model on the Mac.")
                    )
                } else {
                    section("Rooms", CaptureFiles.rooms, in: captures)
                    section("Items", CaptureFiles.items, in: captures)
                    Section {
                        LabeledContent("Total", value: Self.size(captures.reduce(0) { $0 + $1.bytes }))
                    } footer: {
                        Text("The iCloud backup leaves these photos out.")
                    }
                }
            } else {
                ProgressView()
            }
        }
        .navigationTitle("Raw Captures")
        .navigationBarTitleDisplayMode(.inline)
        .task { await reload() }
        .refreshable { await reload() }
        .confirmationDialog(
            "Delete this capture?", isPresented: isPresented($toDelete), titleVisibility: .visible, presenting: toDelete
        ) { capture in
            Button("Delete Capture", role: .destructive) { delete(capture) }
        } message: { capture in
            Text("\(capture.owner), \(capture.stamp). This deletes the photos on this iPhone. The scan in the vault and a copy on the Mac stay.")
        }
        .alert("Could not delete the capture", isPresented: isPresented($failure), presenting: failure) { _ in
            Button("OK") {}
        } message: { Text($0) }
    }

    @ViewBuilder
    private func section(_ title: String, _ kind: String, in captures: [StoredCapture]) -> some View {
        let rows = captures.filter { $0.kind == kind }
        if !rows.isEmpty {
            Section(title) {
                ForEach(rows) { capture in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(capture.owner).font(.subheadline.weight(.semibold))
                            Text(capture.isComplete ? capture.stamp : "\(capture.stamp) · Incomplete")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(SjelText.secondary)
                        }
                        Spacer()
                        Text(Self.size(capture.bytes))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(SjelText.secondary)
                        Button(role: .destructive) { toDelete = capture } label: {
                            Image(systemName: "trash").font(.callout)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Delete capture \(capture.owner) \(capture.stamp)")
                    }
                }
            }
        }
    }

    private func isPresented<Value: Sendable>(_ value: Binding<Value?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }

    private static func size(_ bytes: Int64) -> String { bytes.formatted(.byteCount(style: .file)) }

    private func reload() async {
        let store = store
        captures = await Task.detached(priority: .userInitiated) { store.list() }.value
    }

    private func delete(_ capture: StoredCapture) {
        let store = store
        Task {
            do {
                try await Task.detached(priority: .userInitiated) { try store.delete(capture) }.value
            } catch {
                failure = error.localizedDescription
            }
            await reload()
        }
    }
}
