import SjelKit
import SwiftUI
import UniformTypeIdentifiers

struct VaultCalendarPreviewView: View {
    let calendarReview: CalendarReview

    @State private var choosing = false
    @State private var loading = false
    @State private var folder: URL?
    @State private var preview: VaultCalendarPreview?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button("Choose Atlas/Events…", systemImage: "folder") { choosing = true }
                    .disabled(loading)
                if let folder {
                    Button("Refresh", systemImage: "arrow.clockwise") { load(folder) }
                        .disabled(loading)
                }
                if loading { ProgressView().controlSize(.small) }
                Spacer()
            }
            Text("Compare planned vault events with the current calendar scan. No events or notes are changed.")
                .foregroundStyle(SjelText.secondary)
            if let error {
                ContentUnavailableView("Can’t Read Vault Events", systemImage: "exclamationmark.triangle",
                                       description: Text(error))
            } else if let preview {
                if preview.skippedFiles > 0 {
                    Label("\(preview.skippedFiles) files or folders could not be read. If they’re in iCloud, download them and try again.",
                          systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(SjelText.secondary)
                }
                if preview.rows.isEmpty && preview.travelRows.isEmpty {
                    ContentUnavailableView("No Planned Events in Range", systemImage: "calendar.badge.checkmark",
                                           description: Text("Proposals, undated notes and tasks aren’t included."))
                } else {
                    List {
                        if !preview.travelRows.isEmpty {
                            Section("Travel Changes · \(preview.travelRows.count)") {
                                ForEach(preview.travelRows) { row in
                                    VStack(alignment: .leading, spacing: 3) {
                                        if row.serviceToCheck != nil {
                                            Label(row.title, systemImage: row.mode.systemImage)
                                        } else {
                                            Text(row.title)
                                        }
                                        Text(row.status.rawValue).font(.caption.bold())
                                        Text(row.detail).font(.callout).foregroundStyle(SjelText.secondary)
                                        if let url = row.googleCalendarURL {
                                            Link(destination: url) {
                                                Label("Check in Google Calendar", systemImage: "arrow.up.right")
                                            }
                                            .font(.callout)
                                            .buttonStyle(.borderless)
                                        }
                                    }
                                    .padding(.vertical, 3)
                                }
                            }
                        }
                        ForEach(VaultCalendarPreview.Status.allCases, id: \.self) { status in
                            let rows = preview.rows.filter { $0.status == status }
                            Section("\(status.rawValue) · \(rows.count)") {
                                if rows.isEmpty {
                                    Text("None").foregroundStyle(SjelText.secondary)
                                } else {
                                    ForEach(rows) { row in
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(row.title)
                                            Text(row.dates).font(.caption.monospacedDigit())
                                            Text(row.reason).font(.callout).foregroundStyle(SjelText.secondary)
                                            Text(row.id).font(.callout).foregroundStyle(SjelText.secondary)
                                        }
                                        .padding(.vertical, 3)
                                    }
                                }
                            }
                        }
                    }
                }
            } else if !loading {
                ContentUnavailableView("Preview Obsidian Events", systemImage: "calendar.badge.plus",
                                       description: Text("Choose Atlas/Events inside your vault. Sjel compares planned events and confirmed flight and train tables, and skips proposals."))
            } else {
                Spacer()
            }
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let folder): load(folder)
            case .failure(let error):
                preview = nil
                self.error = error.localizedDescription
            }
        }
        .fileDialogDefaultDirectory(SjelPaths.vault.appending(path: "Atlas/Events"))
        .task {
            guard preview == nil, !loading else { return }
            let defaultFolder = SjelPaths.vault.appending(path: "Atlas/Events")
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: defaultFolder.path, isDirectory: &isDir), isDir.boolValue {
                load(defaultFolder)
            }
        }
    }

    private func load(_ folder: URL) {
        self.folder = folder
        preview = nil
        error = nil
        loading = true
        let scan = calendarReview
        Task {
            defer { loading = false }
            do {
                preview = try await Task.detached(priority: .userInitiated) {
                    let access = folder.startAccessingSecurityScopedResource()
                    defer { if access { folder.stopAccessingSecurityScopedResource() } }
                    return try VaultCalendarPreview.read(folder, comparing: scan)
                }.value
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
