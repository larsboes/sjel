import CoreGraphics
import Foundation
import RoomsKit

/// What a photo shows. It decides where the photo is saved.
enum CaptureKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case item, shelf, document, code
    var id: Self { self }

    var title: String { rawValue.capitalized }
    var plural: String {
        switch self {
        case .item: "Items"
        case .shelf: "Shelves"
        case .document: "Documents"
        case .code: "Codes"
        }
    }
    var symbol: String {
        switch self {
        case .item: "cube"
        case .shelf: "books.vertical"
        case .document: "doc.text"
        case .code: "barcode"
        }
    }
}

/// The room and the shelf or box where an item is kept.
struct CapturePlace: Codable, Equatable, Hashable, Sendable {
    var room = ""
    /// The note name of the shelf.
    var shelf = ""
    var isEmpty: Bool { room.isEmpty && shelf.isEmpty }
    var title: String { [room, shelf].filter { !$0.isEmpty }.joined(separator: " › ") }
}

/// One row of the review tray: the photos of one thing, and what Sjel and the owner say about it.
struct CaptureDraft: Codable, Identifiable, Equatable, Sendable {
    struct Photo: Codable, Equatable, Sendable {
        /// The file name in `CaptureDraftStore`.
        let file: String
        /// A page of a document, which is saved as a PDF.
        var isPage = false
    }

    /// A field that recognition fills. An edit by the owner wins over a later result.
    enum Field: String, Codable, CaseIterable, Sendable {
        case name, category, brand, size, color, barcode

        var path: WritableKeyPath<CaptureDraft, String> & Sendable {
            switch self {
            case .name: \.name
            case .category: \.category
            case .brand: \.brand
            case .size: \.size
            case .color: \.color
            case .barcode: \.barcode
            }
        }
    }

    enum DuplicateAnswer: Codable, Equatable, Sendable {
        case new
        /// The name of the item note that gets the photos.
        case existing(String)
    }

    let id: UUID
    let taken: Date
    private(set) var photos: [Photo]
    private(set) var kind = CaptureKind.item
    private(set) var hasChosenKind = false
    /// Nil until the photo was looked at.
    private(set) var recognition: PhotoRecognition?
    /// Empty when nothing gave a name. `shownName` then has the date.
    var name = ""
    var category = "other"
    var status = "owned"
    var brand = ""
    var size = ""
    var color = ""
    var summary = ""
    var barcode = ""
    var place = CapturePlace()
    /// The tray row of the shelf that holds this item. The name of that row can still change.
    var shelfDraft: UUID?
    /// The first photo without its background, as a file in the store.
    var cutout: String?
    var usesCutout = false
    var answer: DuplicateAnswer?
    /// The owner's own check mark. Nil leaves it to the recognition.
    var isChecked: Bool?
    /// Why the last save failed.
    var problem: String?
    /// Set while the save runs. After a restart it shows that the save may be done already.
    var isSaving = false
    private(set) var edited: Set<Field> = []

    init(id: UUID = UUID(), taken: Date = .now, files: [String], pagesOfDocument: Bool = false) {
        self.id = id
        self.taken = taken
        photos = files.map { Photo(file: $0, isPage: pagesOfDocument) }
        if pagesOfDocument {
            kind = .document
            hasChosenKind = true
            isChecked = true
        }
    }

    var datedName: String { "\(kind.title) \(scanStamp(taken).replacingOccurrences(of: "_", with: " "))" }
    /// The name that a save uses. It never needs typing.
    var shownName: String { Vault.sanitizeFilename(name, fallback: datedName) }
    /// A document in the inbox is a PDF without a note, so nothing could hold its room.
    var hasPlace: Bool { if case .existing = answer { true } else { kind != .document } }
    var allFiles: [String] { photos.map(\.file) + [cutout].compactMap(\.self) }
    /// The file that the row shows and the save stores first.
    var leadFile: String? { (usesCutout ? cutout : nil) ?? photos.first?.file }
    var nothingRecognized: Bool { recognition?.kind == nil && recognition != nil && edited.isEmpty && !hasChosenKind && isChecked == nil }

    /// Ready to save without another look: checked by the owner, or recognized without doubt.
    var isReady: Bool { recognition != nil && !isSaving && (isChecked ?? (recognition?.isSure ?? false)) }

    // MARK: Changes

    /// A change by the owner. A control that writes its old value back is not an edit.
    mutating func edit(_ field: Field, _ value: String) {
        guard self[keyPath: field.path] != value else { return }
        self[keyPath: field.path] = value
        edited.insert(field)
        if field == .name || field == .barcode { answer = nil }
        // The owner named it, so it needs no second look.
        if field == .name { isChecked = true }
        problem = nil
    }

    /// A choice by the owner. A later result does not change it.
    mutating func choose(_ kind: CaptureKind) {
        setKind(kind)
        hasChosenKind = true
        isChecked = true
    }

    mutating func setKind(_ kind: CaptureKind) {
        guard kind != self.kind else { return }
        // Pages that came from a merged receipt stay pages, unless the whole row was the document.
        if kind == .document || self.kind == .document {
            for index in photos.indices { photos[index].isPage = kind == .document }
        }
        self.kind = kind
        answer = nil
        problem = nil
    }

    /// The items of the shelf have rows of their own now.
    mutating func didSplit() {
        choose(.shelf)
        recognition?.parts = []
    }

    /// Fills the fields that the owner did not edit. The kind of a scanned document stays.
    mutating func finish(_ found: PhotoRecognition, suggestion: GearItemAnalyzer.Suggestion, cutout: String? = nil) {
        recognition = found
        if let kind = found.kind, !hasChosenKind { setKind(kind) }
        let values: [Field: String] = [
            .name: suggestion.name, .category: suggestion.category, .brand: suggestion.brand,
            .size: suggestion.size, .color: suggestion.color, .barcode: found.barcode,
        ]
        for (field, value) in values where !edited.contains(field) { self[keyPath: field.path] = value }
        summary = suggestion.summary
        self.cutout = cutout
    }

    /// Takes the photos of `other` and the values that this row does not have. A document in it becomes document pages.
    mutating func merge(_ other: CaptureDraft) {
        photos += other.photos.map { Photo(file: $0.file, isPage: kind == .document || $0.isPage) }
        if name.isEmpty { name = other.kind == .document && kind != .document ? "" : other.name }
        if category == "other" { category = other.category }
        for field in [Field.brand, .size, .color, .barcode] where self[keyPath: field.path].isEmpty {
            self[keyPath: field.path] = other[keyPath: field.path]
        }
        if place.isEmpty { place = other.place }
        shelfDraft = shelfDraft ?? other.shelfDraft
        edited.formUnion(other.edited)
        hasChosenKind = hasChosenKind || other.hasChosenKind
        answer = answer ?? other.answer
        problem = nil
        // A photo of an item and a photo of its code are an item.
        if kind == .code, other.kind == .item || other.kind == .shelf { kind = other.kind }
    }

    func newItem() -> NewItem {
        // The suggested sentence repeats the suggested name, so it does not fit another one.
        let summary = edited.contains(.name) || status != "owned" ? "" : summary
        return NewItem(name: shownName, status: status, category: category, summary: summary, brand: brand, size: size, color: color,
                       barcode: barcode, location: place.room, container: place.shelf)
    }
}

/// A question that the owner has to answer before the row is ready.
enum DuplicateQuestion: Equatable {
    /// An item note that could be the same thing, and why.
    case item(String, ItemDuplicate.Reason)
    /// An earlier row of the tray that could show the same thing.
    case row(UUID, name: String)
}

/// Decisions over the whole tray. No UI and no files.
enum CapturePlan {
    static func question(for draft: CaptureDraft, in drafts: [CaptureDraft], matcher: ItemDuplicateMatcher) -> DuplicateQuestion? {
        guard draft.answer == nil, draft.recognition != nil, draft.kind != .document else { return nil }
        let earlier = drafts.prefix { $0.id != draft.id }.first { other in
            guard other.kind != .document, other.recognition != nil else { return false }
            // Two items on one shelf photo are two items.
            if let shelf = draft.shelfDraft, shelf == other.shelfDraft { return false }
            if !draft.barcode.isEmpty, !other.barcode.isEmpty { return draft.barcode == other.barcode }
            return !draft.name.isEmpty && ItemDuplicateMatcher.sameName(draft.name, other.name)
        }
        if let earlier { return .row(earlier.id, name: earlier.shownName) }
        guard !draft.name.isEmpty || !draft.barcode.isEmpty else { return nil }
        return matcher.matches(name: draft.name, brand: draft.brand, color: draft.color, barcode: draft.barcode, limit: 1)
            .first.map { .item($0.item.name, $0.reason) }
    }

    struct Group: Identifiable, Equatable {
        let title: String
        let symbol: String
        let ids: [UUID]
        var id: String { title }
    }

    /// The sections of the tray, in the order of `CaptureKind`. Photos without a result come first, because they need the owner.
    static func groups(_ drafts: [CaptureDraft]) -> [Group] {
        let pending = drafts.filter { $0.recognition == nil }, unknown = drafts.filter(\.nothingRecognized)
        let rest = drafts.filter { $0.recognition != nil && !$0.nothingRecognized }
        let kinds = CaptureKind.allCases.map { kind in Group(title: kind.plural, symbol: kind.symbol, ids: rest.filter { $0.kind == kind }.map(\.id)) }
        return ([
            Group(title: "Looking", symbol: "eye", ids: pending.map(\.id)),
            Group(title: "Not Recognized", symbol: "questionmark.circle", ids: unknown.map(\.id)),
        ] + kinds).filter { !$0.ids.isEmpty }
    }

    /// The rows to save, shelves first, so an item can name its shelf. A shelf joins when one of its items is saved.
    static func saveOrder(_ ids: Set<UUID>, in drafts: [CaptureDraft]) -> [UUID] {
        let chosen = drafts.filter { ids.contains($0.id) && $0.recognition != nil && !$0.isSaving }
        let shelves = Set(chosen.compactMap(\.shelfDraft))
        let first = drafts.filter { shelves.contains($0.id) }.map(\.id)
        return first + chosen.map(\.id).filter { !shelves.contains($0) }
    }
}

/// Finds the separate items in a photo of a shelf. The boxes are shares of the photo, from its top left corner.
enum ShelfSplit {
    static let area = 0.012...0.75
    static let limit = 24
    /// Two boxes that share this much of the smaller one are the same item.
    static let overlap = 0.6
    static let margin = 0.03

    static func items(in boxes: [CGRect]) -> [CGRect] {
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        let fitting = boxes.map { $0.intersection(unit) }.filter { !$0.isNull && area.contains($0.width * $0.height) }
        // A box around several others is the shelf itself.
        let single = fitting.filter { box in fitting.count { $0 != box && box.contains(CGPoint(x: $0.midX, y: $0.midY)) } < 2 }
        var kept: [CGRect] = []
        for box in single.sorted(by: { $0.width * $0.height > $1.width * $1.height }) {
            let isKnown = kept.contains { other in
                let common = other.intersection(box)
                return !common.isNull && common.width * common.height >= overlap * box.width * box.height
            }
            if !isKnown { kept.append(box) }
        }
        return readingOrder(Array(kept.prefix(limit)))
    }

    /// Board by board from the top, then from the left.
    static func readingOrder(_ boxes: [CGRect]) -> [CGRect] {
        var rows: [[CGRect]] = []
        for box in boxes.sorted(by: { $0.midY < $1.midY }) {
            if let first = rows.last?.first, box.midY < first.maxY { rows[rows.count - 1].append(box) } else { rows.append([box]) }
        }
        return rows.flatMap { $0.sorted { $0.minX < $1.minX } }
    }

    /// The part to cut out, with a small margin so that the item is not clipped.
    static func crop(_ box: CGRect) -> CGRect {
        box.insetBy(dx: -margin, dy: -margin).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }
}
