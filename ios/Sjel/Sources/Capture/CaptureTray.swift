import Observation
import RoomsKit
import RoomsUI
import UIKit

/// The capture screen's photos from the shutter to the vault. The shell holds it, so recognition and saving go on
/// when the screen closes. `CaptureDraftStore` keeps it over a restart.
@MainActor @Observable
final class CaptureTray {
    struct Notice: Equatable {
        let text: String
        let isProblem: Bool
    }

    private(set) var drafts: [CaptureDraft] = []
    private(set) var items: [GearItem] = []
    /// How many rows the running save has finished.
    private(set) var saving: (done: Int, total: Int)?
    /// The result of the last save, or why a photo could not be kept.
    var notice: Notice?
    let store: CaptureDraftStore

    @ObservationIgnored private let recognizer: any PhotoRecognizing
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var matcher = ItemDuplicateMatcher(items: [])
    @ObservationIgnored private var loading: Task<Bool, Never>?
    @ObservationIgnored private var recognizing: Task<Void, Never>?
    @ObservationIgnored private var writing: Task<Void, Never>?
    @ObservationIgnored private var needsWrite = false
    /// Without the old rows, a write would replace them with an empty tray.
    @ObservationIgnored private var hasLoaded = false
    @ObservationIgnored private var unused: Set<String> = []

    private static let placeDefault = "capture.lastPlace", cutoutDefault = "capture.cutOutBackground"
    /// The longer side of the photo that recognition sees. Small print on a label needs more than a thumbnail.
    nonisolated private static let recognitionPixels = 2400

    init(store: CaptureDraftStore = .phone, recognizer: any PhotoRecognizing = VisionRecognizer(), defaults: UserDefaults = .standard) {
        self.store = store
        self.recognizer = recognizer
        self.defaults = defaults
        lastPlace = (defaults.data(forKey: Self.placeDefault)).flatMap { try? JSONDecoder().decode(CapturePlace.self, from: $0) } ?? CapturePlace()
        cutsOutBackground = defaults.object(forKey: Self.cutoutDefault) as? Bool ?? true
    }

    // MARK: Reading

    /// Reads the rows of the last time and the items for the duplicate search. The copy on the iPhone comes first.
    func open(_ gear: GearModel) async {
        await load()
        await gear.showCopy()
        use(gear.items)
        await gear.load()
        use(gear.items)
    }

    private func use(_ found: [GearItem]) {
        guard found != items else { return }
        items = found
        matcher = ItemDuplicateMatcher(items: found)
    }

    /// Runs once. A photo waits for it, or the restored rows would replace the new one.
    @discardableResult
    private func load() async -> Bool {
        if let loading { return await loading.value }
        let task = Task { [store] in
            do {
                drafts = try await store.load()
                hasLoaded = true
                recognize()
                return true
            } catch {
                notice = Notice(text: "The photos of the last time could not be read: \(error.localizedDescription)", isProblem: true)
                return false
            }
        }
        loading = task
        let isLoaded = await task.value
        if !isLoaded { loading = nil }
        return isLoaded
    }

    func draft(_ id: UUID) -> CaptureDraft? { drafts.first { $0.id == id } }

    func question(for draft: CaptureDraft) -> DuplicateQuestion? { CapturePlan.question(for: draft, in: drafts, matcher: matcher) }

    /// Ready without another look: no doubt about the photo and no open question.
    func isReady(_ draft: CaptureDraft) -> Bool { draft.isReady && question(for: draft) == nil }

    var readyIDs: Set<UUID> { Set(drafts.filter(isReady).map(\.id)) }
    var savableIDs: Set<UUID> { Set(drafts.filter { $0.recognition != nil && !$0.isSaving }.map(\.id)) }

    // MARK: Photos

    /// Keeps a photo, then looks at it in the background.
    func add(_ photo: Data) async { await add([photo], isDocument: false) }

    /// Keeps the pages of the document scanner as one row.
    func addDocument(_ pages: [Data]) async { await add(pages, isDocument: true) }

    private func add(_ photos: [Data], isDocument: Bool) async {
        let taken = Date.now
        let isLoaded = await load()
        do {
            var files: [String] = []
            for photo in photos { files.append(try await store.add(photo)) }
            // Without the old rows, the photo waits in the store and comes back with them.
            guard isLoaded, !files.isEmpty else { return }
            drafts.append(CaptureDraft(taken: taken, files: files, pagesOfDocument: isDocument))
            write()
            recognize()
        } catch {
            notice = Notice(text: "The photo was not kept: \(error.localizedDescription)", isProblem: true)
        }
    }

    /// One photo at a time, so a long series does not fill the memory.
    private func recognize() {
        guard recognizing == nil else { return }
        recognizing = Task(priority: .utility) {
            while let next = drafts.first(where: { $0.recognition == nil }) { await recognize(next) }
            recognizing = nil
        }
    }

    private func recognize(_ draft: CaptureDraft) async {
        let url = draft.photos.first.map { store.url($0.file) }
        let photo = await Task.detached(priority: .utility) { url.flatMap { PhotoFile.image(at: $0, maxPixels: Self.recognitionPixels) } }.value
        guard let photo else { return update(draft.id) { $0.finish(.nothing, suggestion: .init()) } }

        let (evidence, makeCutout) = await recognizer.analyze(photo)
        let (found, suggestion) = await PhotoClassifier.recognize(evidence, with: recognizer)
        var cutout: String?
        // With several objects, a cutout could remove the item that was meant.
        if found.kind == .item, found.parts.count == 1, let lifted = await makeCutout() {
            let data = await Task.detached(priority: .utility) { lifted.jpegData(compressionQuality: 0.9) }.value
            if let data { cutout = try? await store.add(data, isDerived: true) }
        }
        guard self.draft(draft.id) != nil else {
            if let cutout { unused.insert(cutout) }
            return write()
        }
        update(draft.id) {
            $0.finish(found, suggestion: suggestion, cutout: cutout)
            $0.usesCutout = cutout != nil && cutsOutBackground
        }
    }

    // MARK: Changes by the owner

    /// A row that is being saved does not change.
    func update(_ id: UUID, _ change: (inout CaptureDraft) -> Void) {
        guard let index = drafts.firstIndex(where: { $0.id == id }), !drafts[index].isSaving else { return }
        var draft = drafts[index]
        change(&draft)
        guard draft != drafts[index] else { return }
        drafts[index] = draft
        write()
    }

    func delete(_ ids: Set<UUID>) {
        let gone = drafts.filter { ids.contains($0.id) && !$0.isSaving }
        remove(gone)
        write()
    }

    private func remove(_ gone: [CaptureDraft]) {
        let ids = Set(gone.map(\.id))
        drafts.removeAll { ids.contains($0.id) }
        for index in drafts.indices where drafts[index].shelfDraft.map(ids.contains) == true { drafts[index].shelfDraft = nil }
        unused.formUnion(gone.flatMap(\.allFiles))
    }

    /// Joins rows that show the same thing. The first one keeps its values.
    func merge(_ ids: Set<UUID>) {
        let rows = drafts.filter { ids.contains($0.id) && !$0.isSaving }
        guard var first = rows.first, rows.count > 1 else { return }
        // An item gives a better name than its barcode or its receipt.
        let lead = rows.first { $0.kind == .item && !$0.nothingRecognized } ?? first
        first = lead
        for other in rows where other.id != lead.id { first.merge(other) }
        let merged = Set(rows.map(\.id)).subtracting([lead.id])
        if first.shelfDraft.map({ $0 == lead.id || merged.contains($0) }) == true { first.shelfDraft = nil }
        unused.formUnion(rows.filter { merged.contains($0.id) }.compactMap(\.cutout))
        drafts.removeAll { merged.contains($0.id) }
        for index in drafts.indices {
            if drafts[index].id == lead.id { drafts[index] = first }
            if drafts[index].shelfDraft.map(merged.contains) == true { drafts[index].shelfDraft = lead.id }
        }
        write()
    }

    /// Makes one row for each box of a shelf photo. The shelf row stays with the whole photo, and holds the new rows.
    func split(_ id: UUID, into boxes: [CGRect]) async {
        guard let shelf = draft(id), let file = shelf.photos.first?.file, !boxes.isEmpty else { return }
        let url = store.url(file)
        do {
            let crops = try await Task.detached(priority: .userInitiated) { try Self.crops(boxes, of: url) }.value
            var rows: [CaptureDraft] = []
            for crop in crops {
                var row = CaptureDraft(taken: shelf.taken, files: [try await store.add(crop, isDerived: true)])
                row.shelfDraft = id
                row.place.room = shelf.place.room
                rows.append(row)
            }
            guard let index = drafts.firstIndex(where: { $0.id == id }) else { return }
            drafts[index].didSplit()
            drafts.insert(contentsOf: rows, at: index + 1)
            write()
            recognize()
        } catch {
            notice = Notice(text: "The shelf photo was not split: \(error.localizedDescription)", isProblem: true)
        }
    }

    nonisolated static func crops(_ boxes: [CGRect], of url: URL) throws -> [Data] {
        // The decoded photo is upright, as the boxes are.
        guard let photo = PhotoFile.image(at: url, maxPixels: 8000)?.cgImage else { throw ScanError("The photo could not be read.") }
        return try boxes.map { box in
            let part = ShelfSplit.crop(box)
            let pixels = CGRect(x: part.minX * CGFloat(photo.width), y: part.minY * CGFloat(photo.height),
                                width: part.width * CGFloat(photo.width), height: part.height * CGFloat(photo.height)).integral
            guard let crop = photo.cropping(to: pixels), let data = UIImage(cgImage: crop).jpegData(compressionQuality: 0.9) else {
                throw ScanError("A part of the photo could not be cut out.")
            }
            return data
        }
    }

    // MARK: Room and shelf

    /// The choice of the last time. It is a suggestion and goes on a row only with a tap.
    private(set) var lastPlace: CapturePlace {
        didSet { defaults.set(try? JSONEncoder().encode(lastPlace), forKey: Self.placeDefault) }
    }

    var cutsOutBackground: Bool {
        didSet {
            defaults.set(cutsOutBackground, forKey: Self.cutoutDefault)
            for draft in drafts where draft.cutout != nil { update(draft.id) { $0.usesCutout = cutsOutBackground } }
        }
    }

    func setPlace(_ place: CapturePlace, on ids: Set<UUID>) {
        for id in ids {
            update(id) {
                $0.place = place
                if !place.shelf.isEmpty { $0.shelfDraft = nil }
                $0.problem = nil
            }
        }
        if !place.isEmpty { lastPlace = place }
    }

    /// Rooms of the items first, then the usual ones.
    var rooms: [String] {
        let known = Set(items.map(\.location) + drafts.map(\.place.room) + [lastPlace.room]).filter { !$0.isEmpty }
        return known.sorted() + RoomScanView.roomLabelPresets.filter { !known.contains($0) }
    }

    /// Items that hold others already, and items whose name says that they can.
    var shelves: [String] {
        let known = items.map(\.container) + items.map(\.name).filter(RoomObjectMatcher.isStorage) + drafts.map(\.place.shelf) + [lastPlace.shelf]
        return Set(known).filter { !$0.isEmpty }.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    func placeTitle(of draft: CaptureDraft) -> String {
        guard draft.hasPlace else { return "" }
        let shelf = draft.shelfDraft.flatMap { self.draft($0) }?.shownName
        return CapturePlace(room: draft.place.room, shelf: shelf ?? draft.place.shelf).title
    }

    // MARK: Saving

    /// Saves the rows one by one away from the main actor. A row that fails stays with its reason, and the others still save.
    func save(_ ids: Set<UUID>, to root: URL?, gear: GearModel, day: String = scanDay()) async {
        guard saving == nil else { return }
        guard let root else {
            notice = Notice(text: "Choose the vault folder first. The photos stay here.", isProblem: true)
            return
        }
        let order = CapturePlan.saveOrder(ids, in: drafts)
        guard !order.isEmpty else { return }
        let time = BackgroundTime("Save photos")
        defer { time.end() }
        notice = nil
        saving = (0, order.count)
        let files = VaultFiles(root: root)
        var saved: [SavedCapture] = [], problems: [String] = []
        for id in order {
            do {
                saved.append(try await save(id, to: files, gear: gear, day: day))
            } catch {
                problems.append(error.localizedDescription)
                if let index = drafts.firstIndex(where: { $0.id == id }) {
                    drafts[index].isSaving = false
                    drafts[index].problem = error.localizedDescription
                }
            }
            await writeNow()
            saving?.done += 1
        }
        saving = nil
        notice = Notice(text: Self.summary(saved: saved, problems: problems), isProblem: !problems.isEmpty)
        await open(gear)
    }

    private func save(_ id: UUID, to files: VaultFiles, gear: GearModel, day: String) async throws -> SavedCapture {
        guard let index = drafts.firstIndex(where: { $0.id == id }) else { throw ScanError("The photo is no longer in the tray.") }
        if let shelf = drafts[index].shelfDraft.flatMap({ draft($0) }) {
            throw ScanError("“\(shelf.shownName)” was not saved. Save the shelf first, or choose another one.")
        }
        drafts[index].problem = nil
        drafts[index].isSaving = true
        let draft = drafts[index], store = store
        await writeNow()
        let saved = try await Task.detached(priority: .userInitiated) {
            let saved = try await CaptureSaver.save(draft, photos: store.url, to: files, gear: gear, day: day)
            try files.verify(saved)
            return saved
        }.value
        // Its items name the shelf by the name that it got.
        let shelf = saved.item ?? ""
        for index in drafts.indices where drafts[index].shelfDraft == id {
            drafts[index].shelfDraft = nil
            drafts[index].place.shelf = shelf
        }
        remove(drafts.filter { $0.id == id })
        return saved
    }

    static func summary(saved: [SavedCapture], problems: [String]) -> String {
        let added = saved.count { !$0.isNew }, documents = saved.count { $0.item == nil }
        let parts = [(saved.count - added - documents, "new item", "new items"), (added, "existing item updated", "existing items updated"),
                     (documents, "document in the inbox", "documents in the inbox")]
            .filter { $0.0 > 0 }.map { "\($0.0) \($0.0 == 1 ? $0.1 : $0.2)" }
        var text = parts.isEmpty ? "" : "Saved: \(parts.formatted(.list(type: .and)))."
        if let first = problems.first { text += (text.isEmpty ? "" : " ") + "\(problems.count) not saved: \(first)" }
        return text
    }

    // MARK: Keeping the rows

    private func write() {
        needsWrite = true
        guard writing == nil else { return }
        writing = Task {
            while needsWrite { await writeOnce() }
            writing = nil
        }
    }

    /// Returns when the present rows are on disk.
    func writeNow() async {
        write()
        await writing?.value
    }

    private func writeOnce() async {
        needsWrite = false
        guard hasLoaded else { return }
        let files = unused
        do {
            try await store.save(drafts, removing: files)
            unused.subtract(files)
        } catch {
            notice = Notice(text: "The tray could not be kept: \(error.localizedDescription)", isProblem: true)
        }
    }

    /// Waits for the background work. For tests.
    func settle() async {
        while recognizing != nil || writing != nil {
            await recognizing?.value
            await writing?.value
        }
    }
}

/// Turns one row into files and an item. It runs off the main actor.
enum CaptureSaver {
    static func save(_ draft: CaptureDraft, photos url: (String) -> URL, to files: VaultFiles, gear: GearModel, day: String) async throws -> SavedCapture {
        let pages = draft.photos.filter(\.isPage).map { url($0.file) }
        var photos = draft.photos.filter { !$0.isPage }.map { url($0.file) }
        // The cutout comes last, because the gallery shows the newest file. The whole photo is saved too, because the tray has the only copy.
        if draft.usesCutout, let cutout = draft.cutout { photos.append(url(cutout)) }
        if case .existing(let name) = draft.answer {
            return try await files.saveItem(draft.newItem(), photos: photos, pages: pages, existing: name, day: day, gear: gear)
        }
        if draft.kind == .document { return try files.saveDocument(draft.shownName, pages: pages) }
        return try await files.saveItem(draft.newItem(), photos: photos, pages: pages, id: draft.id, day: day, gear: gear)
    }
}
