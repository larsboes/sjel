import PDFKit
import SjelKit
import SwiftUI
import UniformTypeIdentifiers
import VaultIntakeKit

struct DocumentReviewView: View {
    @State private var packet: PDFIntake?
    @State private var document: PDFDocument?
    @State private var cuts: Set<Int> = []
    @State private var suggestions: [ProposedCut] = []
    @State private var position = 1
    @State private var hint: FilingHint?
    @State private var filingSuggestion: MacOnDeviceIntelligence.DocumentFilingSuggestion?
    @State private var suggestingFiling = false
    @State private var customExportNames: [ClosedRange<Int>: String] = [:]
    @State private var picker: PickerMode = .input
    @State private var choosingFile = false
    @State private var working = false
    @State private var errorMessage: String?
    @State private var exported: URL?
    @State private var isDropTargeted = false

    private enum PickerMode { case input, searchable, asIs }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let packet {
                let unreadable = packet.pages.filter { $0.source == .unreadable }.count
                HStack {
                    Text(packet.sourceName)
                        .lineLimit(1)
                        .help(packet.sourceName)
                    Text(unreadable == 0 ? "\(packet.pages.count) pages" : "\(packet.pages.count) pages · \(unreadable) without readable text")
                        .foregroundStyle(SjelText.secondary)
                }
            }
            if working {
                ProgressView(packet == nil ? "Reading pages with PDFKit and Apple Vision…" : "Writing and checking the copies…")
                    .controlSize(.small)
            }
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.red.opacity(0.10), in: RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous))
                    .textSelection(.enabled)
            }
            if let exported {
                HStack {
                    Label("Copies and page receipt saved.", systemImage: "checkmark.circle")
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([exported]) }
                }
                .font(.callout)
            }
            if let packet, let document {
                review(packet, document: document)
                    .disabled(working)
            } else if !working {
                ContentUnavailableView {
                    Label("Choose or Drop a PDF", systemImage: "doc.text.viewfinder")
                } description: {
                    Text("Drop a PDF here or click Open PDF. Sjel never edits the original or files anything into Obsidian.")
                } actions: {
                    Button("Open PDF…") { choose(.input) }
                        .buttonStyle(.glassProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .toolbar {
            ToolbarItemGroup {
                if packet != nil {
                    Menu("Export Copies…", systemImage: "square.and.arrow.up") {
                        Button("Searchable PDFs…") { choose(.searchable) }
                        Button("Without Adding OCR…") { choose(.asIs) }
                    }
                    .disabled(working)
                }
                Button("Open PDF…", systemImage: "doc") { choose(.input) }
                    .disabled(working)
            }
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: SjelRadius.card, style: .continuous)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [8]))
                    .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: SjelRadius.card, style: .continuous))
                    .padding(SjelSpacing.m)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !working,
                  let url = urls.first(where: { $0.pathExtension.lowercased() == "pdf" }) else { return false }
            load(url)
            return true
        } isTargeted: { targeted in
            isDropTargeted = targeted
        }
        .focusable()
        .onKeyPress(.leftArrow) {
            guard !working, position > 1 else { return .ignored }
            position -= 1
            return .handled
        }
        .onKeyPress(.rightArrow) {
            guard !working, let packet, position < packet.pages.count else { return .ignored }
            position += 1
            return .handled
        }
        .onKeyPress("s") {
            guard !working, let packet, position < packet.pages.count else { return .ignored }
            if cuts.remove(position) == nil { cuts.insert(position) }
            return .handled
        }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: picker == .input ? [.pdf] : [.folder]) { result in
            switch result {
            case .success(let url):
                if picker == .input {
                    load(url)
                } else {
                    export(to: url, addingOCR: picker == .searchable)
                }
            case .failure(let error): errorMessage = error.localizedDescription
            }
        }
        .task(id: selectedRange) {
            hint = nil
            filingSuggestion = nil
            suggestingFiling = false
            guard let selectedRange, let packet else { return }
            let pagesSlice = packet.pages[(selectedRange.lowerBound - 1)..<selectedRange.upperBound]
            let partText = pagesSlice.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n\n")
            let sourceName = packet.sourceName
            let finder = Task.detached(priority: .userInitiated) {
                FilingReview.hint(for: pagesSlice)
            }
            let candidate = await finder.value
            guard !Task.isCancelled else { return }
            hint = candidate

            suggestingFiling = true
            let suggestion = await MacOnDeviceIntelligence.suggestDocumentFiling(
                from: partText,
                currentFilename: sourceName
            )
            guard !Task.isCancelled else { return }
            filingSuggestion = suggestion
            suggestingFiling = false
        }
    }

    private var selectedRange: ClosedRange<Int>? {
        guard let packet else { return nil }
        return FilingReview.parts(pageCount: packet.pages.count, cuts: cuts)?.first { $0.contains(position) }
    }

    private func review(_ packet: PDFIntake, document: PDFDocument) -> some View {
        let hasNext = position < packet.pages.count
        let proposal = suggestions.first { $0.id == position }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button("Previous", systemImage: "chevron.left") { position -= 1 }.disabled(position <= 1)
                    .labelStyle(.iconOnly)
                    .accessibilityLabel("Previous page")
                    .help("Previous page")
                Picker("Page", selection: $position) {
                    ForEach(packet.pages) { page in Text("\(page.id) of \(packet.pages.count)").tag(page.id) }
                }
                .fixedSize()
                Button("Next", systemImage: "chevron.right") { position += 1 }.disabled(!hasNext)
                    .labelStyle(.iconOnly)
                    .accessibilityLabel("Next page")
                    .help("Next page")
                Spacer()
                if !suggestions.isEmpty {
                    Menu("Suggested Cuts (\(suggestions.count))") {
                        ForEach(suggestions) { cut in Button("After page \(cut.id)") { position = cut.id } }
                    }
                    .fixedSize()
                }
                if hasNext {
                    Button(cuts.contains(position) ? "Remove Cut" : (proposal == nil ? "Split Here" : "Accept Suggested Cut")) {
                        if cuts.remove(position) == nil { cuts.insert(position) }
                    }
                }
            }
            if let proposal {
                Label(proposal.reason, systemImage: "scissors").font(.callout)
            }
            HStack(alignment: .top, spacing: 8) {
                preview(packet.pages[position - 1], document: document)
                if hasNext {
                    let isCut = cuts.contains(position)
                    Button {
                        if cuts.remove(position) == nil { cuts.insert(position) }
                    } label: {
                        VStack(spacing: 6) {
                            Rectangle()
                                .fill(isCut ? Color.orange : Color.secondary.opacity(0.25))
                                .frame(width: isCut ? 3 : 1)
                            Image(systemName: "scissors")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(isCut ? Color.orange : .secondary)
                                .padding(5)
                                .background(isCut ? Color.orange.opacity(0.16) : Color.secondary.opacity(0.08), in: Circle())
                            Rectangle()
                                .fill(isCut ? Color.orange : Color.secondary.opacity(0.25))
                                .frame(width: isCut ? 3 : 1)
                        }
                        .frame(width: 26)
                        .frame(maxHeight: .infinity)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(isCut ? "Remove split after page \(position) (S)" : "Split after page \(position) (S)")

                    preview(packet.pages[position], document: document)
                }
            }
            if let ranges = FilingReview.parts(pageCount: packet.pages.count, cuts: cuts), let selectedRange {
                Text("Output: \(ranges.map { Self.label($0) }.joined(separator: ", "))")
                    .lineLimit(2)
                    .font(.callout.weight(.medium))
                if let hint {
                    Text("\(Self.label(selectedRange)) → \(hint.destination) · page \(hint.page): “\(hint.excerpt)”")
                        .lineLimit(3)
                        .textSelection(.enabled)
                        .font(.callout)
                } else {
                    Text("\(Self.label(selectedRange)): no keyword filing hint.")
                        .font(.callout)
                        .foregroundStyle(SjelText.secondary)
                }
                filingSuggestionPanel(for: selectedRange)
            }
        }
    }

    private func filingSuggestionPanel(for range: ClosedRange<Int>) -> some View {
        let defaultName = "Pages \(range.lowerBound)–\(range.upperBound).pdf"
        let binding = Binding<String>(
            get: { customExportNames[range] ?? "" },
            set: { newValue in
                if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    customExportNames.removeValue(forKey: range)
                } else {
                    customExportNames[range] = newValue
                }
            }
        )

        return GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Label("On-Device Filing Suggestion", systemImage: "sparkles")
                        .font(.callout.weight(.semibold))
                    if let suggestion = filingSuggestion {
                        Text(suggestion.usedFoundationModel ? "Apple Intelligence" : "Local heuristic")
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.quaternary, in: Capsule())
                            .foregroundStyle(SjelText.secondary)
                    }
                    Spacer()
                    if suggestingFiling {
                        ProgressView().controlSize(.small)
                    }
                }

                if let suggestion = filingSuggestion {
                    HStack(alignment: .firstTextBaseline, spacing: 14) {
                        LabeledContent("Folder", value: suggestion.targetFolder)
                        if !suggestion.date.isEmpty {
                            LabeledContent("Date", value: suggestion.date)
                        }
                        if !suggestion.counterparty.isEmpty {
                            LabeledContent("Counterparty", value: suggestion.counterparty)
                        }
                    }
                    .font(.callout)
                    .textSelection(.enabled)

                    if !suggestion.summary.isEmpty {
                        Text(suggestion.summary)
                            .font(.callout)
                            .foregroundStyle(SjelText.secondary)
                            .lineLimit(2)
                            .textSelection(.enabled)
                    }

                    HStack(spacing: 8) {
                        Text("Suggested file:")
                            .font(.callout)
                            .foregroundStyle(SjelText.secondary)
                        Text(suggestion.suggestedFilename)
                            .font(.caption.monospaced())
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                        Spacer()
                        Button("Copy Name", systemImage: "doc.on.doc") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(suggestion.suggestedFilename, forType: .string)
                        }
                        .controlSize(.small)
                        Button("Apply Export Name", systemImage: "checkmark.circle") {
                            customExportNames[range] = suggestion.suggestedFilename
                        }
                        .controlSize(.small)
                        .disabled(customExportNames[range] == suggestion.suggestedFilename)
                    }
                }

                HStack(spacing: 8) {
                    Text("Export filename:")
                        .font(.callout)
                        .foregroundStyle(SjelText.secondary)
                    TextField(defaultName, text: binding, prompt: Text(defaultName))
                        .textFieldStyle(.roundedBorder)
                        .font(.caption.monospaced())
                    if customExportNames[range] != nil {
                        Button("Reset") { customExportNames.removeValue(forKey: range) }
                            .controlSize(.small)
                    }
                }
            }
            .padding(2)
        }
    }

    private func preview(_ page: IntakePage, document: PDFDocument) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Page \(page.id) · \(page.source.rawValue)").font(.caption.weight(.medium))
            IntakePDFPageView(document: document, pageIndex: page.id - 1)
                .frame(minHeight: 245, maxHeight: .infinity)
            if !page.text.isEmpty {
                DisclosureGroup("Page text") {
                    ScrollView {
                        Text(page.text).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 94)
                    .font(.callout)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private static func label(_ range: ClosedRange<Int>) -> String {
        range.count == 1 ? "Page \(range.lowerBound)" : "Pages \(range.lowerBound)–\(range.upperBound)"
    }

    private func choose(_ mode: PickerMode) {
        picker = mode
        choosingFile = true
    }

    private struct LoadedDocument: @unchecked Sendable {
        let packet: PDFIntake
        let document: PDFDocument?
        let suggestions: [ProposedCut]
    }

    private func load(_ url: URL) {
        errorMessage = nil
        exported = nil
        packet = nil
        document = nil
        position = 1
        cuts = []
        hint = nil
        filingSuggestion = nil
        suggestingFiling = false
        customExportNames = [:]
        suggestions = []
        working = true
        Task {
            defer { working = false }
            do {
                let loaded = try await Task.detached(priority: .userInitiated) { () async throws -> LoadedDocument in
                    let next = try await PDFIntake.open(url)
                    let doc = PDFDocument(data: next.sourceBytes)
                    let cuts = FilingReview.cuts(in: next.pages)
                    return LoadedDocument(packet: next, document: doc, suggestions: cuts)
                }.value
                document = loaded.document
                suggestions = loaded.suggestions
                packet = loaded.packet
            } catch { errorMessage = error.localizedDescription }
        }
    }

    private func export(to folder: URL, addingOCR: Bool) {
        guard let packet else { return }
        errorMessage = nil
        exported = nil
        working = true
        let approvedCuts = cuts
        let appliedNames = customExportNames
        Task {
            defer { working = false }
            do {
                exported = try await Task.detached(priority: .userInitiated) {
                    let destination = try packet.export(cuts: approvedCuts, to: folder, addingOCR: addingOCR)
                    try DocumentExportNamer.applyCustomNames(appliedNames, in: destination)
                    return destination
                }.value
            } catch { errorMessage = error.localizedDescription }
        }
    }
}

private struct IntakePDFPageView: NSViewRepresentable {
    let document: PDFDocument
    let pageIndex: Int

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.displayMode = .singlePage
        view.displaysPageBreaks = false
        view.autoScales = true
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        if view.document !== document { view.document = document }
        if let page = document.page(at: pageIndex), view.currentPage !== page { view.go(to: page) }
    }
}
