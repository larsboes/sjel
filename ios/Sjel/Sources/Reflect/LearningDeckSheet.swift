import LearningKit
import SjelKit
import SwiftUI

struct LearningDeckSheet: View {
    @Environment(Vault.self) var vault
    var store: ReflectStore
    @Environment(\.dismiss) private var dismiss

    @State private var filter: LearningCardFilter
    @State private var searchText = ""
    @State private var hideMastered = false
    @State private var showingAdd = false
    var onSelect: (VaultLearningCard) -> Void

    init(
        store: ReflectStore,
        initialFilter: LearningCardFilter = .all,
        onSelect: @escaping (VaultLearningCard) -> Void
    ) {
        self.store = store
        _filter = State(initialValue: initialFilter)
        self.onSelect = onSelect
    }

    private var visibleCards: [VaultLearningCard] {
        store.learningCards.filter { card in
            if hideMastered && store.masteredCardIDs.contains(card.id) { return false }
            guard filter.matches(card, isFavorite: store.favoriteCardIDs.contains(card.id)) else { return false }
            if searchText.trimmingCharacters(in: .whitespaces).isEmpty { return true }
            let q = searchText.lowercased()
            return card.title.lowercased().contains(q)
                || card.snippet.lowercased().contains(q)
                || (card.tag?.lowercased().contains(q) ?? false)
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    GlassEffectContainer { HStack(spacing: 8) {
                        ForEach(LearningCardFilter.allCases) { f in
                            SjelChip(f.rawValue, systemImage: f.systemImage, size: .compact, isSelected: filter == f) { filter = f }
                        }
                    } }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }

                if visibleCards.isEmpty {
                    ContentUnavailableView {
                        Label("No Matching Cards", systemImage: "rectangle.stack")
                    } description: {
                        Text("Try adjusting your search or filter.")
                    } actions: {
                        if filter != .all || !searchText.isEmpty || hideMastered {
                            Button("Reset Filter") {
                                filter = .all
                                searchText = ""
                                hideMastered = false
                            }
                            .buttonStyle(.glass)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    SjelForm(hour: TodayClock.hour) {
                        ForEach(visibleCards) { card in
                            let isFav = store.favoriteCardIDs.contains(card.id)
                            let isMastered = store.masteredCardIDs.contains(card.id)
                            Button {
                                onSelect(card)
                                dismiss()
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack(spacing: 6) {
                                        Label(card.kind.rawValue, systemImage: card.kind.systemImage)
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(card.kind.accentColor.adaptive)
                                        if let tag = card.tag, !tag.isEmpty {
                                            Text("· \(tag)")
                                                .font(.caption2)
                                                .foregroundStyle(SjelText.secondary)
                                        }
                                        Spacer()
                                        if isMastered {
                                            Image(systemName: "checkmark.circle.fill")
                                                .font(.caption)
                                                .foregroundStyle(Color(red: 0.52, green: 0.90, blue: 0.70).adaptive)
                                        }
                                        if isFav {
                                            Image(systemName: "heart.fill")
                                                .font(.caption)
                                                .foregroundStyle(Color(red: 0.95, green: 0.45, blue: 0.55).adaptive)
                                        }
                                    }
                                    Text(card.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text(card.snippet)
                                        .font(.caption)
                                        .foregroundStyle(SjelText.secondary)
                                        .lineLimit(2)
                                }
                                .padding(.vertical, 4)
                            }
                        }
                    }
                }
            }
            .sjelBackdrop(hour: TodayClock.hour)
            .searchable(text: $searchText, prompt: "Search words, quotes, concepts…")
            .navigationTitle("Study Deck")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        hideMastered.toggle()
                    } label: {
                        Image(systemName: hideMastered ? "eye.slash.fill" : "eye")
                    }
                    Button {
                        showingAdd = true
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(isPresented: $showingAdd) {
                AddLearningCardSheet(store: store)
                    .environment(vault)
            }
        }
    }
}
