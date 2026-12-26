import AppKit
import SjelKit
import SwiftUI

/// The inspector of the Security tab: one digest item, one scanned target or one Mac setting, with its actions.
extension AppInventoryView {
    /// A digest item. When it names a scanned target, the target's findings follow.
    @ViewBuilder
    func findingInspector(_ id: String) -> some View {
        if let item = snapshot.security?.digest?.item(id: id) {
            findingsInspector([item], target: item.target)
        } else if snapshot.security?.digest?.items.contains(where: { $0.stableID == id }) == true {
            ambiguousInspector
        } else {
            settledInspector
        }
    }

    /// The item of a `sjel://mac/security/<name>` link.
    @ViewBuilder
    func targetInspector(_ name: String) -> some View {
        switch snapshot.security?.linked(to: name) {
        case .findings(let items): findingsInspector(items, target: name)
        case .ambiguous: ambiguousInspector
        case .target(let target):
            VStack(alignment: .leading, spacing: SjelSpacing.l) {
                inspectorTitle(target.name)
                targetSections(target, offersVerdict: !target.isEvidenceOnly)
            }
        case nil:
            if !queueLoaded || snapshot.security?.hasEvidence == false {
                ProgressView("Loading findings…").controlSize(.small)
            } else {
                settledInspector
            }
        }
    }

    private func findingsInspector(_ items: [SecurityDigestItem], target name: String) -> some View {
        // Two apps can share a name. Their actions could then reach the wrong copy.
        let targets = snapshot.security?.targets.filter { $0.name == name } ?? []
        let target = targets.count == 1 ? targets[0] : nil
        return VStack(alignment: .leading, spacing: SjelSpacing.l) {
            ForEach(items, id: \.stableID) { item in
                inspectorTitle(item.title)
                inspectorSection("Why it needs you") { Text(item.why).fixedSize(horizontal: false, vertical: true) }
                inspectorSection("What to do") {
                    Text(NeedsYouStep.finding(item).guidance).fixedSize(horizontal: false, vertical: true)
                    if !item.actionCommand.isEmpty { Text(item.actionCommand).font(.footnote.monospaced()) }
                    digestAction(item, target: target, isPrimary: item == items.first)
                }
            }
            if let target {
                targetSections(target, offersVerdict: items.allSatisfy(\.autoFixable))
            } else {
                if targets.count > 1 {
                    Text("Several installed items share this name, so Sjel offers no action for one of them.").foregroundStyle(SjelText.secondary)
                }
                evidenceSections(snapshot.security?.evidence?.byTarget[name] ?? .init(), inHistory: false)
            }
        }
    }

    @ViewBuilder
    func postureInspector(_ id: String) -> some View {
        if let item = snapshot.security?.postureItems.first(where: { $0.id == id }) {
            VStack(alignment: .leading, spacing: SjelSpacing.l) {
                inspectorTitle(item.subject)
                HStack(spacing: 6) {
                    badge(item.severity, item.severity == "high" ? .red : (item.severity == "medium" ? .orange : .secondary))
                    badge(item.category, .secondary)
                }
                Text(item.detail).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                if let action = postureRemediationAction(item) {
                    Button("Preview & Fix…") { pendingRemediation = action }.buttonStyle(.glass)
                } else if let command = postureFixCommand(item) {
                    copyFixButton(command)
                }
            }
        } else {
            settledInspector
        }
    }

    /// Only a complete report can say that an item is settled.
    @ViewBuilder
    private var settledInspector: some View {
        if snapshot.security?.hasCompleteReport == true {
            ContentUnavailableView("Item settled", systemImage: "checkmark.seal", description: Text("The last scan no longer lists it."))
        } else {
            ContentUnavailableView("Results unavailable", systemImage: "exclamationmark.triangle",
                                   description: Text(snapshot.security?.reportIssue ?? "Sjel could not read the last scan."))
        }
    }

    var ambiguousInspector: some View {
        ContentUnavailableView("No clear match", systemImage: "exclamationmark.triangle",
                               description: Text("Several items share this name or identifier, so no action is safe. Run a full scan."))
    }

    func inspectorTitle(_ title: String) -> some View {
        Text(title).font(.title3.weight(.semibold)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Target

    @ViewBuilder
    private func targetSections(_ target: SecurityTargetItem, offersVerdict: Bool) -> some View {
        let verdict = snapshot.security?.verdicts[target.name]
        let rows = snapshot.security?.evidence?.byTarget[target.name] ?? .init()
        let guidance = targetGuidance(target: target, verdict: verdict, rows: rows, currentFormulae: snapshot.currentFormulae)
        let facts = [target.kind, target.visibility, target.version, target.isArchived ? "archived" : ""].filter { !$0.isEmpty }

        if let reason = snapshot.security?.leftOutReason(target) {
            inspectorSection("Why it can wait") { Text(reason).fixedSize(horizontal: false, vertical: true) }
        }
        inspectorSection("Assessment") {
            Label {
                Text(guidance.headline).fontWeight(.medium)
            } icon: {
                Image(systemName: guidance.icon).foregroundStyle(guidance.tint)
            }
            Text(guidance.detail).foregroundStyle(SjelText.secondary)
            if let verdict, verdict.verdict != "ok", verdict.verdict != "accept" {
                Text("Verdict: \(verdict.verdict)\(verdict.why.isEmpty ? "" : " — \(verdict.why)")").foregroundStyle(SjelText.secondary)
            }
            if !target.isEvidenceOnly { Text(facts.joined(separator: " · ")).foregroundStyle(SjelText.secondary) }
        }
        .fixedSize(horizontal: false, vertical: true)

        if !target.isEvidenceOnly {
            inspectorActions {
                updateAction(target, rows: rows, guidance: guidance)
                if offersVerdict { Button("Verdict…") { verdictTarget = target } }
                if !target.path.isEmpty && FileManager.default.fileExists(atPath: target.path) {
                    Button("Reveal") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: target.path)]) }
                }
            }
        }

        if snapshot.security?.hasEvidence == false {
            ProgressView("Loading findings…").controlSize(.small)
        }
        evidenceSections(rows, inHistory: !target.isEvidenceOnly)
    }

    @ViewBuilder
    private func evidenceSections(_ rows: SecurityEvidence.Rows, inHistory: Bool) -> some View {
        if !rows.secrets.isEmpty {
            inspectorSection("Possible secrets\(inHistory ? " in git history" : "") (\(rows.secrets.count)), values never shown") {
                ForEach(rows.secrets.prefix(6)) { secret in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(secret.rule).fontWeight(.medium)
                        Text("\(secret.file):\(secret.line)").font(.footnote.monospaced())
                        Text("\(secret.commit) · \(secret.date)").font(.footnote.monospacedDigit()).foregroundStyle(SjelText.secondary)
                    }
                }
                if rows.secrets.count > 6 { moreText(rows.secrets.count - 6, "secrets.csv") }
            }
        }
        if !rows.findings.isEmpty {
            inspectorSection("Vulnerabilities (\(rows.findings.count) total, \(rows.findings.count(where: \.hasFix)) with upstream fix)") {
                ForEach(rows.findings.prefix(8)) { findingRow($0) }
                if rows.findings.count > 8 { moreText(rows.findings.count - 8, "findings.csv") }
            }
        }
        if !rows.supplyChain.isEmpty {
            inspectorSection("Supply-chain signals (\(rows.supplyChain.count))") {
                ForEach(rows.supplyChain.prefix(6)) { item in
                    VStack(alignment: .leading, spacing: 2) {
                        badge(item.category, item.severity == "high" ? .red : .orange)
                        Text(item.location).font(.footnote.monospaced())
                        Text(item.detail).foregroundStyle(SjelText.secondary)
                    }
                }
                if rows.supplyChain.count > 6 { moreText(rows.supplyChain.count - 6, "supply_chain.csv") }
            }
        }
    }

    private func moreText(_ count: Int, _ file: String) -> some View {
        Text("+ \(count) more in \(file)").foregroundStyle(SjelText.secondary)
    }

    /// The one update that fits the target: Homebrew, the app, the project's packages or a command to copy.
    @ViewBuilder
    private func updateAction(_ target: SecurityTargetItem, rows: SecurityEvidence.Rows, guidance: TargetGuidance) -> some View {
        if target.kind == "brew", target.name.hasPrefix("brew/"), !snapshot.currentFormulae.contains(String(target.name.dropFirst(5))) {
            let formula = String(target.name.dropFirst(5))
            let package = snapshot.brewPackages.first { !$0.isCask && $0.name == formula }
            Button("Upgrade…") { pendingRemediation = .brewUpgrade(packages: [formula], impactNotes: package?.impactReasons ?? []) }
        } else if target.kind == "app" {
            if let cask = snapshot.caskOwners.owner(name: target.name, path: target.path).cask {
                Button(cask.isOutdated ? "Upgrade Cask…" : "Reinstall / Upgrade Cask…") {
                    pendingRemediation = .brewUpgrade(packages: [cask.name], impactNotes: cask.impactReasons)
                }
            } else if !target.path.isEmpty && FileManager.default.fileExists(atPath: target.path) {
                Button("Open App") {
                    NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: target.path), configuration: .init())
                }
            }
        } else if target.kind == "repo", !target.path.isEmpty {
            let packages = Set(rows.findings.filter(\.hasFix).map(\.package)).sorted()
            if !packages.isEmpty {
                Button("Preview & Update…") {
                    pendingRemediation = .projectUpdate(projectPath: target.path, projectName: target.name, packages: packages)
                }
            }
        } else if let command = guidance.copyCommand {
            copyFixButton(command)
        }
    }

    private func copyFixButton(_ command: String) -> some View {
        Button(copiedCommand == command ? "Copied" : "Copy Fix") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(command, forType: .string)
            copiedCommand = command
        }
        .buttonStyle(.glass)
        .help(command)
    }

    private func findingRow(_ finding: SecurityFindingItem) -> some View {
        VStack(alignment: .leading, spacing: SjelSpacing.xs) {
            Text("\(finding.package) \(finding.version)").fontWeight(.medium)
            HStack(spacing: 6) {
                if finding.malicious { badge("Malicious", .red) }
                if finding.kev { badge("Exploited (KEV)", .red) }
                badge(finding.severity, finding.isCriticalOrHigh ? .red : .yellow)
                if finding.hasFix { badge("Fix: \(finding.fixedIn)", .green) }
            }
            if let url = URL(string: finding.url), url.scheme == "https" {
                Link(finding.vuln, destination: url).buttonStyle(.sjelLink).font(.footnote.monospaced())
            } else {
                Text(finding.vuln).font(.footnote.monospaced())
            }
            if !finding.aliases.isEmpty {
                Text("Also \(finding.aliases)").font(.footnote.monospaced()).foregroundStyle(SjelText.secondary)
            }
            if !finding.hasFix { Text("No upstream fix").foregroundStyle(SjelText.secondary) }
            ForEach(finding.locations, id: \.self) {
                Text($0).font(.footnote.monospaced()).foregroundStyle(SjelText.secondary)
            }
        }
        .padding(.bottom, SjelSpacing.xs)
    }
}
