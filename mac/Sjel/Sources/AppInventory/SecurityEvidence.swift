import Foundation

/// The findings of one scan, grouped once when they load. A view update only looks them up.
struct SecurityEvidence: Equatable, Sendable {
    struct Rows: Equatable, Sendable {
        /// Malicious first, then exploited, then with a fix. The severity orders each part.
        var findings: [SecurityFindingItem] = []
        var secrets: [SecuritySecretItem] = []
        var supplyChain: [SecuritySupplyChainItem] = []
        /// Critical and high findings with a fix.
        var fixable = 0
    }

    private(set) var byTarget: [String: Rows] = [:]
    /// Findings that need no action now, for example because only a publisher can fix them.
    private(set) var otherTargets: [SecurityTargetItem] = []
    private(set) var reviewedTargets: [SecurityTargetItem] = []

    /// `digest` alone decides what needs action (`build_digest` in `security/triage.py`). Its targets are in neither list.
    init(targets: [SecurityTargetItem], digest: SecurityDigestSummary?, verdicts: [String: SecurityVerdict], findings: [SecurityFindingItem],
         secrets: [SecuritySecretItem], supplyChain: [SecuritySupplyChainItem]) {
        for (target, rows) in Dictionary(grouping: findings, by: \.target) {
            byTarget[target, default: Rows()].findings = rows.sorted { Self.rank($0) < Self.rank($1) }
            byTarget[target]?.fixable = rows.count { $0.hasFix && $0.isCriticalOrHigh }
        }
        for (repo, rows) in Dictionary(grouping: secrets, by: \.repo) { byTarget[repo, default: Rows()].secrets = rows }
        for (target, rows) in Dictionary(grouping: supplyChain, by: \.target) { byTarget[target, default: Rows()].supplyChain = rows }

        let needAction = Set((digest?.items ?? []).map(\.target))
        for target in targets where target.name != "homebrew (all)" && !needAction.contains(target.name) {
            let verdict = verdicts[target.name]?.verdict
            if verdict == "ok" || verdict == "accept"
                || (target.criticalHigh == 0 && target.secrets <= 0 && target.supplyChainIssues == 0) {
                reviewedTargets.append(target)
            } else {
                otherTargets.append(target)
            }
        }
        for name in Set(byTarget.keys).subtracting(targets.map(\.name)).subtracting(needAction).sorted() {
            let rows = byTarget[name] ?? Rows()
            let target = SecurityTargetItem(
                name: name, kind: SecurityTargetItem.evidenceKind, path: "", visibility: "", gatekeeper: "", components: 0,
                critical: rows.findings.count { $0.severity == "critical" }, high: rows.findings.count { $0.severity == "high" },
                medium: 0, low: 0, secrets: rows.secrets.count, error: "", supplyChainIssues: rows.supplyChain.count
            )
            if ["ok", "accept"].contains(verdicts[name]?.verdict) { reviewedTargets.append(target) } else { otherTargets.append(target) }
        }
        otherTargets.sort(by: Self.listedFirst)
    }

    /// Archives last, then the most critical and high findings, then the most secret matches.
    private static func listedFirst(_ a: SecurityTargetItem, _ b: SecurityTargetItem) -> Bool {
        (a.isArchived ? 0 : 1, a.criticalHigh, a.secrets) > (b.isArchived ? 0 : 1, b.criticalHigh, b.secrets)
    }

    private static func rank(_ finding: SecurityFindingItem) -> (Int, Int) {
        (finding.malicious ? 0 : (finding.kev ? 1 : (finding.hasFix ? 2 : 3)),
         finding.severity == "critical" ? 0 : (finding.severity == "high" ? 1 : 2))
    }
}
