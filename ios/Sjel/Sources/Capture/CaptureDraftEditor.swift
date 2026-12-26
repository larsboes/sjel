import SjelKit
import SwiftUI

/// Every value of one tray row. Nothing here is required.
struct CaptureDraftEditor: View {
    @Environment(\.dismiss) private var dismiss
    let tray: CaptureTray
    let id: UUID
    @State private var isChoosingPlace = false
    @State private var isChoosingItem = false
    @State private var isSplitting = false
    @State private var isDeleting = false

    var body: some View {
        Form {
            if let draft = tray.draft(id) { content(draft) }
        }
        .scrollContentBackground(.hidden)
        .background(SjelSurface.canvas)
        .navigationTitle("Details")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $isChoosingPlace) { PlacePicker(tray: tray, ids: [id]) }
        .sheet(isPresented: $isChoosingItem) {
            ExistingItemPicker(items: tray.items.map(\.name)) { name in tray.update(id) { $0.answer = .existing(name); $0.isChecked = true } }
        }
        .sheet(isPresented: $isSplitting) { ShelfSplitView(tray: tray, id: id) }
        .confirmationDialog("Delete this photo?", isPresented: $isDeleting, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { tray.delete([id]) }
        } message: {
            Text("It is only in this tray, not in Photos or the vault.")
        }
        // A merge, a save or a delete can remove the row.
        .onChange(of: tray.draft(id) == nil) { _, isGone in if isGone { dismiss() } }
    }

    @ViewBuilder private func content(_ draft: CaptureDraft) -> some View {
        Section {
            ScrollView(.horizontal) {
                HStack(spacing: SjelSpacing.s) {
                    ForEach(Array(draft.photos.enumerated()), id: \.element.file) { index, photo in
                        DraftPhoto(file: index == 0 ? draft.leadFile : photo.file, store: tray.store, pixels: 1200, isFitted: true)
                            .frame(minWidth: 120).frame(height: 240).clipShape(.rect(cornerRadius: SjelRadius.inset))
                    }
                }
            }
            .defaultScrollAnchor(.center, for: .alignment)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(sjelCount(draft.photos.count, "photo"))
            if draft.cutout != nil {
                Toggle("Cut Out Background", isOn: Binding { draft.usesCutout } set: { value in tray.update(id) { $0.usesCutout = value } })
            }
        } footer: {
            if draft.nothingRecognized { Text("Nothing was recognized in this photo. Choose what it shows, or save it with its dated name.") }
        }
        Section {
            Picker("Kind", selection: Binding { draft.kind } set: { kind in tray.update(id) { $0.choose(kind) } }) {
                ForEach(CaptureKind.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
            }
            TextField("Name", text: field(.name), prompt: Text(draft.datedName), axis: .vertical).accessibilityIdentifier("capture.name")
            if draft.kind != .document {
                Picker("Category", selection: field(.category)) {
                    ForEach(GearItemAnalyzer.categories, id: \.self) { Text($0.capitalized).tag($0) }
                }
                Picker("Status", selection: Binding { draft.status } set: { value in tray.update(id) { $0.status = value } }) {
                    Text("Owned").tag("owned")
                    Text("Wishlist").tag("wishlist")
                }
            }
        } footer: {
            if draft.kind == .document, draft.answer == nil { Text("Saved as a PDF in \(VaultFiles.documentInbox).") }
        }
        Section {
            if draft.hasPlace {
                Button { isChoosingPlace = true } label: {
                    LabeledContent("Room and Shelf", value: tray.placeTitle(of: draft).isEmpty ? "None" : tray.placeTitle(of: draft))
                }
                .foregroundStyle(.primary)
            }
            if case .existing(let name) = draft.answer {
                LabeledContent("Goes into", value: name)
                Button("Save as a New Item Instead") { tray.update(id) { $0.answer = .new } }
            } else {
                Button("Add to Existing Item…") { isChoosingItem = true }
            }
            if draft.kind != .document { Button("Split into Items…") { isSplitting = true } }
        }
        if draft.kind != .document {
            Section("More") {
                detail("Brand", .brand)
                detail("Size", .size)
                detail("Color", .color)
                detail("Code", .barcode)
            }
        }
        Section { Button("Delete", role: .destructive) { isDeleting = true } }
    }

    private func detail(_ title: String, _ name: CaptureDraft.Field) -> some View {
        LabeledContent(title) { TextField(title, text: field(name), prompt: Text("None")).multilineTextAlignment(.trailing) }
    }

    private func field(_ field: CaptureDraft.Field) -> Binding<String> {
        Binding { tray.draft(id)?[keyPath: field.path] ?? "" } set: { value in tray.update(id) { $0.edit(field, value) } }
    }
}

/// Sets the room and the shelf of one or more rows.
struct PlacePicker: View {
    @Environment(\.dismiss) private var dismiss
    let tray: CaptureTray
    let ids: Set<UUID>
    @State private var place = CapturePlace()

    var body: some View {
        NavigationStack {
            Form {
                if !tray.lastPlace.isEmpty {
                    Section("Last time") {
                        Button(tray.lastPlace.title) { save(tray.lastPlace) }
                    }
                }
                choices("Room", $place.room, known: tray.rooms, new: "Another room")
                choices("Shelf or box", $place.shelf, known: tray.shelves, new: "Another shelf")
            }
            .navigationTitle(ids.count == 1 ? "Room and Shelf" : "Room and Shelf for \(ids.count)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Apply") { save(place) }.accessibilityIdentifier("capture.place.apply") }
            }
        }
        .onAppear { if ids.count == 1, let id = ids.first, let draft = tray.draft(id) { place = draft.place } }
    }

    private func choices(_ title: String, _ value: Binding<String>, known: [String], new: String) -> some View {
        Section(title) {
            Picker(title, selection: value) {
                Text("None").tag("")
                ForEach(known, id: \.self) { Text($0).tag($0) }
                if !value.wrappedValue.isEmpty, !known.contains(value.wrappedValue) { Text(value.wrappedValue).tag(value.wrappedValue) }
            }
            TextField(new, text: value)
        }
    }

    private func save(_ choice: CapturePlace) {
        // The shelf becomes a link, so it needs a name that a note can have.
        tray.setPlace(CapturePlace(room: choice.room.trimmingCharacters(in: .whitespaces), shelf: Vault.sanitizeFilename(choice.shelf, fallback: "")), on: ids)
        dismiss()
    }
}

struct ExistingItemPicker: View {
    @Environment(\.dismiss) private var dismiss
    let items: [String]
    let choose: (String) -> Void
    @State private var search = ""

    var body: some View {
        NavigationStack {
            List(items.filter { search.isEmpty || $0.localizedCaseInsensitiveContains(search) }, id: \.self) { item in
                Button(item) {
                    choose(item)
                    dismiss()
                }
                .foregroundStyle(.primary)
            }
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Find an item")
            .navigationTitle("Add to Item")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}

/// Shows the items that were found in a photo. A tap leaves one out or adds one, and a drag moves it.
struct ShelfSplitView: View {
    private struct Part: Identifiable {
        let id = UUID()
        var box: CGRect
        var isIncluded = true
    }

    @Environment(\.dismiss) private var dismiss
    let tray: CaptureTray
    let id: UUID
    @State private var parts: [Part] = []
    @State private var photo: UIImage?
    /// The box when the drag started.
    @State private var dragged: (id: UUID, box: CGRect)?

    private static let newSize = 0.24, minimumSize = 0.06

    var body: some View {
        NavigationStack {
            VStack(spacing: SjelSpacing.m) {
                Text(parts.isEmpty ? "Tap each item to mark it." : "Tap a box to leave it out. Tap elsewhere to add one. Drag to move, or pull the corner.")
                    .font(.subheadline).foregroundStyle(SjelText.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                if let photo {
                    Image(uiImage: photo).resizable().scaledToFit()
                        .overlay { GeometryReader { area in boxes(in: area.size) } }
                        .frame(maxHeight: .infinity)
                } else {
                    ProgressView().frame(maxHeight: .infinity)
                }
                Button("Add a Box", systemImage: "plus") { add(at: CGPoint(x: 0.5, y: 0.5)) }.buttonStyle(.glass)
            }
            .padding(SjelSpacing.l)
            .background(SjelSurface.canvas)
            .navigationTitle("Split into Items")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Split \(included.count)") {
                        let boxes = included
                        Task { await tray.split(id, into: boxes) }
                        dismiss()
                    }
                    .disabled(included.isEmpty)
                    .accessibilityIdentifier("capture.split")
                }
            }
        }
        .interactiveDismissDisabled()
        .task {
            guard let draft = tray.draft(id), let file = draft.photos.first?.file else { return dismiss() }
            parts = (draft.recognition?.parts ?? []).map { Part(box: $0) }
            let url = tray.store.url(file)
            photo = await Task.detached { PhotoFile.image(at: url, maxPixels: 1600) }.value
        }
    }

    private var included: [CGRect] { ShelfSplit.readingOrder(parts.filter(\.isIncluded).map(\.box)) }

    private func add(at point: CGPoint) {
        let size = Self.newSize
        parts.append(Part(box: CGRect(x: min(max(point.x - size / 2, 0), 1 - size), y: min(max(point.y - size / 2, 0), 1 - size), width: size, height: size)))
    }

    private func boxes(in size: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            Color.clear.contentShape(.rect)
                .onTapGesture { point in add(at: CGPoint(x: point.x / size.width, y: point.y / size.height)) }
                .accessibilityHidden(true)
            ForEach(Array(parts.enumerated()), id: \.element.id) { index, part in
                let shape = RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous)
                shape.fill(Color.accentColor.opacity(part.isIncluded ? 0.18 : 0.001))
                    .strokeBorder(part.isIncluded ? AnyShapeStyle(.white) : AnyShapeStyle(.white.opacity(0.5)), style: StrokeStyle(lineWidth: 3, dash: part.isIncluded ? [] : [6]))
                    .shadow(radius: 2)
                    .overlay(alignment: .topLeading) {
                        Image(systemName: part.isIncluded ? "checkmark.circle.fill" : "circle").font(.title3)
                            .dynamicTypeSize(.large).foregroundStyle(.white, Color.accentColor).padding(4)
                    }
                    .overlay(alignment: .bottomTrailing) {
                        Circle().fill(.white).frame(width: 16, height: 16).frame(width: 36, height: 36).contentShape(.rect).offset(x: 10, y: 10)
                            .gesture(drag(part, in: size, resizes: true))
                    }
                    .contentShape(shape)
                    .onTapGesture { parts[index].isIncluded.toggle() }
                    .gesture(drag(part, in: size, resizes: false))
                    .frame(width: part.box.width * size.width, height: part.box.height * size.height)
                    .offset(x: part.box.minX * size.width, y: part.box.minY * size.height)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Item \(index + 1)")
                    .accessibilityValue(part.isIncluded ? "Included" : "Left out")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { parts[index].isIncluded.toggle() }
            }
        }
    }

    private func drag(_ part: Part, in size: CGSize, resizes: Bool) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                guard let index = parts.firstIndex(where: { $0.id == part.id }) else { return }
                if dragged?.id != part.id { dragged = (part.id, parts[index].box) }
                guard var box = dragged?.box else { return }
                let x = value.translation.width / size.width, y = value.translation.height / size.height
                if resizes {
                    box.size = CGSize(width: min(max(box.width + x, Self.minimumSize), 1 - box.minX), height: min(max(box.height + y, Self.minimumSize), 1 - box.minY))
                } else {
                    box.origin = CGPoint(x: min(max(box.minX + x, 0), 1 - box.width), y: min(max(box.minY + y, 0), 1 - box.height))
                }
                parts[index].box = box
                parts[index].isIncluded = true
            }
            .onEnded { _ in dragged = nil }
    }
}
