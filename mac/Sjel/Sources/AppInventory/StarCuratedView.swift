import SjelKit
import SwiftUI

/// Groups repositories by purpose (technology area) so the owner can review what they chose,
/// what they use without a verdict, and what they starred without using.
/// All verdicts live in the vault notes; this view stores nothing.
struct StarCuratedView: View {
    enum Filter: String, CaseIterable, Identifiable {
        case all = "All"
        case chosen = "Chosen"
        case needsVerdict = "In Use, No Verdict"
        case starredNotUsed = "Starred, Not in Use"
        var id: String { rawValue }

        func keeps(_ repository: StarList.Repository) -> Bool {
            let hasVerdict = !repository.verdict.isEmpty || !repository.radar.isEmpty
            return switch self {
            case .all: true
            case .chosen: hasVerdict
            case .needsVerdict: repository.isUsed && !hasVerdict
            case .starredNotUsed: repository.isStarred && !repository.isUsed && !hasVerdict
            }
        }
    }

    static let defaultStarredLimit = 5

    let map: StarMap
    let search: String
    let selectRepository: (String) -> Void
    let openTechnology: (String) -> Void
    let addToRadar: (AddRadarItemSheet.Prefill) -> Void

    @State private var filter: Filter = .all
    @State private var expandedSections: Set<String> = []

    var body: some View {
        let matching = map.repositories.indices.filter { map.repositories[$0].matches(search) }
        let kept = matching.filter { filter.keeps(map.repositories[$0]) }
        let sections = Self.purposeGroups(indices: kept, in: map)

        VStack(alignment: .leading, spacing: SjelSpacing.m) {
            ScrollView(.horizontal) {
                GlassEffectContainer(spacing: 0) {
                    HStack(spacing: 6) {
                        ForEach(Filter.allCases) { item in
                            SjelChip(item.rawValue, count: "\(matching.count { item.keeps(map.repositories[$0]) })", isSelected: filter == item) {
                                filter = item
                            }
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            .scrollIndicators(.never)

            if sections.isEmpty {
                ContentUnavailableView("No repositories match", systemImage: "magnifyingglass",
                                       description: Text("Try another filter or clear the search field."))
                    .frame(maxWidth: .infinity, minHeight: 200)
            } else {
                ForEach(sections, id: \.title) { section in
                    sectionCard(section)
                }
            }
        }
    }

    private func sectionCard(_ section: PurposeGroup) -> some View {
        let isExpanded = expandedSections.contains(section.title) || filter == .starredNotUsed
        let visible = Self.visibleIndices(in: section, expanded: isExpanded)
        let hiddenCount = section.indices.count - visible.count
        return SjelCard {
            VStack(alignment: .leading, spacing: SjelSpacing.s) {
                Text("\(section.title) (\(section.indices.count))")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(SjelText.secondary)
                ForEach(visible, id: \.self) { index in
                    curatedRow(map.repositories[index], urgentCount: map.urgentFindingCount(for: index))
                    if index != visible.last || hiddenCount > 0 { Divider() }
                }
                if hiddenCount > 0 {
                    Button("Show \(hiddenCount) more") { expandedSections.insert(section.title) }
                        .buttonStyle(.sjelLink)
                        .font(.footnote)
                }
            }
        }
    }

    private func curatedRow(_ repository: StarList.Repository, urgentCount: Int) -> some View {
        HStack(alignment: .center, spacing: SjelSpacing.m) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Button(repository.shortName) { selectRepository(repository.name) }
                        .buttonStyle(.sjelLink)
                        .fontWeight(.medium)
                    if repository.isUsed { SjelStatusPill(text: "In use", tint: .green) }
                    if !repository.verdict.isEmpty {
                        SjelStatusPill(text: repository.verdict, tint: verdictTint(repository.verdict))
                    } else if !repository.radar.isEmpty {
                        SjelStatusPill(text: "Radar: \(repository.radar)", tint: .secondary)
                    } else if repository.isUsed {
                        SjelStatusPill(text: "No verdict", tint: .orange)
                    }
                    if urgentCount > 0 {
                        SjelStatusPill(text: "\(urgentCount) urgent", tint: .red)
                    }
                    if let reason = repository.maintenanceReason() {
                        SjelStatusPill(text: reason, tint: .secondary)
                    }
                }
                if !repository.description.isEmpty {
                    Text(repository.description)
                        .font(.footnote)
                        .foregroundStyle(SjelText.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: SjelSpacing.s)
            if !repository.technology.isEmpty {
                Button("Show in Stack") { openTechnology(repository.technology) }
                    .buttonStyle(.glass)
                    .fixedSize()
            } else if repository.radar.isEmpty, !repository.own {
                Button("Add to Radar…") {
                    addToRadar(.init(tool: repository.shortName,
                                     status: repository.isUsed ? "adopted" : "watching",
                                     url: repository.url?.absoluteString ?? ""))
                }
                .buttonStyle(.glass)
                .fixedSize()
            }
        }
        .padding(.vertical, 2)
    }

    private func verdictTint(_ verdict: String) -> Color {
        switch verdict {
        case "adopt": .green
        case "trial": .blue
        case "assess": .orange
        default: .secondary
        }
    }

    struct PurposeGroup: Equatable {
        let title: String
        let indices: [Int]
        let hasChosen: Bool
        let starredOnlyCount: Int
    }

    /// Shows all chosen and used items, plus at most `defaultStarredLimit` starred-only items unless expanded.
    static func visibleIndices(in section: PurposeGroup, expanded: Bool) -> [Int] {
        if expanded || section.starredOnlyCount <= defaultStarredLimit { return section.indices }
        let nonStarredOnly = section.indices.count - section.starredOnlyCount
        return Array(section.indices.prefix(nonStarredOnly + defaultStarredLimit))
    }

    /// Groups repositories by technology `area`. Repositories without a note inherit the most common area
    /// in their map group, or fall back to their map group title. Sections with a chosen tool come first.
    static func purposeGroups(indices: [Int], in map: StarMap) -> [PurposeGroup] {
        // Compute dominant area per map group from repositories that have a technology note with a known area.
        var groupArea: [Int: String] = [:]
        for group in map.groups {
            var counts: [String: Int] = [:]
            for member in group.members {
                let tech = map.repositories[member].technology
                if !tech.isEmpty, let area = map.technologyAreas[tech] {
                    counts[area, default: 0] += 1
                }
            }
            if let best = counts.sorted(by: { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }).first {
                groupArea[group.id] = best.key
            }
        }

        func rank(_ repo: StarList.Repository) -> Int {
            let hasVerdict = !repo.verdict.isEmpty || !repo.radar.isEmpty
            if hasVerdict { return 0 }
            if repo.isUsed { return 1 }
            return 2
        }

        var buckets: [String: [Int]] = [:]
        for index in indices {
            let repo = map.repositories[index]
            let title: String
            if !repo.technology.isEmpty, let area = map.technologyAreas[repo.technology] {
                title = area
            } else if !repo.technology.isEmpty {
                title = repo.technology
            } else if let group = map.group(of: index) {
                title = groupArea[group.id] ?? group.title
            } else {
                title = "Other"
            }
            buckets[title, default: []].append(index)
        }

        return buckets.map { title, members in
            let sorted = members.sorted { a, b in
                let first = map.repositories[a], second = map.repositories[b]
                let rA = rank(first), rB = rank(second)
                if rA != rB { return rA < rB }
                return first.shortName.localizedCaseInsensitiveCompare(second.shortName) == .orderedAscending
            }
            let hasChosen = sorted.contains { rank(map.repositories[$0]) == 0 }
            let starredOnly = sorted.count { rank(map.repositories[$0]) == 2 }
            return PurposeGroup(title: title, indices: sorted, hasChosen: hasChosen, starredOnlyCount: starredOnly)
        }
        .sorted { a, b in
            if a.title == "Other" || b.title == "Other" { return a.title != "Other" }
            if a.hasChosen != b.hasChosen { return a.hasChosen }
            if a.indices.count != b.indices.count { return a.indices.count > b.indices.count }
            return a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
        }
    }
}
