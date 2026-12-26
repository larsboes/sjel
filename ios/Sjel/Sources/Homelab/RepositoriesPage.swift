import SjelKit
import SwiftUI

/// The repositories on GitHub: the owner's own, the starred ones and those that a project uses. One opens in place.
struct RepositoriesPage: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let model: SavedAnswerModel<HomelabTools>
    @State private var filter = HomelabTools.RepositoryFilter.all
    @State private var search = ""
    @State private var open: String?

    /// There can be hundreds. The search finds the others.
    private static let most = 50

    var body: some View {
        let all = model.answer?.repositories, found = model.answer?.repositories(search: search, filter: filter) ?? []
        SjelGroupPage(hour: TodayClock.hour) {
            AnswerLine(model: model)
            if let all {
                let own = all.filter(\.own), stars = own.reduce(0) { $0 + $1.stars }
                SjelGroup {
                    SjelGroupLine("Own repositories", detail: sjelCount(stars, "star"), systemImage: "person.fill", value: own.count.formatted())
                    SjelGroupLine("Starred", systemImage: "star.fill", value: all.count(where: \.starred).formatted())
                    SjelGroupLine("Used in projects", systemImage: "folder.fill", value: all.count { !$0.usedBy.isEmpty }.formatted())
                }
                ScrollView(.horizontal) {
                    GlassEffectContainer(spacing: SjelSpacing.s) {
                        HStack(spacing: SjelSpacing.s) {
                            ForEach(HomelabTools.RepositoryFilter.allCases, id: \.self) { one in
                                SjelChip(one.rawValue.capitalized, isSelected: filter == one) { filter = one }
                            }
                        }
                    }
                }
                .scrollIndicators(.hidden).scrollClipDisabled()
                if found.isEmpty {
                    if search.isEmpty { ContentUnavailableView("No repositories", systemImage: "book.closed") } else { ContentUnavailableView.search(text: search) }
                } else {
                    SjelGroup {
                        ForEach(found.prefix(Self.most)) { one in
                            RepositoryRow(repository: one, isOpen: open == one.name) {
                                withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .smooth(duration: 0.35)) { open = open == one.name ? nil : one.name }
                            }
                        }
                    }
                    if found.count > Self.most { Text("\(found.count - Self.most) more. Search to find them.").font(.subheadline).foregroundStyle(SjelText.secondary) }
                }
            } else if model.answer != nil {
                ContentUnavailableView("No repositories", systemImage: "book.closed", description: Text("The homelab has no list to show."))
            } else if model.problem == nil, model.hasServer {
                ProgressView().frame(maxWidth: .infinity).padding(.top, SjelSpacing.xl)
            }
        }
        .navigationTitle("GitHub")
        .toolbarTitleDisplayMode(.inline)
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Name, topic or language")
        .refreshable { await model.refresh() }
        .task { await model.refreshIfOld() }
    }
}

private struct RepositoryRow: View {
    @Environment(\.openURL) private var openURL
    let repository: HomelabTools.Repository
    let isOpen: Bool
    let toggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.s) {
            Button(action: toggle) {
                HStack(spacing: SjelSpacing.m) {
                    SjelGroupLine(repository.name, detail: facts)
                    SjelFold(isOpen: isOpen)
                }
                .contentShape(.rect)
            }
            .buttonStyle(SjelPress())
            .accessibilityElement(children: .combine)
            .accessibilityValue(isOpen ? "Open" : "Closed")
            .accessibilityIdentifier("sjel.repository.\(repository.name)")
            if isOpen { details.padding(.bottom, SjelSpacing.s).transition(.opacity) }
        }
    }

    private var facts: String {
        [repository.language, repository.stars > 0 ? sjelCount(repository.stars, "star") : "", repository.private ? "Private" : "", repository.archived ? "Archived" : ""]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.s) {
            if !repository.description.isEmpty { Text(repository.description).font(.body) }
            let more = [repository.verdict.capitalized, repository.radar.isEmpty ? "" : "Radar: \(repository.radar)",
                        repository.usedBy.isEmpty ? "" : "used by " + repository.usedBy.prefix(3).joined(separator: ", ") + (repository.usedBy.count > 3 ? " and \(repository.usedBy.count - 3) more" : "")]
                .filter { !$0.isEmpty }
            if !more.isEmpty { Text(more.joined(separator: " · ")).font(.subheadline).foregroundStyle(SjelText.secondary) }
            if let url = URL(string: "https://github.com/\(repository.name)") {
                Button("Open on GitHub", systemImage: "arrow.up.right") { openURL(url) }.buttonStyle(.bordered).buttonBorderShape(.capsule)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
