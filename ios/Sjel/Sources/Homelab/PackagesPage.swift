import SjelKit
import SwiftUI

/// Installed packages across projects and this Mac, with search and filters. One opens in place.
struct PackagesPage: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let model: SavedAnswerModel<HomelabTools>
    @State private var filter = HomelabTools.PackageFilter.all
    @State private var search = ""
    @State private var open: String?

    /// There can be hundreds. The search finds the others.
    private static let most = 50

    var body: some View {
        let all = model.answer?.packages, found = model.answer?.packages(search: search, filter: filter) ?? []
        SjelGroupPage(hour: TodayClock.hour) {
            AnswerLine(model: model)
            if let all {
                SjelGroup {
                    SjelGroupLine("Packages", systemImage: "shippingbox.fill", value: all.count.formatted())
                    SjelGroupLine("With findings", systemImage: "exclamationmark.shield.fill", value: all.count { $0.findings > 0 }.formatted())
                    SjelGroupLine("Undecided", systemImage: "questionmark.circle", value: all.count { $0.verdict.isEmpty }.formatted())
                }
                ScrollView(.horizontal) {
                    GlassEffectContainer(spacing: SjelSpacing.s) {
                        HStack(spacing: SjelSpacing.s) {
                            ForEach(HomelabTools.PackageFilter.allCases, id: \.self) { one in
                                SjelChip(one.rawValue.capitalized, isSelected: filter == one) { filter = one }
                            }
                        }
                    }
                }
                .scrollIndicators(.hidden).scrollClipDisabled()
                if found.isEmpty {
                    if search.isEmpty { ContentUnavailableView("No packages", systemImage: "shippingbox") } else { ContentUnavailableView.search(text: search) }
                } else {
                    SjelGroup {
                        ForEach(found.prefix(Self.most)) { one in
                            PackageRow(package: one, isOpen: open == one.id) {
                                withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .smooth(duration: 0.35)) { open = open == one.id ? nil : one.id }
                            }
                        }
                    }
                    if found.count > Self.most { Text("\(found.count - Self.most) more. Search to find them.").font(.subheadline).foregroundStyle(SjelText.secondary) }
                }
            } else if model.answer != nil {
                ContentUnavailableView("No packages", systemImage: "shippingbox", description: Text("The homelab has no list to show."))
            } else if model.problem == nil, model.hasServer {
                ProgressView().frame(maxWidth: .infinity).padding(.top, SjelSpacing.xl)
            }
        }
        .navigationTitle("Packages")
        .toolbarTitleDisplayMode(.inline)
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Name, kind or technology")
        .refreshable { await model.refresh() }
        .task { await model.refreshIfOld() }
    }
}

private struct PackageRow: View {
    let package: HomelabTools.Package
    let isOpen: Bool
    let toggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.s) {
            Button(action: toggle) {
                HStack(spacing: SjelSpacing.m) {
                    SjelGroupLine(package.name, detail: facts, value: package.findings > 0 ? sjelCount(package.findings, "finding") : nil)
                    SjelFold(isOpen: isOpen)
                }
                .contentShape(.rect)
            }
            .buttonStyle(SjelPress())
            .accessibilityElement(children: .combine)
            .accessibilityValue(isOpen ? "Open" : "Closed")
            .accessibilityIdentifier("sjel.package.\(package.name)")
            if isOpen { details.padding(.bottom, SjelSpacing.s).transition(.opacity) }
        }
    }

    private var facts: String {
        [package.kind, package.technology, package.uses.isEmpty ? "" : sjelCount(package.uses.count, "use")]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.s) {
            if !package.description.isEmpty { Text(package.description).font(.body) }
            let more = [package.verdict.capitalized, package.repository]
                .filter { !$0.isEmpty }
            if !more.isEmpty { Text(more.joined(separator: " · ")).font(.subheadline).foregroundStyle(SjelText.secondary) }
            if !package.uses.isEmpty {
                let uses = package.uses.prefix(4).map { $0.version.isEmpty ? $0.by : "\($0.by) \($0.version)" }.joined(separator: ", ")
                let extra = package.uses.count > 4 ? " and \(package.uses.count - 4) more" : ""
                Text("Used by \(uses)\(extra)").font(.subheadline).foregroundStyle(SjelText.secondary)
            }
            NavigationLink(value: LibraryPage.map("package:" + package.id)) {
                Label("Show on Map", systemImage: "point.3.connected.trianglepath.dotted")
            }
            .buttonStyle(.bordered).buttonBorderShape(.capsule)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
