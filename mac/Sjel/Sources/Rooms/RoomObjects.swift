import Foundation
import RoomsKit
import SjelKit

/// Lets files that read other notes, such as Today's tasks, use the reader without importing `RoomsKit`.
typealias Frontmatter = RoomsKit.Frontmatter

enum ItemLink {
    /// The values that link an item to a scan object: `location` names the flat note, and `scan_object` is
    /// `<flat>/<stamp>/<object id>`. Without an object, the link goes and the location stays.
    static func values(flat: String, stamp: String, object: ScanObject?) -> [String: RecordValue] {
        guard let object else { return ["scan_object": ""] }
        return ["location": .text("[[Areas/Housing/\(flat)/\(flat)|\(flat)]]"), "scan_object": .text("\(flat)/\(stamp)/\(object.id)")]
    }
}

/// Proposes 1-to-1 re-links for Vault items that were linked to an earlier scan of the same flat,
/// so rescanning a room upgrades the flat model without losing your furniture inventory links.
struct LinkCarryOverProposal: Identifiable, Sendable, Equatable {
    let item: GearItem
    let previousScanStamp: String
    let targetObject: ScanObject
    let differenceCM: Int
    var id: String { "\(item.id)->\(targetObject.id)" }
}

enum RoomLinkMigrator {
    static func proposals(
        flat: String,
        newStamp: String,
        newObjects: [ScanObject],
        items: [GearItem]
    ) -> [LinkCarryOverProposal] {
        let flatPrefix = "\(flat)/"
        let currentPrefix = "\(flat)/\(newStamp)/"
        let alreadyLinkedObjectIDs = Set(
            items.compactMap { item -> String? in
                guard let key = item.scanObject, key.hasPrefix(currentPrefix) else { return nil }
                return String(key.dropFirst(currentPrefix.count))
            }
        )

        let candidates = items.filter { item in
            guard let key = item.scanObject, key.hasPrefix(flatPrefix), !key.hasPrefix(currentPrefix) else {
                return false
            }
            return true
        }
        guard !candidates.isEmpty else { return [] }

        let availableObjects = newObjects.filter {
            !alreadyLinkedObjectIDs.contains($0.id) && !RoomObjectMatcher.fittings.contains($0.category)
        }
        guard !availableObjects.isEmpty else { return [] }

        // Build all candidate (item, object) scores and greedily assign best 1-to-1 pairs.
        struct ScoredPair {
            let item: GearItem
            let previousStamp: String
            let object: ScanObject
            let rawDiffCM: Int
            let effectiveScore: Int
        }

        var scored: [ScoredPair] = []
        for item in candidates {
            guard let key = item.scanObject else { continue }
            let parts = key.split(separator: "/", maxSplits: 2)
            let prevStamp = parts.count >= 2 ? String(parts[1]) : ""
            let prevObjID = parts.count >= 3 ? String(parts[2]) : ""
            let prevCategory = prevObjID.components(separatedBy: CharacterSet.decimalDigits).first?.lowercased() ?? ""

            for obj in availableObjects {
                let words = RoomObjectMatcher.hints[obj.category] ?? []
                let nameHint = words.contains { item.name.localizedCaseInsensitiveContains($0) }
                let samePrevCategory = !prevCategory.isEmpty && prevCategory.contains(obj.category.lowercased())

                let rawDiff: Int
                if let w = item.widthCM, let d = item.depthCM {
                    let seen = [obj.widthCM, obj.depthCM].sorted()
                    let known = [w, d].sorted()
                    var diff = abs(seen[0] - known[0]) + abs(seen[1] - known[1])
                    if let h = item.heightCM { diff += abs(obj.heightCM - h) / 2 }
                    rawDiff = diff
                } else if samePrevCategory || nameHint {
                    rawDiff = 25
                } else {
                    continue
                }

                // Require reasonable plausibility (<= 90 cm total footprint/height error).
                guard rawDiff <= 90 else { continue }
                let bonus = (samePrevCategory ? 50 : 0) + (nameHint ? 35 : 0)
                scored.append(ScoredPair(
                    item: item,
                    previousStamp: prevStamp,
                    object: obj,
                    rawDiffCM: rawDiff,
                    effectiveScore: rawDiff - bonus
                ))
            }
        }

        scored.sort { $0.effectiveScore < $1.effectiveScore }
        var usedItems = Set<String>()
        var usedObjects = Set<String>()
        var result: [LinkCarryOverProposal] = []
        for pair in scored {
            guard usedItems.insert(pair.item.id).inserted,
                  usedObjects.insert(pair.object.id).inserted else { continue }
            result.append(LinkCarryOverProposal(
                item: pair.item,
                previousScanStamp: pair.previousStamp,
                targetObject: pair.object,
                differenceCM: pair.rawDiffCM
            ))
        }
        return result.sorted { $0.item.name.localizedCaseInsensitiveCompare($1.item.name) == .orderedAscending }
    }
}

/// Pure-Swift diff between an older scan and a newer scan of the same flat.
struct RoomScanDiff: Sendable, Equatable {
    let olderTitle: String
    let newerTitle: String
    let wallDelta: Int
    let doorDelta: Int
    let windowDelta: Int
    let areaDeltaSqM: Double?
    let addedObjects: [ScanObject]
    let removedObjects: [ScanObject]
    let matchedCount: Int

    var isEmpty: Bool {
        wallDelta == 0 && doorDelta == 0 && windowDelta == 0 && addedObjects.isEmpty && removedObjects.isEmpty
    }

    static func compare(
        olderTitle: String,
        olderSummary: (walls: Int, doors: Int, windows: Int, areaSqM: Double?)?,
        olderObjects: [ScanObject],
        newerTitle: String,
        newerSummary: (walls: Int, doors: Int, windows: Int, areaSqM: Double?)?,
        newerObjects: [ScanObject]
    ) -> RoomScanDiff {
        var remainingOld = olderObjects
        var added: [ScanObject] = []
        var matched = 0

        for obj in newerObjects {
            let newFootprint = [obj.widthCM, obj.depthCM].sorted()
            if let matchIdx = remainingOld.indices.min(by: { a, b in
                let oa = remainingOld[a], ob = remainingOld[b]
                let sa = (oa.category == obj.category ? 0 : 1000) + footprintDiff(oa, newFootprint)
                let sb = (ob.category == obj.category ? 0 : 1000) + footprintDiff(ob, newFootprint)
                return sa < sb
            }) {
                let candidate = remainingOld[matchIdx]
                if candidate.category == obj.category && footprintDiff(candidate, newFootprint) <= 45 {
                    remainingOld.remove(at: matchIdx)
                    matched += 1
                    continue
                }
            }
            added.append(obj)
        }

        let areaDelta: Double? = if let oldA = olderSummary?.areaSqM, let newA = newerSummary?.areaSqM {
            newA - oldA
        } else {
            nil
        }

        return RoomScanDiff(
            olderTitle: olderTitle,
            newerTitle: newerTitle,
            wallDelta: (newerSummary?.walls ?? 0) - (olderSummary?.walls ?? 0),
            doorDelta: (newerSummary?.doors ?? 0) - (olderSummary?.doors ?? 0),
            windowDelta: (newerSummary?.windows ?? 0) - (olderSummary?.windows ?? 0),
            areaDeltaSqM: areaDelta,
            addedObjects: added,
            removedObjects: remainingOld,
            matchedCount: matched
        )
    }

    private static func footprintDiff(_ obj: ScanObject, _ sortedFootprint: [Int]) -> Int {
        let f = [obj.widthCM, obj.depthCM].sorted()
        return abs(f[0] - sortedFootprint[0]) + abs(f[1] - sortedFootprint[1])
    }
}

extension ScanObject {
    /// Extracts a human-readable room label from multi-room object IDs like `living-room-Sofa0` -> `"Living Room"`.
    /// Returns `nil` for single-room IDs like `Sofa0`.
    var roomGroupLabel: String? {
        guard let lastDash = id.lastIndex(of: "-") else { return nil }
        let suffix = id[id.index(after: lastDash)...]
        guard suffix.lowercased().hasPrefix(category.lowercased()) else { return nil }
        let prefix = String(id[..<lastDash])
        guard !prefix.isEmpty else { return nil }
        return prefix
            .split(separator: "-")
            .map { part in
                let s = String(part)
                return s.prefix(1).uppercased() + s.dropFirst()
            }
            .joined(separator: " ")
    }
}
