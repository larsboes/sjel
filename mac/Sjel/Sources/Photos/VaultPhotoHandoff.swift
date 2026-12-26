import AppKit
import ImageIO
import PhotoReviewKit
import RoomsKit
import RoomsUI
import SjelKit
import SwiftUI
import UniformTypeIdentifiers
import Vision

enum VaultPhotoExporter {
    static let itemCategories = [
        "household", "clothing", "tech", "bathroom", "footwear",
        "accessories", "bags", "sports", "tools", "other"
    ]

    static func sanitizeItemName(_ raw: String) -> String {
        raw.components(separatedBy: CharacterSet(charactersIn: "/\\:#^[]|?*\"<>"))
            .joined(separator: " ")
            .split(separator: " ")
            .joined(separator: " ")
    }

    static func itemDay(from date: Date = .now) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    /// Stores the photo in `Atlas/Items/Assets/<name>/` and names it in the item, or adds the item.
    /// A save that throws leaves no new file behind.
    @MainActor
    static func saveToItem(
        image: CGImage,
        rawName: String,
        status: String,
        category: String,
        gear: GearModel,
        vaultRoot: URL = SjelPaths.vault,
        date: Date = .now
    ) async throws -> String {
        let name = sanitizeItemName(rawName)
        guard !name.isEmpty else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        await gear.load()
        let known = gear.item(named: name), item = known?.name ?? name
        let day = itemDay(from: date)
        let folderRel = "Atlas/Items/Assets/\(item)"
        let folderURL = vaultRoot.appending(path: folderRel)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        // A second photo on the same day must not replace the first.
        let names = (1...).lazy.map { $0 == 1 ? "\(item) \(day).jpg" : "\(item) \(day) \($0).jpg" }
        guard let photoName = names.first(where: { !FileManager.default.fileExists(atPath: folderURL.appending(path: $0).path) }) else {
            throw CocoaError(.fileWriteFileExists)
        }
        let photoURL = folderURL.appending(path: photoName)
        try writeJPEG(image, to: photoURL)
        let embed = "![[\(folderRel)/\(photoName)]]"
        do {
            if let known {
                let text = VaultCapture.appending(embed, section: "Photos", to: known.record.text).trimmingCharacters(in: .newlines) + "\n"
                try await gear.change([RecordChange(known.record, text: text)])
                return "Added photo to \(item)."
            }
            try await gear.add(NewItem(name: item, status: status, category: category), day: day, text: NewItem.text(photos: [embed]))
            return "Added \(item) to Gear."
        } catch {
            try? FileManager.default.removeItem(at: photoURL)
            throw error
        }
    }

    static func stageForIntake(
        image: CGImage,
        shotID: String,
        vaultRoot: URL = SjelPaths.vault,
        date: Date = .now
    ) throws -> String {
        let day = itemDay(from: date)
        let shortID = String(shotID.prefix(8)).replacing("/", with: "_")
        let folderRel = "Resources/Inbox/PhotoIntake"
        let folderURL = vaultRoot.appending(path: folderRel)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        let fileName = "\(day)-\(shortID).jpg"
        try writeJPEG(image, to: folderURL.appending(path: fileName))
        return "Staged \(fileName) in \(folderRel)."
    }

    private static func writeJPEG(_ image: CGImage, to url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.88]
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw CocoaError(.fileWriteUnknown)
        }
    }

    static func recognizeTextAccurate(in image: CGImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["de-DE", "en-US"]
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([request])
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct VaultPhotoHandoff: View {
    let focused: Shot?
    var onMarkDiscard: ((String) -> Void)? = nil

    @State private var showItemSheet = false
    @State private var showReferenceSheet = false
    @State private var statusMessage: String?

    private var canExport: Bool {
        guard let focused else { return false }
        return focused.kind != .video
    }

    var body: some View {
        HStack(spacing: 8) {
            if let statusMessage {
                Text(statusMessage)
                    .font(.callout)
                    .foregroundStyle(SjelText.secondary)
                    .lineLimit(1)
            }
            if let focused, focused.kind != .video {
                Button("Extract to Vault…", systemImage: "doc.text.viewfinder") {
                    showReferenceSheet = true
                }
                .help("Run accurate Vision OCR and save a Markdown note to Resources/Inbox/.")
                if focused.isReferenceCandidate {
                    Button("Stage for Intake", systemImage: "tray.and.arrow.down") {
                        stageFocused(focused)
                    }
                    .help("Export to Resources/Inbox/PhotoIntake for vault-intake sorting.")
                }
                Button("To Item…", systemImage: "shippingbox") {
                    showItemSheet = true
                }
                .help("Save the selected photo to an item in Gear.")
            }
        }
        .sheet(isPresented: $showItemSheet) {
            if let focused, canExport {
                VaultItemExportSheet(shot: focused) { message in
                    statusMessage = message
                    showItemSheet = false
                }
            }
        }
        .sheet(isPresented: $showReferenceSheet) {
            if let focused, canExport {
                ReferenceNoteExtractSheet(
                    shot: focused,
                    onMarkDiscard: onMarkDiscard.map { handler in { handler(focused.id) } }
                ) { message in
                    statusMessage = message
                    showReferenceSheet = false
                }
            }
        }
    }

    private func stageFocused(_ shot: Shot) {
        Task {
            let image = await Task.detached(priority: .userInitiated) {
                loadComparisonPreview(id: shot.id, allowDownload: true)
            }.value ?? shot.preview
            guard let image else {
                statusMessage = "Preview unavailable."
                return
            }
            do {
                statusMessage = try VaultPhotoExporter.stageForIntake(image: image, shotID: shot.id)
            } catch {
                statusMessage = "Stage failed: \(error.localizedDescription)"
            }
        }
    }
}

private struct VaultItemExportSheet: View {
    let shot: Shot
    let onDone: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var status = "owned"
    @State private var category = "household"
    @State private var saving = false
    @State private var error: String?

    private var cleanName: String {
        VaultPhotoExporter.sanitizeItemName(name)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Save Photo to Item").font(.title2.bold())
            Text("Stores the photo in the vault and shows it in Gear. A new name adds an item.")
                .font(.callout)
                .foregroundStyle(SjelText.secondary)

            TextField("Item name", text: $name)
                .textFieldStyle(.roundedBorder)

            HStack(spacing: 12) {
                Picker("Status", selection: $status) {
                    Text("Owned").tag("owned")
                    Text("Wishlist").tag("wishlist")
                }
                Picker("Category", selection: $category) {
                    ForEach(VaultPhotoExporter.itemCategories, id: \.self) { Text($0).tag($0) }
                }
            }

            if let error {
                Text(error).foregroundStyle(.red).font(.callout)
            }

            Divider()
            HStack {
                Spacer()
                if saving { ProgressView().controlSize(.small) }
                Button("Cancel", role: .cancel) { dismiss() }.disabled(saving)
                Button("Save to Item") { save() }
                    .buttonStyle(.borderedProminent)
                    .disabled(saving || cleanName.isEmpty)
            }
        }
        .padding(SjelSpacing.xl)
        .frame(width: 440)
    }

    private func save() {
        saving = true
        error = nil
        Task {
            defer { saving = false }
            let image = await Task.detached(priority: .userInitiated) {
                loadComparisonPreview(id: shot.id, allowDownload: true)
            }.value ?? shot.preview
            guard let image else {
                error = "Could not load a preview for this photo."
                return
            }
            do {
                let result = try await VaultPhotoExporter.saveToItem(
                    image: image,
                    rawName: cleanName,
                    status: status,
                    category: category,
                    gear: GearModel(SjelPaths.records, read: SjelPaths.gear)
                )
                onDone(result)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

struct ReferenceNoteExtractSheet: View {
    let shot: Shot
    let onMarkDiscard: (() -> Void)?
    let onDone: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var loading = true
    @State private var saving = false
    @State private var title = ""
    @State private var summary = ""
    @State private var tagsText = "reference"
    @State private var ocrText = ""
    @State private var usedFoundationModel = false
    @State private var markAsDiscard = true
    @State private var error: String?

    private var proposedRelativePath: String {
        "\(VaultReferenceNote.inboxRelativeFolder)/\(VaultReferenceNote.proposedFilename(title: title))"
    }

    private var canSave: Bool {
        !loading && !saving && (!title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
            !ocrText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                if let preview = shot.preview {
                    Image(decorative: preview, scale: 1)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 72, height: 72)
                        .clipShape(.rect(cornerRadius: SjelRadius.inset, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous).strokeBorder(.quaternary))
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Extract Reference to Vault").font(.title2.bold())
                    Text("Runs accurate Apple Vision OCR and writes a Markdown note to \(VaultReferenceNote.inboxRelativeFolder)/ without overwriting existing files.")
                        .font(.callout)
                        .foregroundStyle(SjelText.secondary)
                    if !loading {
                        Label(
                            usedFoundationModel ? "Drafted on-device with Apple Intelligence" : "Drafted locally from OCR text",
                            systemImage: usedFoundationModel ? "sparkles" : "doc.text"
                        )
                        .font(.callout)
                        .foregroundStyle(SjelText.secondary)
                    }
                }
            }

            if loading {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Running Apple Vision OCR and drafting note…")
                        .foregroundStyle(SjelText.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 180, alignment: .center)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Title").font(.caption.weight(.medium)).foregroundStyle(SjelText.secondary)
                        TextField("Note title", text: $title)
                            .textFieldStyle(.roundedBorder)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Summary").font(.caption.weight(.medium)).foregroundStyle(SjelText.secondary)
                        TextField("Brief summary", text: $summary, axis: .vertical)
                            .lineLimit(2...4)
                            .textFieldStyle(.roundedBorder)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Tags (comma-separated)").font(.caption.weight(.medium)).foregroundStyle(SjelText.secondary)
                        TextField("reference, receipt, ...", text: $tagsText)
                            .textFieldStyle(.roundedBorder)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Extracted OCR Text").font(.caption.weight(.medium)).foregroundStyle(SjelText.secondary)
                            Spacer()
                            if ocrText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Text("No text detected — you can type notes manually.")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            }
                        }
                        TextEditor(text: $ocrText)
                            .font(.callout.monospaced())
                            .frame(minHeight: 130, maxHeight: 200)
                            .padding(SjelSpacing.xs)
                            .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous))
                    }

                    Text("Destination: \(proposedRelativePath)")
                        .font(.callout)
                        .foregroundStyle(SjelText.secondary)
                        .textSelection(.enabled)

                    if onMarkDiscard != nil {
                        VStack(alignment: .leading, spacing: 2) {
                            Toggle("Mark photo as Discard? in this batch after saving", isOn: $markAsDiscard)
                                .toggleStyle(.checkbox)
                            Text("Non-destructive: adds this photo to Discard? so it flows into the Photos discard review album. Undo anytime with ⌘Z.")
                                .font(.caption)
                                .foregroundStyle(SjelText.secondary)
                                .padding(.leading, SjelSpacing.xl)
                        }
                    }
                }
            }

            if let error {
                Text(error).foregroundStyle(.red).font(.callout).textSelection(.enabled)
            }

            Divider()
            HStack {
                Spacer()
                if saving { ProgressView().controlSize(.small) }
                Button("Cancel", role: .cancel) { dismiss() }.disabled(saving)
                Button("Save Note to Vault") { save() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSave)
            }
        }
        .padding(SjelSpacing.xl)
        .frame(width: 560)
        .task(id: shot.id) {
            await extract()
        }
    }

    private func extract() async {
        loading = true
        error = nil
        let shotID = shot.id
        let fallbackPreview = shot.preview
        do {
            let text = try await Task.detached(priority: .userInitiated) {
                let image = loadComparisonPreview(id: shotID, allowDownload: true) ?? fallbackPreview
                guard let image else { throw CocoaError(.fileReadUnknown) }
                return try VaultPhotoExporter.recognizeTextAccurate(in: image)
            }.value
            guard !Task.isCancelled else { return }
            ocrText = text
            let draft = await MacOnDeviceIntelligence.suggestReferenceNote(from: text)
            guard !Task.isCancelled else { return }
            title = draft.title
            summary = draft.summary
            tagsText = draft.tags.joined(separator: ", ")
            usedFoundationModel = draft.usedFoundationModel
        } catch {
            guard !Task.isCancelled else { return }
            self.error = "OCR failed: \(error.localizedDescription)"
            title = "Extracted Reference"
            tagsText = "reference"
        }
        loading = false
    }

    private func save() {
        saving = true
        error = nil
        let input = VaultReferenceNoteInput(
            title: title,
            summary: summary,
            tags: VaultReferenceNote.parseTags(tagsText),
            ocrText: ocrText,
            capturedAt: shot.date,
            assetKind: shot.kind.rawValue
        )
        let vaultRoot = SjelPaths.vault
        Task {
            defer { saving = false }
            do {
                let receipt = try await Task.detached(priority: .userInitiated) {
                    try VaultReferenceNote.write(input, vaultRoot: vaultRoot)
                }.value
                if markAsDiscard, let onMarkDiscard {
                    onMarkDiscard()
                    onDone("Saved \(receipt.filename) · marked Discard?.")
                } else {
                    onDone("Saved \(receipt.filename).")
                }
            } catch {
                self.error = "Could not save note: \(error.localizedDescription)"
            }
        }
    }
}
