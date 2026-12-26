import AppKit
import SwiftUI
import SjelKit

/// The Security tab: one line per item. `AppInventorySecurityInspector.swift` holds the details and the actions.
extension AppInventoryView {
    var securityHeader: some View {
        let sec = snapshot.security
        return VStack(alignment: .leading, spacing: SjelSpacing.m) {
            sectionHeader("Security & Supply-Chain",
                          detail: sec?.scannedLabel ?? "No scan yet. Click Run Scan, or run `security/review` in a Rex pane.") {
                scanControl
                moreMenu {
                    Button("Remediation History", systemImage: "clock.arrow.circlepath") { showingRemediationHistory = true }
                    Button("Open Dashboard in Obsidian", systemImage: "doc.text") { openDashboard() }
                }
                agentButton(
                    "Review Findings",
                    mode: ["--no-scan"],
                    prominent: true,
                    help: "Opens an agent with the security-audit skill. It checks each finding and records a verdict."
                )
            }
            if let sec { securityFilters(sec) }
        }
    }

    @ViewBuilder
    var securityContent: some View {
        securityNotices(snapshot.security)
        securityList(snapshot.security)
    }

    @ViewBuilder
    private var scanControl: some View {
        if securityScanning {
            // A progress label, not a disabled control: nothing here can be clicked mid-scan.
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Scanning…").foregroundStyle(SjelText.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Security scan running")
        } else {
            Menu("Run Scan") {
                ForEach(SecurityScanScope.allCases) { scope in
                    Button(scope.rawValue) { runSecurityScan(scope: scope) }
                }
            }
            .menuStyle(.button)
            .buttonStyle(.glass)
            .fixedSize()
        }
    }

    private func securityFilters(_ sec: SecurityScanSummary) -> some View {
        // The digest comes with the quick load. The other counts wait for the findings.
        let evidence = sec.evidence
        return chipRow {
            securityFilterPill(.actionNeeded, count: sec.digest?.items.count, tint: sec.digest?.items.isEmpty == true ? .green : .red)
            securityFilterPill(.other, count: evidence?.otherTargets.count)
            securityFilterPill(.reviewed, count: evidence?.reviewedTargets.count)
            securityFilterPill(.posture, count: evidence == nil ? nil : sec.postureItems.count)
        }
    }

    private func securityFilterPill(_ filter: SecurityFilter, count: Int?, tint: Color = .accentColor) -> some View {
        SjelChip(filter.rawValue, count: count.map(String.init) ?? "…", tint: tint, isSelected: securityFilter == filter) {
            securityFilter = filter
        }
        .glassEffectID("security.\(filter.rawValue)", in: pillGlass)
        .opacity(securityScanning ? 0.6 : 1)
        .help(count.map { filter.countHelp($0) + (securityScanning ? " Counts update when the scan finishes." : "") } ?? "Loading findings…")
        .accessibilityLabel("\(filter.rawValue): \(count.map(filter.countHelp) ?? "loading")")
    }

    // MARK: - Notices

    @ViewBuilder
    private func securityNotices(_ sec: SecurityScanSummary?) -> some View {
        actionNotices
        ForEach(sec?.errors ?? [], id: \.self) { noticeLine($0, systemImage: "exclamationmark.triangle", tint: .orange) }
        if let sec, sec.hasCompleteReport, let digest = sec.digest {
            // Same count as the sidebar badge and Needs You (`SecurityDecisions`).
            let waiting = decisions.count
            if waiting > 0 || digest.autoHardenCount > 0 {
                noticeLine(waiting == 0 ? "No decisions waiting." : "\(sjelCount(waiting, "decision")) waiting in Needs You, project updates included.",
                           systemImage: "hand.raised", tint: digest.status == "urgent" ? .red : .orange) {
                    if waiting > 0 { Button("Open Needs You") { tab = .actionQueue } }
                    if digest.autoHardenCount > 0 {
                        Button("Auto-Harden (\(digest.autoHardenCount))…") { pendingRemediation = .autoHarden }
                    }
                }
                .help(digest.suppressedTotal > 0 ? "Hidden from the list: \(sjelCount(digest.suppressedTotal, "row")) already seen, archived or with a verdict." : "")
            }
        }
        // The errors above are one kind of report issue. An empty digest shows the issue in place of its rows.
        if let sec, sec.errors.isEmpty, let issue = sec.reportIssue, securityFilter != .actionNeeded || sec.digest?.items.isEmpty == false {
            noticeLine("Security results are incomplete. \(issue)", systemImage: "exclamationmark.triangle", tint: .orange)
        }
        if let sec { driftNotice(sec) }
    }

    @ViewBuilder
    private func driftNotice(_ sec: SecurityScanSummary) -> some View {
        let delta = sec.deltaDetails
        let summary = [
            sec.teamIDChanges > 0 ? sjelCount(sec.teamIDChanges, "Team ID change") : nil,
            sec.newPersistenceItems > 0 ? "new " + sjelCount(sec.newPersistenceItems, "persistence item") : nil,
            sec.modifiedPersistenceItems > 0 ? "modified " + sjelCount(sec.modifiedPersistenceItems, "persistence item") : nil,
            sec.newExposedListeners > 0 ? "new " + sjelCount(sec.newExposedListeners, "exposed listener") : nil,
            delta.verdictAlerts.isEmpty ? nil : sjelCount(delta.verdictAlerts.count, "verdict alert"),
        ].compactMap { $0 }
        if !summary.isEmpty {
            DisclosureGroup(isExpanded: $driftExpanded) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(delta.teamIDChanges) { Text("Team ID drift · \($0.target): \($0.from) → \($0.to)") }
                    ForEach(delta.newPersistence) { Text("New [\($0.scope)] · \($0.label) (\($0.path))") }
                    ForEach(delta.modifiedPersistence) { Text("Modified [\($0.scope)] · \($0.label) (\($0.path))") }
                    ForEach(delta.newExposedListeners) { Text("Listener · \($0.subject) — \($0.detail)") }
                    ForEach(delta.verdictAlerts) { Text("Verdict alert [\($0.kind)] · \($0.target): \($0.detail)") }
                }
                .font(.footnote.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, SjelSpacing.xs)
            } label: {
                Label {
                    Text("Changed since last scan: \(summary.joined(separator: " · "))")
                } icon: {
                    Image(systemName: "waveform.path.ecg").foregroundStyle(.orange)
                }
                .font(.callout)
            }
        }
    }

    // MARK: - List

    // What the filter and the search leave in the list. The inspector closes for any other row.
    var shownDigestItems: [SecurityDigestItem] {
        guard securityFilter == .actionNeeded else { return [] }
        return (snapshot.security?.digest?.items ?? []).filter { matchesSearch($0.target, $0.title) }
    }

    var shownTargets: [SecurityTargetItem] {
        let evidence = snapshot.security?.evidence
        let group = switch securityFilter {
        case .other: evidence?.otherTargets
        case .reviewed: evidence?.reviewedTargets
        case .actionNeeded, .posture: [SecurityTargetItem]?.none
        }
        return (group ?? []).filter { matchesSearch($0.name) }
    }

    var shownPosture: [SecurityPostureItem] {
        guard securityFilter == .posture else { return [] }
        return (snapshot.security?.postureItems ?? []).filter { matchesSearch($0.subject, $0.detail) }
    }

    @ViewBuilder
    private func securityList(_ sec: SecurityScanSummary?) -> some View {
        if let sec {
            switch securityFilter {
            case .actionNeeded:
                let items = shownDigestItems, item = markedItem, route = markedRoute
                if !items.isEmpty {
                    // By position: a faulty digest can repeat an id.
                    rowCard { ForEach(Array(items.enumerated()), id: \.offset) { digestItemRow($0.element, item: item, route: route) } }
                } else if sec.digest?.items.isEmpty != false, let issue = sec.reportIssue {
                    emptyList("Security results are incomplete", "shield.slash", issue)
                } else if search.isEmpty {
                    emptyList("Nothing needs action", "checkmark.shield", "The scan digest is empty. Other Findings lists what can wait.")
                } else {
                    noSearchMatches
                }
            case .other, .reviewed:
                if let evidence = sec.evidence {
                    let targets = shownTargets, route = markedRoute, formulae = snapshot.currentFormulae
                    if !targets.isEmpty {
                        rowCard { ForEach(targets) { securityTargetRow($0, sec: sec, evidence: evidence, route: route, currentFormulae: formulae) } }
                    } else if search.isEmpty {
                        emptyList("No targets in this group", "shield", "Choose another filter above.")
                    } else {
                        noSearchMatches
                    }
                } else {
                    loadingList("Loading findings…")
                }
            case .posture:
                let items = shownPosture, marked = markedItem
                if !sec.hasEvidence {
                    loadingList("Loading findings…")
                } else if !items.isEmpty {
                    rowCard { ForEach(items) { postureRow($0, marked: marked) } }
                } else if search.isEmpty {
                    emptyList("Mac posture looks clean", "checkmark.shield", "No file-permission, package-manager, or exposed-port issues found.")
                } else {
                    noSearchMatches
                }
            }
        } else if securityScanning {
            loadingList("Running security & supply-chain scan…")
        } else {
            emptyList("No security scan yet", "shield", "Run Scan to check your repos, apps, Homebrew packages, and Mac posture.")
        }
    }

    /// A link to the target marks the row too.
    static func isMarked(_ finding: SecurityDigestItem, item: InspectedItem?, route: SjelRoute?) -> Bool {
        item == .finding(finding.stableID) || route == .securityTarget(finding.target)
    }

    private func digestItemRow(_ finding: SecurityDigestItem, item: InspectedItem?, route: SjelRoute?) -> some View {
        let icon = NeedsYouStep.finding(finding).icon
        return inspectorRow(finding.title, detail: finding.why, systemImage: icon.name, tint: icon.tint,
                            isSelected: Self.isMarked(finding, item: item, route: route)) {
            let link = SjelRoute.securityTarget(finding.target)
            if route == link { toggle(link) } else { inspect(.finding(finding.stableID)) }
        }
    }

    private func securityTargetRow(_ target: SecurityTargetItem, sec: SecurityScanSummary, evidence: SecurityEvidence, route: SjelRoute?,
                                   currentFormulae: Set<String>) -> some View {
        let rows = evidence.byTarget[target.name] ?? .init()
        let guidance = targetGuidance(target: target, verdict: sec.verdicts[target.name], rows: rows, currentFormulae: currentFormulae)
        return inspectorRow(target.name, detail: sec.leftOutReason(target) ?? guidance.summaryLine, systemImage: guidance.icon, tint: guidance.tint,
                            isSelected: route == .securityTarget(target.name)) { toggle(.securityTarget(target.name)) }
    }

    private func postureRow(_ item: SecurityPostureItem, marked: InspectedItem?) -> some View {
        inspectorRow(item.subject, detail: item.detail, systemImage: item.category == "exposed-listener" ? "network" : "gearshape",
                     tint: item.severity == "high" ? .red : (item.severity == "medium" ? .orange : .secondary),
                     isSelected: marked == .posture(item.id)) { inspect(.posture(item.id)) }
    }

    // MARK: - What a target needs

    struct TargetGuidance {
        let summaryLine: String
        let headline: String
        let detail: String
        let icon: String
        let tint: Color
        let copyCommand: String?
    }

    /// False when Homebrew lists the formula as current. Unknown formulae count as outdated so the upgrade stays offered.
    func targetGuidance(
        target: SecurityTargetItem,
        verdict: SecurityVerdict?,
        rows: SecurityEvidence.Rows,
        currentFormulae: Set<String>
    ) -> TargetGuidance {
        let fixable = rows.fixable
        if let verdict, (verdict.verdict == "ok" || verdict.verdict == "accept") {
            return TargetGuidance(
                summaryLine: "Reviewed (\(verdict.verdict))\(verdict.notes.isEmpty ? "" : ": \(verdict.notes)")",
                headline: "Already triaged as '\(verdict.verdict)'",
                detail: verdict.notes.isEmpty ? "Recorded in Security.md." : verdict.notes,
                icon: "checkmark.shield.fill",
                tint: .green,
                copyCommand: nil
            )
        }
        if target.visibility == "public" && target.secrets > 0 {
            return TargetGuidance(
                summaryLine: "Public repo has \(sjelCount(target.secrets, "possible secret match")) — rotate live keys first",
                headline: "Exposed secret check required (public repo)",
                detail: "A pattern matched in public git history. If any key is live, rotate it immediately; if it's a test fixture, add its fingerprint to .gitleaksignore.",
                icon: "key.fill",
                tint: .red,
                copyCommand: nil
            )
        }
        if rows.findings.contains(where: \.malicious) {
            return TargetGuidance(
                summaryLine: "Malicious package advisory (MAL-*) matched — remove or replace immediately",
                headline: "Active malware advisory detected",
                detail: "OpenSSF flagged a package here as malicious (not just a CVE). Remove it or upgrade to a clean version immediately.",
                icon: "exclamationmark.octagon.fill",
                tint: .red,
                copyCommand: nil
            )
        }
        if target.isEvidenceOnly {
            let counts = [
                rows.secrets.isEmpty ? nil : sjelCount(rows.secrets.count, "possible secret match"),
                rows.supplyChain.isEmpty ? nil : sjelCount(rows.supplyChain.count, "supply-chain signal"),
                rows.findings.isEmpty ? nil : sjelCount(rows.findings.count, "vulnerability match"),
            ].compactMap { $0 }
            return TargetGuidance(
                summaryLine: counts.joined(separator: " · "),
                headline: "Check the files below",
                detail: "The scan found this outside the scanned projects, apps and packages. Fix it in the named files, then scan again.",
                icon: rows.secrets.isEmpty ? "doc.text.magnifyingglass" : "key.fill",
                tint: .orange,
                copyCommand: nil
            )
        }
        if target.kind == "brew", target.name.hasPrefix("brew/") {
            let formula = String(target.name.dropFirst(5))
            let cmd = "brew upgrade \(formula)"
            if currentFormulae.contains(formula) {
                return TargetGuidance(
                    summaryLine: "Homebrew formula · already current · \(sjelCount(fixable, "fixable issue")) need\(fixable == 1 ? "s" : "") an upstream release",
                    headline: "Already at the newest Homebrew version",
                    detail: "Upgrading changes nothing. The matches come from libraries bundled in \(formula). Record a verdict: the sheet shows the version, the bundled packages and where \(formula) is used.",
                    icon: "shippingbox",
                    tint: .orange,
                    copyCommand: nil
                )
            }
            return TargetGuidance(
                summaryLine: fixable == 0
                    ? "Homebrew formula · \(sjelCount(target.criticalHigh, "library match")), check if newer version exists"
                    : "Homebrew formula · \(sjelCount(fixable, "fixable issue")) → \(cmd)",
                headline: "Update via Homebrew",
                detail: "Run `\(cmd)` in a Rex pane, then re-scan. Note: Homebrew formulae sometimes match CVEs for bundled libraries (like Go stdlib or ffmpeg) that don't affect CLI usage.",
                icon: "shippingbox.fill",
                tint: fixable == 0 ? .orange : .red,
                copyCommand: cmd
            )
        }
        if target.kind == "app" {
            return TargetGuidance(
                summaryLine: "App (\(target.gatekeeper.isEmpty ? "local" : target.gatekeeper)) · \(fixable) fixable of \(target.criticalHigh) crit/high",
                headline: "Update the app or verify bundled-library noise",
                detail: "Check for updates inside \(target.name) (or the App Store). Scanners often flag bundled libraries (ffmpeg, Electron, Go stdlib) inside notarized apps. Record a verdict for the matches that remain after an update.",
                icon: "app.badge.checkmark",
                tint: fixable == 0 ? .orange : .red,
                copyCommand: nil
            )
        }
        if target.isArchived {
            return TargetGuidance(
                summaryLine: "Archived \(target.visibility) repo · \(target.criticalHigh) matches in old lockfiles",
                headline: "Archived repository (low urgency)",
                detail: "Lockfiles in archived repos age and accumulate CVEs. You only need to update them if this code is still deployed or public.",
                icon: "archivebox",
                tint: .secondary,
                copyCommand: nil
            )
        }
        return TargetGuidance(
            summaryLine: "\(target.kind.capitalized) (\(target.visibility.isEmpty ? "local" : target.visibility)) · \(fixable) fixable of \(target.criticalHigh) crit/high",
            headline: fixable == 0 ? "Review findings or record an 'accept' verdict" : "Update dependencies with upstream fixes",
            detail: fixable == 0
                ? "Check whether these matches apply to how you use \(target.name), then record a verdict."
                : "Update the packages marked 'Fix:' below.",
            icon: "wrench.and.screwdriver",
            tint: fixable == 0 ? .orange : .red,
            copyCommand: nil
        )
    }

    func postureRemediationAction(_ item: SecurityPostureItem) -> SecurityRemediationAction? {
        if item.category == "file-perms" {
            return .filePerms(path: item.subject)
        }
        if item.category == "pkg-config" {
            if item.subject == "~/.npmrc" { return .pkgConfig(target: "npmrc", label: "~/.npmrc") }
            if item.subject.contains("uv.toml") { return .pkgConfig(target: "uv", label: "~/.config/uv/uv.toml") }
            if item.subject.contains("bunfig.toml") { return .pkgConfig(target: "bunfig", label: "~/.bunfig.toml") }
        }
        return nil
    }

    func postureFixCommand(_ item: SecurityPostureItem) -> String? {
        if item.category == "file-perms" {
            return "chmod 600 \(item.subject)"
        }
        if item.category == "pkg-config" && item.subject == "~/.npmrc" && item.detail.contains("ignore-scripts") {
            return "npm config set ignore-scripts true"
        }
        return nil
    }
}
