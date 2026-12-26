import SwiftUI
import SjelKit

/// "Needs You": only what the autopilot and the scan digest cannot settle without a decision.
/// Below the decisions, three closed groups keep apart what the autopilot handles, what waits
/// for upstream and what only goes to the report.
extension AppInventoryView {
    /// The one decision list. Needs You shows it; the Security tab counts it.
    var decisions: SecurityDecisions {
        SecurityDecisions(
            scan: snapshot.security, projects: projectsOverview ?? projectPreview, autopilot: autopilot,
            brewCount: snapshot.brewPackages.count { $0.isOutdated && !$0.snoozed && $0.risk == .safe }
        )
    }

    var actionQueueView: some View {
        ScrollView { actionQueueContent }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onChange(of: navigator.walkThroughStart, initial: true) { _, start in
            guard let start else { return }
            navigator.walkThroughStart = nil
            walkIndex = decisions.steps.firstIndex { $0.id == start } ?? 0
        }
        .task {
            if let updater, updater.updateAvailable, updater.availablePhoneName == nil, !updater.isDiscoveringDevices {
                await updater.refreshDevices()
            }
        }
    }

    var actionQueueContent: some View {
        let queue = decisions
        let needsCount = queue.count
        let autopilotActive = autopilotRunning || autopilotProgress != nil
        let checking = projectsLoading || securityScanning || autopilotActive || !queueLoaded
        let incomplete = queue.issue != nil || securityError != nil

        return VStack(alignment: .leading, spacing: SjelSpacing.l) {
            statusHeader(needsCount: needsCount, headline: queue.headline, checking: checking, incomplete: incomplete)
            if autopilotActive {
                autopilotProgressCard(autopilotProgress).transition(.move(edge: .top).combined(with: .opacity))
            }

            if projectPreview != nil {
                ProgressView("Showing saved decisions. Checking projects…").controlSize(.small)
            }
            if queue.packageIssue && !checking && snapshot.security?.hasCompleteReport == true {
                queueRow(icon: "exclamationmark.triangle", tint: .orange,
                         title: "Project updates unavailable", detail: "The project list could not be read.") {
                    Button("Retry") { Task { await loadProjects(checkUpdates: false) } }
                }
            } else if incomplete && !checking {
                queueRow(
                    icon: "exclamationmark.triangle", tint: .orange,
                    title: "Security results are incomplete",
                    detail: snapshot.security?.reportIssue ?? "Run a full scan to refresh the list. This does not apply updates."
                ) {
                    Button("Run Full Scan") { runSecurityScan() }
                }
            }

            bannerNotice
            if let securityError { noticeLine(securityError, systemImage: "exclamationmark.triangle.fill", tint: .orange) }

            if let updater, Self.deployNeedsAttention(updater) {
                deploySjelCard(updater)
            }

            let steps = queue.steps
            // Rows stay readable during a run; only their buttons wait for it.
            let locked = projectsOverview == nil || checking
            if let walkIndex {
                walkThroughCard(steps, at: walkIndex, locked: locked)
            } else if !steps.isEmpty {
                HStack {
                    Spacer()
                    Button("Walk Me Through", systemImage: "figure.walk") { walkIndex = 0 }
                        .buttonStyle(.glassProminent)
                        .help("Show one decision at a time, with why it needs you and what to do")
                }
                calmCard {
                    VStack(alignment: .leading, spacing: SjelSpacing.xs) {
                        ForEach(SecurityDecisions.rows(steps)) { row in
                            switch row {
                            case .step(let step): stepRow(step)
                            case .lapsed(let reason, let group): lapsedRow(reason, group, in: steps)
                            }
                        }
                    }
                }
            }

            if projectPreview == nil { handledSection(queue.triage) }
        }
        .padding(SjelSpacing.l)
    }

    // MARK: - Steps, walk-through and inspector

    /// Verdicts to renew for one reason, as one entry. It opens to the single rows, and it opens by itself
    /// while one of them shows in the inspector.
    private func lapsedRow(_ reason: NeedsYouRow.LapseReason, _ group: [NeedsYouStep], in steps: [NeedsYouStep]) -> some View {
        let title = reason.title(group.count)
        let inspected = group.contains { navigator.current == .decision($0.id) }
        let isExpanded = Binding {
            inspected || expandedLapses.contains(reason)
        } set: { open in
            if open { expandedLapses.insert(reason) } else { expandedLapses.remove(reason) }
            if !open, inspected { navigator.open(.mac(.needsYou)) }
        }
        return DisclosureGroup(isExpanded: isExpanded) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(group) { stepRow($0) }
            }
            .padding(.top, SjelSpacing.s)
        } label: {
            queueRow(icon: "clock.badge.exclamationmark", tint: .orange, title: title,
                     detail: "Check what changed, then renew each verdict.") {
                Button("Go Through \(group.count)", systemImage: "figure.walk") {
                    walkIndex = steps.firstIndex { $0.id == group[0].id } ?? 0
                }
                .buttonStyle(.glass)
                .help("Start the walk-through at the first of these verdicts")
                .accessibilityLabel("Go through: \(title)")
            }
        }
        .accessibilityIdentifier("sjel.apps.lapsed.\(reason.rawValue)")
    }

    /// One Needs You item on one line. It opens the inspector, which holds the reason and the actions.
    private func stepRow(_ step: NeedsYouStep) -> some View {
        let selected = navigator.current == .decision(step.id)
        return inspectorRow(step.title, detail: step.why, systemImage: step.icon.name, tint: step.icon.tint, isSelected: selected) {
            navigator.open(selected ? .mac(.needsYou) : .decision(step.id))
        }
    }

    @ViewBuilder
    private func stepBody(_ step: NeedsYouStep, locked: Bool, first: Bool, isPrimary: Bool) -> some View {
        switch step {
        case .prepared(let event): preparedRow(event, isPrimary: isPrimary)
        case .finding(let item): digestRow(item, isPrimary: isPrimary)
        case .manual(let group): manualGroupRow(group, locked: locked, first: first)
        case .event(let event): autopilotEventRow(event)
        }
    }

    /// One decision at a time: where you are, why it needs you, its own actions, then the next.
    /// A step that you settle leaves the list, so the same position shows the next one.
    @ViewBuilder
    private func walkThroughCard(_ steps: [NeedsYouStep], at index: Int, locked: Bool) -> some View {
        if steps.isEmpty {
            calmCard {
                HStack(spacing: 12) {
                    Image(systemName: "checkmark.seal.fill").font(.title).foregroundStyle(.green)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Nothing left to decide").font(.headline)
                        Text("Every item is settled or skipped for now.").foregroundStyle(SjelText.secondary)
                    }
                    Spacer()
                    Button("Done") { walkIndex = nil }.buttonStyle(.glassProminent)
                }
            }
        } else {
            let position = min(index, steps.count - 1)
            let step = steps[position]
            calmCard {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text("Step \(position + 1) of \(steps.count)")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(SjelText.secondary)
                        ProgressView(value: Double(position + 1), total: Double(steps.count))
                            .frame(maxWidth: 160)
                        Spacer()
                        Button("End Walk-Through") { walkIndex = nil }
                            .buttonStyle(.borderless)
                            .keyboardShortcut(.cancelAction)
                    }
                    VStack(alignment: .leading, spacing: 6) { stepBody(step, locked: locked, first: true, isPrimary: true) }
                    Label(step.guidance, systemImage: "lightbulb")
                        .font(.callout)
                        .foregroundStyle(SjelText.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Divider()
                    HStack {
                        Button("Previous", systemImage: "chevron.left") { walkIndex = max(position - 1, 0) }
                            .disabled(position == 0)
                            .keyboardShortcut(.leftArrow, modifiers: [])
                        Spacer()
                        Text("Skip leaves it in Needs You").font(.callout).foregroundStyle(SjelText.secondary)
                        Button(position + 1 < steps.count ? "Skip" : "Finish") {
                            walkIndex = position + 1 < steps.count ? position + 1 : nil
                        }
                        .buttonStyle(.glass)
                        .keyboardShortcut(.rightArrow, modifiers: [])
                    }
                }
            }
            .id(step.id)
            .transition(.push(from: .trailing))
            .animation(.smooth, value: step.id)
        }
    }

    /// The inspector for one decision: what it is, why it needs you, and the facts behind it.
    @ViewBuilder
    func decisionInspector(_ id: String) -> some View {
        let allSteps = decisions.steps
        let steps = allSteps.filter { $0.id == id }
        if steps.count > 1 {
            ambiguousInspector
        } else if let step = steps.first {
            VStack(alignment: .leading, spacing: 14) {
                Text(step.title).font(.title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                if !step.why.isEmpty {
                    inspectorSection("Why it needs you") { Text(step.why).fixedSize(horizontal: false, vertical: true) }
                }
                inspectorSection("What to do") { Text(step.guidance).fixedSize(horizontal: false, vertical: true) }
                switch step {
                case .finding(let item):
                    let target = snapshot.security?.targets.first { $0.name == item.target }
                    inspectorSection("Finding") { findingDetail(item, target: target) }
                case .manual(let group):
                    ForEach(group.fixes) { fix in
                        inspectorSection(fix.package) {
                            HStack {
                                SjelRangePill(from: fix.targets.first?.update.current ?? "?", to: fix.fix,
                                              accent: fix.severity == "critical" ? .red : .orange)
                                SjelStatusPill(text: fix.severity, tint: fix.severity == "critical" ? .red : .orange)
                            }
                            Text("Used in \(Set(fix.targets.map(\.project.displayName)).sorted().joined(separator: ", "))")
                                .foregroundStyle(SjelText.secondary)
                            Button("Open \(fix.package)") { navigator.open(.package(fix.package)) }
                                .buttonStyle(.sjelLink)
                        }
                    }
                case .prepared(let event), .event(let event):
                    let evidence = [event.project, event.repo, event.branch.isEmpty ? "" : "Branch \(event.branch)",
                                    event.commit.isEmpty ? "" : "Commit \(event.commit)", event.check.isEmpty ? "" : "Check: \(event.check)"]
                        .filter { !$0.isEmpty } + event.files + event.verification
                    if !evidence.isEmpty {
                        inspectorSection("Evidence") {
                            ForEach(evidence, id: \.self) { Text($0) }
                        }
                    }
                }
                inspectorSection("Act") { stepBody(step, locked: projectsOverview == nil, first: false, isPrimary: false) }
                Button("Walk through from here", systemImage: "figure.walk") {
                    walkIndex = allSteps.firstIndex { $0.id == id } ?? 0
                }
                .buttonStyle(.sjelLink)
            }
        } else {
            ContentUnavailableView("Decision settled", systemImage: "checkmark.seal",
                                   description: Text("This item is no longer in Needs You."))
        }
    }

    func inspectorSection<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(SjelText.secondary)
            content()
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Status line

    private func statusHeader(needsCount: Int, headline: String?, checking: Bool, incomplete: Bool) -> some View {
        let clear = needsCount == 0 && !checking && !incomplete
        let emptyTitle = checking ? "Checking…" : (incomplete ? "Check security results" : "No pending decisions")
        return HStack(alignment: .center, spacing: 12) {
            Image(systemName: clear ? "checkmark.seal.fill" : "hand.raised.fill")
                .font(.title2)
                .foregroundStyle(clear ? .green : .orange)
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.bounce, value: clear)
            VStack(alignment: .leading, spacing: 2) {
                // The header states the decisions; the count moves to the line below.
                Text(needsCount == 0 ? emptyTitle : headline ?? "\(sjelCount(needsCount, "decision")) waiting")
                    .font(.title3.weight(.semibold))
                    .lineLimit(2)
                    .help(headline ?? "")
                let scanned = snapshot.security.flatMap { $0.scanned.isEmpty ? nil : $0.scannedLabel }
                let count = needsCount == 0 ? nil : "\(sjelCount(needsCount, "thing")) need\(needsCount == 1 ? "s" : "") you"
                if count != nil || scanned != nil {
                    Text([count, scanned].compactMap { $0 }.joined(separator: " · "))
                        .font(.callout)
                        .foregroundStyle(SjelText.secondary)
                        .contentTransition(.numericText(value: Double(needsCount)))
                        .animation(.snappy, value: needsCount)
                }
                if autopilotIsHealthy {
                    Text(autopilotLine).font(.callout).foregroundStyle(SjelText.secondary)
                } else {
                    StatusLabel(autopilotLine, tint: .orange).font(.callout)
                }
            }
            Spacer()
            if !(autopilotRunning || autopilotProgress != nil) {
                Button("Run Autopilot Now") { runAutopilot(["run"]) }
                    .controlSize(.small)
                    .disabled(checking)
                .help("Scan, check and update eligible projects locally, and report on clients and forks. Takes a few minutes.")
            }
        }
    }

    // MARK: - Autopilot progress

    func autopilotProgressCard(_ progress: AutopilotProgress?) -> some View {
        SjelCard {
            HStack(spacing: 12) {
                ProgressView().controlSize(.small)
                VStack(alignment: .leading, spacing: 2) {
                    Text(progress?.label ?? "Starting the autopilot…")
                        .font(.headline)
                        .contentTransition(.opacity)
                        .animation(.smooth, value: progress?.stage)
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text(autopilotTiming(progress, now: context.date))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(SjelText.secondary)
                    }
                }
                Spacer()
                if let progress {
                    SjelStatusPill(text: "Step \(progress.index) of \(progress.total)", tint: .accentColor)
                }
            }
            ProgressView(value: progress?.fractionDone ?? 0)
                .animation(.smooth(duration: 0.6), value: progress?.index)
            Text("The list below stays readable. Its buttons come back when the run ends, because the autopilot may change these projects.")
                .font(.callout)
                .foregroundStyle(SjelText.secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("sjel.apps.autopilotProgress")
    }

    private func autopilotTiming(_ progress: AutopilotProgress?, now: Date) -> String {
        guard let start = progress?.startedAt ?? autopilotClickedAt else { return "Running" }
        let elapsed = Duration.seconds(max(0, now.timeIntervalSince(start)))
            .formatted(.time(pattern: .minuteSecond))
        guard let progress else { return "\(elapsed) elapsed" }
        if let left = progress.secondsLeft(now: now) {
            return "\(elapsed) elapsed · about \(max(1, Int((left / 60).rounded(.up)))) min left"
        }
        return progress.expectedSeconds == nil
            ? "\(elapsed) elapsed · the first timed run sets the estimate"
            : "\(elapsed) elapsed · taking longer than last time"
    }

    var autopilotIsHealthy: Bool {
        !(driftScheduleInstalled && (autopilot?.isStale() ?? true))
    }

    var autopilotLine: String {
        guard let autopilot, let last = autopilot.lastRunDate else {
            return driftScheduleInstalled ? "The autopilot has not run yet." : "The daily autopilot is off. Turn it on in Projects."
        }
        let commits = autopilot.events.filter { !$0.commit.isEmpty && !$0.undone }.count
        var line = "Autopilot ran \(last.formatted(.relative(presentation: .named)))"
        if commits > 0 { line += " · \(sjelCount(commits, "update")) committed this month" }
        if !autopilotIsHealthy { line += " · not running daily, see ~/.local/state/sjel/security/autopilot.log" }
        return line
    }

    // MARK: - Rows that need a decision

    private func queueRow<Buttons: View>(
        icon: String, tint: Color, title: String, detail: String, @ViewBuilder buttons: () -> Buttons
    ) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(tint)
                .frame(width: 18)
                .accessibilityHidden(true) // the title says what the row is
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.semibold))
                if !detail.isEmpty {
                    Text(detail)
                        .font(.callout)
                        .foregroundStyle(SjelText.secondary)
                        .lineLimit(3)
                        .textSelection(.enabled)
                }
            }
            Spacer()
            HStack(spacing: 6) { buttons() }
                .controlSize(.small)
        }
    }

    private func preparedRow(_ e: AutopilotStatus.Event, isPrimary: Bool) -> some View {
        let ready = !e.branch.isEmpty
        let busy = preparing.contains(e.prepared)
        return queueRow(
            icon: ready ? "arrow.triangle.merge" : "questionmark.circle",
            tint: ready ? .accentColor : .orange,
            title: e.title,
            detail: e.detail
        ) {
            if ready {
                Button("Show Diff") {
                    openInRex(["git", "-C", e.repo, "show", e.branch])
                }
                .buttonStyle(.borderless)
                Button("Discard") { runPrepared("discard", key: e.prepared) }
                    .buttonStyle(.glass)
                    .disabled(busy)
                    .help("Delete the branch and snooze this version")
                Button(busy ? "Landing…" : "Land") { runPrepared("land", key: e.prepared) }
                    .buttonStyle(ActionButtonStyle(isPrimary: isPrimary))
                    .disabled(busy)
                    .help("Bring \(e.branch) into the checkout as a local commit. Nothing is pushed.")
            } else {
                Button("Retry") { runPrepared("prepare", key: e.prepared) }
                    .buttonStyle(.glass)
                    .disabled(busy)
                Button("Dismiss") { runPrepared("discard", key: e.prepared) }
                    .buttonStyle(.glass)
                    .disabled(busy)
                    .help("Snooze this version. Record a verdict in Security.md if the finding is a false positive.")
            }
        }
    }

    private func digestRow(_ item: SecurityDigestItem, isPrimary: Bool) -> some View {
        let target = snapshot.security?.targets.first { $0.name == item.target }
        return VStack(alignment: .leading, spacing: 4) {
            queueRow(
                icon: item.hardGate ? "exclamationmark.shield.fill" : "shield.lefthalf.filled",
                tint: item.hardGate ? .red : .orange,
                title: item.title,
                detail: item.why
            ) { digestAction(item, target: target, isPrimary: isPrimary) }
            DisclosureGroup("Details") { findingDetail(item, target: target) }
                .accessibilityLabel("Details for \(item.target)")
                .font(.callout)
                .padding(.leading, 28)
        }
    }

    /// The target, its counts, the recorded verdict and the scan's command, without leaving Needs You.
    private func findingDetail(_ item: SecurityDigestItem, target: SecurityTargetItem?) -> some View {
        let verdict = snapshot.security?.verdicts[item.target]
        return VStack(alignment: .leading, spacing: 4) {
            if let target {
                Text([target.kind, target.visibility, target.version].filter { !$0.isEmpty }.joined(separator: " · "))
                Text("\(sjelCount(target.criticalHigh, "critical or high finding")), \(sjelCount(max(target.secrets, 0), "possible secret")), \(sjelCount(target.supplyChainIssues, "supply-chain issue"))")
            }
            if let verdict {
                Text("Verdict: \(verdict.verdict)\(verdict.why.isEmpty ? "" : " — \(verdict.why)")")
            } else {
                Text("No verdict recorded.")
            }
            if !item.actionCommand.isEmpty {
                Text(item.actionCommand).font(.caption.monospaced())
            }
            if target != nil {
                Button("Open in Security") {
                    securityFilter = .actionNeeded
                    search = ""
                    inspected = .finding(item.stableID)
                    tab = .security
                }
                .buttonStyle(.sjelLink)
                .foregroundStyle(Color.accentColor)
            }
        }
        .foregroundStyle(SjelText.secondary)
        .textSelection(.enabled)
        .padding(.vertical, SjelSpacing.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// One primary action: a safe fix or an answer when the scan offers one, else a verdict.
    @ViewBuilder
    func digestAction(_ item: SecurityDigestItem, target: SecurityTargetItem?, isPrimary: Bool) -> some View {
        if item.autoFixable {
            Button("Preview fix…") { pendingRemediation = .autoHarden }
                .buttonStyle(ActionButtonStyle(isPrimary: isPrimary))
                .accessibilityLabel("Preview fix for \(item.target)")
        } else if let answers = item.answers, !answers.isEmpty {
            ForEach(answers) { answer in
                Button(answering == item.stableID ? "Saving…" : answer.label) { give(answer, to: item) }
                    .buttonStyle(ActionButtonStyle(isPrimary: isPrimary))
                    .disabled(answering != nil)
                    .help(answer.effect)
                    .accessibilityLabel("\(answer.label): \(item.target)")
            }
        } else if let target {
            Button("Record Verdict…") { verdictTarget = target }
                .buttonStyle(ActionButtonStyle(isPrimary: isPrimary))
                .accessibilityLabel("Record verdict for \(item.target)")
        }
    }

    /// Several packages in the same project share one card, one reason and one action.
    @ViewBuilder
    private func manualGroupRow(_ group: SecurityDecisions.ManualFixGroup, locked: Bool, first: Bool) -> some View {
        if first {
            SjelStatusPill(text: "Start here", systemImage: "arrow.down.right", tint: .accentColor)
        }
        if group.fixes.count == 1, let fix = group.fixes.first {
            manualFixRow(fix, locked: locked)
        } else {
            let keys = group.fixes.flatMap { $0.targets.map(\.key) }.sorted()
            let busy = !preparing.isDisjoint(with: keys)
            let tint: Color = group.critical ? .red : .orange
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "shippingbox").foregroundStyle(tint)
                    Text(group.projects.joined(separator: ", ")).font(.headline)
                    SjelStatusPill(text: "\(group.fixes.count) updates", tint: tint)
                    Spacer()
                    Button(busy ? "Preparing…" : "Prepare All with pi") { runPrepared("prepare", keys: keys) }
                        .controlSize(.small)
                        .disabled(busy || locked)
                        .accessibilityLabel("Prepare all updates for \(group.projects.joined(separator: ", ")) with pi")
                        .help(locked ? "Available when the autopilot run ends."
                              : "Prepares one branch per update, one after another. Nothing lands until you review it.")
                }
                if let reason = group.reason {
                    Text(reason).font(.callout).foregroundStyle(SjelText.secondary).fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(group.fixes) { manualFixRow($0, locked: locked, inGroup: true, hideReason: group.reason != nil) }
                }
                .padding(.leading, SjelSpacing.xs)
            }
        }
    }

    /// One package. Inside a project card (`inGroup`) the project name and a shared reason are left out.
    private func manualFixRow(_ fix: SecurityDecisions.ManualFix, locked: Bool, inGroup: Bool = false, hideReason: Bool = false) -> some View {
        let names = Set(fix.targets.map(\.project.displayName)).sorted().joined(separator: ", ")
        let keys = Set(fix.targets.map(\.key))
        let busy = !preparing.isDisjoint(with: keys)
        let versions = Set(fix.targets.map(\.update.current)).sorted().joined(separator: ", ")
        let change = fix.fix == "remove" ? "Remove \(fix.package) \(versions)" : "\(fix.package) \(versions) → \(fix.fix)"
        return DisclosureGroup {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(fix.targets.indices, id: \.self) { index in
                    let target = fix.targets[index]
                    let project = target.project
                    let update = target.update
                    VStack(alignment: .leading, spacing: 4) {
                        Text(project.name).fontWeight(.semibold)
                        Text([project.ecosystems.joined(separator: ", "), update.location, update.ownerLabel]
                            .filter { !$0.isEmpty }.joined(separator: " · "))
                        if !update.ownerPackage.isEmpty && update.ownerPackage != update.package {
                            Text("Supplied by \(update.ownerPackage)")
                        }
                        if let url = URL(string: update.advisoryURL), url.scheme == "https", url.host != nil {
                            Link(update.vuln.isEmpty ? "Advisory" : update.vuln, destination: url).buttonStyle(.sjelLink)
                        } else if !update.vuln.isEmpty {
                            Text(update.vuln)
                        }
                        Text(update.reason.isEmpty ? fix.reason : update.reason)
                        Text(project.smokeTestCommand.isEmpty ? "No project check detected." : "Project check: \(project.smokeTestCommand)")
                        Button("Show project folder") {
                            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: project.path)
                        }
                    }
                    .textSelection(.enabled)
                }
                HStack {
                    Button("Snooze") {
                        for name in Set(fix.targets.map(\.project.name)) {
                            snoozeUpdate(scope: "project", target: name, package: fix.package, version: fix.fix)
                        }
                    }
                    .disabled(locked)
                    .accessibilityLabel("Snooze \(fix.package) \(fix.fix)")
                    Button(busy ? "Preparing…" : "Prepare with pi") {
                        runPrepared("prepare", keys: keys.sorted())
                    }
                    .disabled(busy || locked)
                    .help("Prepare a branch for review. This does not land the change.")
                    .accessibilityLabel("Prepare \(fix.package) \(fix.fix) with pi")
                }
            }
            .padding(.leading, 28)
            .padding(.vertical, SjelSpacing.s)
        } label: {
            Label {
                VStack(alignment: .leading, spacing: 3) {
                    Text(inGroup ? change : "\(change) in \(names)").fontWeight(.medium)
                    if !hideReason {
                        Text(fix.reason).foregroundStyle(SjelText.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            } icon: {
                Image(systemName: "wrench.adjustable")
                    .foregroundStyle(fix.severity == "critical" ? Color.red : .orange)
            }
        }
    }

    private func autopilotEventRow(_ e: AutopilotStatus.Event) -> some View {
        let evidence = [e.commit.isEmpty ? nil : "Commit \(e.commit)", e.files.isEmpty ? nil : "Files: \(e.files.joined(separator: ", "))",
                        e.check.isEmpty ? nil : "Check: \(e.check)"].compactMap { $0 } + e.verification
        return VStack(alignment: .leading, spacing: 4) {
            queueRow(icon: Self.autopilotIcon(e), tint: e.severity == "urgent" ? .red : .orange, title: e.title, detail: e.detail) {
                if let arguments = e.seenArguments {
                    Button("Mark Seen") { runAutopilot(arguments) }
                        .buttonStyle(.glass)
                        .help("Mark this event as seen. The others stay.")
                        .accessibilityLabel("Mark as seen: \(e.title)")
                }
                if (autopilot?.unseen ?? 0) > 1 {
                    Button("Mark All Seen") { runAutopilot(AutopilotStatus.allSeenArguments) }
                        .buttonStyle(.borderless)
                        .help("Mark every autopilot event as seen")
                }
            }
            if !evidence.isEmpty {
                DisclosureGroup("Details") {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(evidence, id: \.self) { Text($0) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .foregroundStyle(SjelText.secondary)
                    .textSelection(.enabled)
                }
                .accessibilityLabel("Details for \(e.title)")
                .font(.callout)
                .padding(.leading, 28)
            }
        }
    }

    // MARK: - Handled automatically

    @ViewBuilder
    private func handledSection(_ triage: SecurityDecisions.UpdateTriage) -> some View {
        let filtered = snapshot.security?.digest?.suppressedTotal ?? 0
        let cleanup = totalCleanupCount()
        DisclosureGroup(isExpanded: $showHandled) {
            VStack(alignment: .leading, spacing: 10) {
                if loading { ProgressView("Checking installed software…") }
                if triage.automatic > 0 {
                    handledLine("arrow.triangle.2.circlepath", "\(sjelCount(triage.automatic, "package update")) eligible for the next autopilot check") {
                        Button("Apply Now…") {
                            pendingRemediation = .updateAll(
                                maxRisk: "review",
                                securityOnly: false,
                                brewPackages: snapshot.brewPackages.filter { $0.isOutdated && !$0.snoozed && $0.risk == .safe }.map(\.name),
                                // Same scope as the autopilot: my own projects only.
                                projectPaths: (projectsOverview?.projects ?? [])
                                    .filter { p in p.updates.contains { $0.route == .automatic } }
                                    .map(\.path)
                            )
                        }
                    }
                }
                if filtered > 0 {
                    handledLine("line.3.horizontal.decrease.circle", "\(filtered) scan rows filtered: accepted verdicts, archives, low risk, generic secret matches") {
                        Button("Security") {
                            securityFilter = .other
                            tab = .security
                        }
                    }
                }
                if cleanup > 0 {
                    handledLine("sparkles", "\(sjelCount(cleanup, "cleanup suggestion"))") {
                        Button("Cleanup") { tab = .cleanup }
                    }
                }
                handledLine("airplane.circle", autopilotEvents.isEmpty ? "No autopilot events" : sjelCount(autopilotEvents.count, "autopilot event")) {
                    Button("Projects") {
                        autopilotExpanded = true
                        tab = .projects
                    }
                }
            }
            .padding(.top, SjelSpacing.s)
        } label: {
            groupLabel("Handled automatically", systemImage: "checkmark.circle")
        }
        // An upstream wait is not handled: nobody here can fix it yet, so it gets its own group.
        if !triage.waitingUpstream.isEmpty {
            DisclosureGroup(isExpanded: $showWaitingUpstream) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(triage.waitingUpstream) { fix in
                        handledLine("hourglass", "\(fix.package) \(fix.fix) in \(sjelCount(fix.targets.count, "repo"))", help: fix.reason) {
                            EmptyView()
                        }
                        Text(fix.reason).font(.callout).foregroundStyle(SjelText.secondary).padding(.leading, 28)
                    }
                }
                .padding(.top, SjelSpacing.s)
            } label: {
                groupLabel("Waiting for upstream (\(triage.waitingUpstream.count))", systemImage: "hourglass")
            }
        }
        if triage.reportOnly > 0 {
            DisclosureGroup(isExpanded: $showReportOnly) {
                handledLine("eye", "\(sjelCount(triage.reportOnly, "update")) in client and fork repos go to the monthly report and are never changed") {
                    Button("Projects") { tab = .projects }
                }
                .padding(.top, SjelSpacing.s)
            } label: {
                groupLabel("Report only (\(triage.reportOnly))", systemImage: "eye")
            }
        }
    }

    private func groupLabel(_ title: String, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(SjelText.secondary)
        .padding(.horizontal, SjelSpacing.xs)
    }

    private func handledLine<Trailing: View>(
        _ icon: String, _ text: String, help: String = "", @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(SjelText.secondary).frame(width: 18)
            Text(text).font(.callout).help(help)
            Spacer()
            trailing()
                .buttonStyle(.borderless)
                .font(.callout)
        }
    }

    /// The deploy card shows only when there is something to install or a problem to see.
    /// A Mac-only rebuild belongs to the window's update banner. The card appears when a device
    /// can take the build too, or when a deploy runs or needs a retry.
    static func deployNeedsAttention(_ updater: AppUpdateChecker) -> Bool {
        (updater.updateAvailable && updater.availablePhoneName != nil) || updater.isUpdating || updater.isDeployingIOS
            || updater.lastError != nil || updater.watchRetryAvailable
    }

    /// Runs `autopilot.py prepare|land|discard --key <key>` and reloads the queue.
    func runPrepared(_ verb: String, key: String) {
        runPrepared(verb, keys: [key])
    }

    /// Runs the keys one after another: several prepares in one repository would race on git.
    func runPrepared(_ verb: String, keys: [String]) {
        preparing.formUnion(keys)
        Task {
            for key in keys {
                if let error = await AppInventoryScanner.runAutopilot([verb, "--key", key]) {
                    securityError = error
                } else if verb == "land" {
                    remediationBanner = "Landed the prepared fix as a local commit. Nothing was pushed."
                }
                preparing.remove(key)
            }
            await reloadAutopilot()
            if verb != "prepare" {
                await loadProjects(checkUpdates: projectsOverview?.checkedLiveUpdates ?? false)
            }
        }
    }

    // MARK: - Deploy Sjel (Mac + iPhone + Apple Watch)

    private func deploySjelCard(_ updater: AppUpdateChecker) -> some View {
        let busy = updater.isUpdating || updater.isDeployingIOS
        let phoneName = updater.availablePhoneName
        let watchName = updater.availableWatchName
        let primaryLabel: String = if busy {
            updater.isDeployingIOS ? "Deploying to Devices…" : "Rebuilding Mac App…"
        } else if phoneName != nil && watchName != nil {
            "Deploy to Mac, iPhone & Watch"
        } else if phoneName != nil {
            "Deploy to Mac & iPhone"
        } else if updater.readyToInstall {
            "Install Ready Mac Build"
        } else {
            "Rebuild & Relaunch Mac"
        }

        return calmCard {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Label("Deploy Sjel", systemImage: "shippingbox.and.arrow.backward.fill")
                            .font(.headline)
                        if updater.updateAvailable {
                            badge(updater.readyToInstall ? "Build ready" : "Changes ready", .accentColor)
                        }
                    }
                    Text("Build and push Sjel to this Mac, your iPhone, and Apple Watch in one step.")
                        .font(.callout)
                        .foregroundStyle(SjelText.secondary)
                }
                Spacer()
                Button {
                    Task {
                        updater.checkForUpdates(force: true)
                        await updater.refreshDevices()
                    }
                } label: {
                    Label(updater.isDiscoveringDevices ? "Checking…" : "Check Devices", systemImage: "arrow.clockwise")
                }
                .controlSize(.small)
                .disabled(busy || updater.isDiscoveringDevices)
            }

            HStack(spacing: 8) {
                deviceStatusPill(
                    name: "This Mac",
                    detail: updater.readyToInstall ? "Ready to install" : (updater.updateAvailable ? "Rebuild available" : "Up to date"),
                    icon: "laptopcomputer",
                    tint: updater.updateAvailable ? .accentColor : .green
                )
                deviceStatusPill(
                    name: phoneName ?? "iPhone",
                    detail: phoneName != nil ? "Reachable" : "Not reachable",
                    icon: "iphone",
                    tint: phoneName != nil ? .green : .secondary
                )
                deviceStatusPill(
                    name: watchName ?? "Apple Watch",
                    detail: watchName != nil ? "Reachable" : "Unlock near iPhone",
                    icon: "applewatch",
                    tint: watchName != nil ? .green : .secondary
                )
            }

            if let status = updater.iosDeployStatus ?? updater.lastError ?? updater.deviceDiscoveryError {
                HStack(spacing: 6) {
                    if busy {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: (updater.lastError != nil || updater.deviceDiscoveryError != nil) ? "exclamationmark.triangle.fill" : "info.circle")
                            .foregroundStyle((updater.lastError != nil || updater.deviceDiscoveryError != nil) ? .orange : .secondary)
                    }
                    Text(status)
                        .font(.callout)
                        .foregroundStyle(SjelText.secondary)
                }
            }

            HStack(spacing: 8) {
                Button(primaryLabel, systemImage: "arrow.up.circle.fill") {
                    if phoneName != nil {
                        updater.deployEverywhere()
                    } else {
                        updater.rebuildAndRelaunch()
                    }
                }
                .buttonStyle(.glass)
                .disabled(busy)

                if phoneName != nil {
                    Button(watchName != nil ? "iPhone & Watch Only" : "iPhone Only", systemImage: "iphone.and.arrow.right.inward") {
                        updater.deployToPhone()
                    }
                    .buttonStyle(.glass)
                    .disabled(busy)

                    Button("Mac Only", systemImage: "laptopcomputer") {
                        updater.rebuildAndRelaunch()
                    }
                    .buttonStyle(.glass)
                    .disabled(busy)
                }

                if updater.watchRetryAvailable {
                    Button("Retry Watch", systemImage: "applewatch") {
                        updater.deployWatchOnly()
                    }
                    .buttonStyle(.glass)
                    .disabled(busy)
                }
            }
        }
    }

    private func deviceStatusPill(name: String, detail: String, icon: String, tint: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(SjelText.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous))
    }

    private func calmCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        SjelCard(content: content)
    }
}
