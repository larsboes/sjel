# Security

Scans my repositories and installed software, then has an agent review the result. The output
is a dashboard in the vault, `Areas/Digital/Security/Security.md`.

```bash
security/review                                              # scan everything, then review with an agent
security/review --no-scan                                    # review the last scan
security/review audit <target>                               # audit one tool, app or repository
security/review resolve [<finding>]                          # fix one finding on a branch, check it, rescan it
security/review --agent claude|agy|pi ...                    # pick the agent (default: $SJEL_SECURITY_AGENT, else pi)
uv run security/scan.py --only repos|apps|installed|posture  # scan only, no agent
uv run security/scan.py --only repos --target <path>         # rescan only the repo that contains <path>
uv run security/scan.py --rescan-secrets                     # ignore the gitleaks cache once
uv run security/scan.py --offline                            # skip network DB/KEV/gh calls
uv run security/projects_overview.py                         # grouped ~/Developer projects + security fixes
uv run security/projects_overview.py --check-updates         # also check live Bun/npm/uv/Cargo/Go updates
uv run security/stars.py                                     # GitHub stars, own repositories, forks and contributions, with what this Mac uses
uv run security/stack.py                                     # which technology for what, which project uses it, open findings
python3 security/services.py                                 # live ports, services and running processes (add --json for Sjel for Mac)
python3 security/hardware_guard.py status                    # what the hardware guard paused and why (Sjel for Mac runs it)
```

Optional custom project grouping lives in `~/.config/sjel/project-groups.json` as `{"repo-rel-name": "Group Name"}`. A name that ends in `/` is a whole folder.
`stars.json` holds the group of each project, and the web app sorts Explore and the map by it. `Client work` shows a project there without a change of its [update policy](#autopilot).

## Mac heat and load

Run `python3 security/hardware_guard.py sample` during a spike. Add `--json` for structured output.
Use `--seconds 10` for two ten-second windows. Each window shows means and peaks from `macmon pipe`.
The thermal state and the busiest processes are snapshots at the end of each window.
Process CPU counts one core as 100%. CPU activity covers the whole chip.

The command does not read the pause file, signal processes or change the guard.
Without macmon it gives one native snapshot instead. Only the local command shows processes and
working directories under `~/Developer`. See the [MacBook card](../homelab/README.md#macbook-card) for the phone.

## What it scans

| Target | Where | Scanner |
|---|---|---|
| Repositories | Every git repository in `~/Developer` to depth 3, bare ones included | gitleaks (full history), grype, osv-scanner (`MAL-*` + lockfiles), static supply-chain checks |
| Apps | `/Applications`, `~/Applications` | grype, `spctl` (Gatekeeper), `codesign` (Team ID, Hardened Runtime, risky entitlements) |
| Installed software | Homebrew Cellar & Caskroom, global npm, pi packages/npm, uv tools, `~/.local/bin`, `~/go/bin`, `~/.cargo/bin`, Rex server, Obsidian/VS Code/Cursor plugins | grype, osv-scanner (npm/pi/uv/plugins), install-hook checks |
| Local posture | `~/.npmrc`, `~/.config/uv/uv.toml`, `~/.bunfig.toml`, `~/.ssh`, `~/.aws`, `~/.config/gh`, `.env*`, shell dotfiles, git hooks, agent/MCP configs, SIP/FileVault/Firewall (incl. rules for missing binaries)/Gatekeeper/XProtect, LaunchAgents/Daemons & Background Task Management Login Items, TCP listeners | permission & config hygiene, macOS posture, gitleaks (`dir --redact`), plist/BTM inventory, `lsof` |

macOS can deny access to the Background Task Management store in
`/private/var/db/com.apple.backgroundtaskmanagement/`. The format is undocumented.
If the store is unavailable, `scan.py` reports the gap and keeps the previous inventory.
It avoids the administrator prompt from `sfltool dumpbtm`.

On demand, `services.py` then asks System Events for the names and paths of **Open at Login** items.
This can prompt for Automation access. The result excludes background permissions.
Check those in **System Settings → General → Login Items** under **Background App Activity**.
The JSON field `login_items` supplies the Settings link and reports limited or unavailable results.

The [Mac Services list](../mac/Sjel/README.md#ports--services) skips empty launch plist dictionaries.
These include [Google Keystone placeholders](https://chromium.googlesource.com/chromium/src/%2B/main/chrome/updater/mac/setup/keystone.mm#193).
The security scan still fingerprints those files. Malformed files remain visible for review.

grype matches binaries and lockfiles against its vulnerability database
([anchore/grype](https://github.com/anchore/grype)). CycloneDX output gives the component count with
the matches. A target with 2 or fewer components has nothing grype can read, for example a Swift app
without a lockfile. That is "not scannable", not "clean".

For nested `Cargo.lock` files, the repository scan asks `cargo locate-project --workspace --frozen`
which manifest owns the lockfile. Both scanners ignore a member's lockfile when Cargo identifies
a different workspace root in the repository. If Cargo is unavailable or fails, the finding stays.

Grype and osv-scanner leave out linked worktrees inside a repository (`nested_worktrees` in `scan.py`). They are second checkouts of
the same project, and the autopilot must not commit in them.

osv-scanner ([google/osv-scanner](https://github.com/google/osv-scanner), optional) supplements
grype with OpenSSF `MAL-*` malicious-package advisories and lockfile matches. Findings are enriched
with CISA's Known Exploited Vulnerabilities (KEV) catalog (cached for 24h in
`~/.cache/sjel-security/kev.json`) and ranked by `priority` (`urgent`, `review`, `low`).

Needs You leaves out a match that only a publisher can fix: a formula without an upgrade, or an app with a recorded verdict.
`waiting_for_release_findings` counts these matches. A known exploited vulnerability, a changed signature and a new version always appear.
Pin an app verdict with `--version`, so that the next release opens it again.
Other Findings shows the reason for each target that Needs You leaves out. `LEFT_OUT_ORDER` in `triage.py` picks one if several apply.
An expired verdict hidden from the digest does not trigger a notification. An empty digest never notifies.

gitleaks runs with `--redact` ([gitleaks/gitleaks](https://github.com/gitleaks/gitleaks)).
The first scan of a repository reads its full history. Later scans read only the commits added
since then (`git rev-list --all --not <previous ref tips>`). The cache in
`~/.cache/sjel-security/gitleaks/` keeps the ref tips and the redacted rule, file, line, commit
and date. A new gitleaks version, a missing old tip (rewritten history) or `--rescan-secrets`
causes a full scan.

The history goes to gitleaks in slices of `GITLEAKS_COMMITS`. A repository gets `GITLEAKS_SECONDS` per scan. A larger
history reports `gitleaks timed out` and continues in the next scan.

gitleaks, grype and osv-scanner run at utility QoS (`taskpolicy -c utility`) with
`GOMAXPROCS=2`, so 4 parallel jobs use at most about 8 cores and yield to foreground apps.
The scan updates the grype database once at the start. Each grype call then skips the update
check (`GRYPE_NO_UPDATE_CHECK` in `scan.py`).
Each target runs `grype dir:`, not a cached `syft` SBOM. A cached SBOM saves little, because
every grype run loads its database. `syft` defaults also catalog differently and change the
matches (measured on 2026-12-21: up to 167 more per target). Look at `timing` in `scan.json`
and `last_stage_seconds` before you change scan speed.
`secrets.csv` keeps the repo, rule, file, line, commit and date. It does not keep the match,
the author or the e-mail address. The exclude list `~/Developer/.vault-history.git/info/exclude`
keeps `secrets.csv` out of the vault history.

Repository visibility comes from `gh repo view` on the `origin` remote. A repository without a
GitHub `origin` shows as `local`. An online scan always asks GitHub: one `gh repo list` call for your own
repositories, then `gh repo view` for each other one. An `--offline` scan uses the answers of the last
24 hours (`VISIBILITY_TTL_SECONDS` in `scan.py`).

The digest gates on every secret match in a public repository until `Security.md` has an `ok`
or `accept` verdict for it. In a private or local repository, a generic high-entropy match
(`GENERIC_SECRET_RULES` in `triage.py`) is counted as filtered noise. A provider-specific rule,
such as an AWS or GitHub token or a private key, becomes an action item. Sjel does not send a
match to a provider to check whether it is live: that would send the credential off the Mac.

## Output

Run `python3 security/report_paths.py` from the repository root to see the active report folder.
The scanner, autopilot, Sjel for Mac and `web/push-snapshots` use it for the generated CSV and JSON files.
By default they use the folder of `Security.md`. A separate vault selected with `SJEL_VAULT` always uses its own folder.
The dashboard, verdicts, tool radar, Markdown summaries, reviews and client reports stay in the vault.

### Switch to local reports

1. Install the Mac release that reads `~/.config/sjel/security-reports`. Wait for active scans and autopilot runs to finish.
2. Make a private folder such as `~/Library/Application Support/Sjel/Security` with mode `0700`.
3. Copy the generated CSV and JSON files below, including `github-alerts.json` when present. Compare each SHA-256 with its source.
4. Check that `generation` agrees in `scan.json` and `decisions.json`. Compare `findings_sha256` in `scan.json` with the copied `findings.csv`.
5. Save the absolute folder path on one line in `~/.config/sjel/security-reports`. Expand `~` before saving.
6. Check the path again. Refresh Security on the Mac and compare the scan time and counts before retiring any originals.

A missing, unreadable or invalid setting selects the vault. To switch back, first copy and verify any newer reports there.
Then remove the setting. Explicit output folders other than the configured one keep their own verdicts and Markdown summaries.

### Report files

| File | Holds |
|---|---|
| `scan.json` | Scan generation, scope timestamps, checked repositories, findings checksum, tool versions, totals, changes, scanner errors and `timing` (wall time and the slowest targets) |
| `decisions.json` | The one snapshot Sjel for Mac reads (`schema_version` 2, see [the fixture](fixtures/decisions-v2.json)): scan generation and scope times, all ranked actions, `should_notify`, safe hardening candidates, filtered-noise counts, one `reason` for each target that `left_out` lists, the project count per group, and each project's security updates with `route` (who acts) and `reason`. No source paths, commands or raw matches. Written in one atomic step. |
| `digest.md` | A short Markdown preview of the ranked actions |
| `delta.json` | Changes since the previous scan (new targets, version/Team ID drift, new urgent vulns, new/modified LaunchAgents, new exposed listeners except the Apple programs in `_APPLE_LISTENER_PATHS`, matched by the path from the kernel) and `Security.md` verdict expiry/drift alerts |
| `targets.csv` | One row per target, including bundle version, Team ID, Hardened Runtime, risky entitlements, and supply-chain issue count. Homebrew has one total row plus one row per formula with a finding |
| `findings.csv` | One row per target, package version and advisory. The first path is in `location`. Additional paths are a JSON list in `extra_locations`. Sorted by priority (`urgent` → `review` → `low`) and severity, with `source`, `kev`, `malicious`, and `priority` |
| `secrets.csv` | One row per possible leaked secret (git history and shell dotfiles; never secret values) |
| `supply_chain.csv` | Install hooks (`postinstall`), non-registry deps, `build.rs` exec/net calls, missing lockfiles, unpinned GitHub Actions, unpinned `npx`/`uvx`/`curl\|sh` runners |
| `posture.csv` | Package-manager guardrail gaps, overly permissive credential/`.env` files, app signing/entitlement issues, all non-loopback listening TCP ports with their program path |
| `persistence.csv` | LaunchAgents and LaunchDaemons with plist SHA-256 hashes for drift detection. A plist that `remediate.py schedule` or `shell/schedules/install.sh` wrote, or that `launchagent-confirm` recorded, is not drift while its hash matches the one recorded in `~/.local/state/sjel/security/managed-plists.json` |
| `chart.csv` | Critical and high count per target, for the `interactive-view` chart |
| `github-alerts.json` | The latest GitHub alert results for the project overview |
| `autopilot.json` / `autopilot.md` | Autopilot events for Sjel for Mac, and the last 7 days as a vault note: what needs you, the commits with their undo commands, everything else |

When the scanners link a GHSA and a CVE, the scan counts one advisory per package version
and target. It keeps the highest severity and lists alternate IDs in `aliases`. A rescan that
finds either ID still reports the advisory as open.

The scanner replaces each report atomically. `decisions.json` carries the scan generation, so its
decisions and projects always belong to one scan. The Mac rejects a snapshot without
`schema_version` 2 and asks for **Needs You → Run Full Scan**. A targeted rescan does not refresh
the clock for all projects. A partial scan refreshes only its own scope. Opening Needs You
refreshes the projects in the snapshot with `projects_overview.py --publish-queue`; it writes
nothing if the snapshot belongs to an older scan.
Only an explicit update check looks up new package releases. The cache cannot authorize a change.

A scanner that fails or times out on one target gives that target an `error`; the other targets
finish. A repository with such an error keeps its rows from the previous scan
(`keep_previous_rows` in `scan.py`), so a timeout never looks like a clean result.

The private `security-audit` skill covers triage, the four-lens tool audit and how to resolve a finding.

## Technology list

`stack.py` joins the technology notes in the vault (`Knowledge/Technologies/`) with the projects and the last scan.
Sjel for Mac shows the result in **Stack**. The run takes about a second, uses no network and never writes to the vault.
It writes `~/.local/state/sjel/security/stack.json` independently of the [scan output](#output). `--no-write` only prints.

| Part | Source |
|---|---|
| Use, alternatives, connections, package names | The `At a glance` table of a note. A technology without a note has a row in the tables of `Technologies.md`. |
| Verdict | `radar:` of the note. A `Verdict` row that starts with "Proposed" marks it as not confirmed. |
| Projects and versions | Direct dependencies from `package.json`, `pyproject.toml`, `Cargo.toml` and `go.mod`, to `FOLDER_DEPTH` folders deep. The version comes from the lockfile. |
| Installed version | `targets.csv`, for `brew:` and `app:`. It lists a formula only if the formula has a finding. |
| Findings | `findings.csv`, by registry and package. A finding inside a compiled npm package counts for that package. |

A package name is `<registry>:<name>`, see `ID_KINDS`. `file:<name>` matches a project that has this file, for tools that
no manifest declares (`file:uv.lock`). `cask:` matches nothing yet.

- **No note yet** lists packages that `NO_NOTE_MIN_REPOS` repositories declare and no note covers, at most `NO_NOTE_LIMIT`.
- **Problems** lists each malformed note, manifest or scan file. The readable parts of such a note stay in the list.
- **Not found:** dependencies of a script (`uv run --with`, `uvx`, inline metadata), Swift packages, `pnpm` and Yarn versions,
  system frameworks, and projects that are not in `~/Developer`.

## Repository map

`stars.py` lists the repositories that I starred, own, forked, contributed to or use. Sjel for Mac places them by topic in **Stack → Map**.
It asks GitHub through `gh`, sends only repository names and never changes a star. It writes `~/.local/state/sjel/security/stars.json`.
The app runs it once a day, on **Refresh**, and after **Add to Radar…**.

| Part | Source |
|---|---|
| Starred, own, forked | `gh`. A fork counts for the original repository. |
| Contributed | Pull requests that I opened in the repositories of others, and recent commits. The app shows how many were merged. The filter also counts a repository whose only pull request was closed without a merge. |
| In use | The [package list](#package-list). The package's own metadata names its repository. |
| Verdict | `radar:` of the technology note that links to the repository, and the status in `Tooling-Radar.md`. |

- **Left out on purpose:** the dependencies of `~/Developer/forks`, because their author chose them.
- **Not found:** packages that are not installed in the project folder, apps outside Homebrew, and other software without a
  GitHub address in its metadata. The package list still names them.

### Package list

`packages.py` lists what the projects declare and what is installed on this Mac. `stars.json` holds the result in `packages`, with each version,
each project that uses it, the verdict of its technology note and the number of open findings in the last scan, by severity. A finding of a fork is left out.
Global npm, uv, Cargo, Pi and Obsidian packages show no count: the scan covers each of these folders as one target and does not say which package has the finding.

| Source | Listed |
|---|---|
| Projects | Direct dependencies from `package.json`, `pyproject.toml`, `Cargo.toml` and `go.mod` |
| Homebrew | Formulae that were installed by name, and casks |
| Global tools | npm, uv and Cargo tools, Pi packages |
| Apps | Apps in `/Applications` and `~/Applications` that no cask installed |
| Obsidian | Community plugins of the vault. The public plugin list names their repositories. |

It leaves out what another package pulls in. The [security scan](#what-it-scans) covers those. Swift packages have no reader, because no project uses one from outside.

## Fix a finding

`remediate.py` applies a small set of allowlisted fixes. Each command shows a preview. Add
`--apply` to make the change. Sjel for Mac calls the same commands from the Security tab.

```bash
uv run security/remediate.py auto                                     # preview all safe Tier-1 posture fixes
uv run security/remediate.py auto --apply                             # apply safe posture fixes (with .bak rollback)
uv run security/remediate.py digest --format text                     # print calm plain-English security summary
uv run security/remediate.py suppress --target <t> --reason "<why>" --apply  # record time-bounded false-positive memory
uv run security/remediate.py file-perms --path ~/.npmrc               # tighten file mode
uv run security/remediate.py pkg-config --target npmrc|uv|bunfig      # add package-manager guardrails
uv run security/remediate.py update-all --format text                 # preview every project update up to "review" risk
uv run security/remediate.py update-all --apply --rescan --format text # apply them, then rescan the changed repos
uv run security/remediate.py answer --id <id> --evidence <hash> --answer <answer>  # give an answer that an item in decisions.json offers
uv run security/remediate.py launchagent-confirm --path <plist>       # record that I installed it, for its present content only
uv run security/remediate.py launchagent-bootout --path <plist>       # unload a LaunchAgent
uv run security/remediate.py verdict --security-md <path> --target <t> --verdict ok|accept|update|replace|audit [--version <v>]  # --version pins it
uv run security/remediate.py verdict --security-md <path> --target "<repo> secrets" --verdict ok --commits <id>...  # clear false secret matches in those commits only
uv run security/remediate.py verdict-draft --security-dir <dir> --target <t>  # version, findings and usage for a verdict
uv run security/remediate.py schedule --action status|enable|disable  # daily autopilot LaunchAgent
uv run security/remediate.py security-pin --path <dir> --package <p> --fix <version>  # force a fix beyond the range
uv run security/remediate.py history                                  # applied changes
uv run security/remediate.py rollback --id <id>                       # undo one applied change
```

### Decide

`security/decide` lists everything that Needs You counts, from the scan, the autopilot and the open fixes, with the command for each choice:

```bash
security/decide                                          # the list. --json for a program
security/decide accept <id> <id> --reason "<why>" --apply  # an advisory that does not reach us. It returns after --days
security/decide merge <id> --apply  # a Dependabot pull request that passed its checks
security/decide answer <id> confirm --apply              # an answer that the list offers
security/decide seen <id> --apply                        # read, nothing to do
```

`accept` writes the same rule as `remediate.py suppress`. The rule hides the advisory in the scan and in the notices of the autopilot,
also when GitHub reports it under its GHSA number. A malicious package, a known exploited one and a secret cannot be accepted.
A notice disappears when its advisory is fixed or settled. `autopilot.py watch` checks that without a scan.

### Answers

An item in `decisions.json` can offer `answers`, so that Needs You settles it with one tap on the Mac or the iPhone:

| Answer | Offered for | Effect |
|---|---|---|
| `confirm` | A new or changed LaunchAgent in the home folder | The same as `launchagent-confirm` |
| `renew` | A new version of an app with the verdict `ok` or `accept` | Puts the new version into the verdict's Revisit cell. The reason and the other conditions stay. |

`renew` is not offered when anything else about the app needs a look: a critical or high advisory that the verdict does not name, a known
exploited or malicious match, another signer, a refusal by Gatekeeper or a reached revisit date. A secret and a removal never have an answer.

`evidence` is a hash of what the scan found. `answer` refuses other evidence, and compares the file or the app on this Mac with the scan again.
The iPhone's answers wait on the [homelab](../web/README.md#answers-to-decisions), and `web/push-snapshots` applies them. The homelab can only
choose between answers that the scan of this Mac offers.

## Autopilot

launchd starts `autopilot.py run --scheduled` every hour. It runs once a day: after 09:00, at
least 20 hours after the last run, and on AC power or above 50 % battery. A run missed by sleep or
a low battery happens at the next chance. It runs a full scan, then treats each project
according to its group and update policy.

The other hourly starts only run `settle`. It reads GitHub and the local branches again and closes each notice that no longer holds:
a merged branch, a fixed or accepted alert, a closed pull request, a scheduled run that passes again. It takes a few seconds,
changes no project and never adds a notice. Without an answer from GitHub, every notice stays.

Another job can put its own notices there with `autopilot.py notice --scope <name>` and a JSON list of `key`, `title` and `detail`.
Each call replaces the notices of that scope. [`shell/auto-push`](../shell/README.md#automatic-push) uses it.

**Project groups.** The first folder under `~/Developer` states who owns the code. The group
decides the policy and the branch the autopilot may commit to (`FOLDER_GROUPS` and `GUEST_GROUPS`
in `projects_overview.py`). `<guest>` is your own branch: `guest_branch` in `~/.config/sjel/update-policy.json`, or `DEFAULT_GUEST_BRANCH`:

| Folder | Group | Policy | Commits go to | Also reports |
|---|---|---|---|---|
| `sjel/` | Sjel & Tools | `auto` | `autopilot/deps`, pushed | |
| `own/` | Personal & Home | `auto` | `autopilot/deps`, pushed | |
| `forks/` | Forks | `auto` | `autopilot/deps`, pushed | new commits on `upstream` |
| `collab/` | Collaboration | `auto` | `<guest>` only | Dependabot alerts, lockfile changes others pushed, monthly report |
| `clients/` | Clients | `auto` | `<guest>` only | Dependabot alerts, lockfile changes others pushed, monthly report |
| `_archive/` | Archived | `ignore` | nothing | |
| any other folder, your own GitHub account | Personal & Home | `auto` | `autopilot/deps`, pushed | |
| any other folder | Other | `watch` | nothing | |

For a folder that the table does not name, the owner of the GitHub `origin` decides (`project_group`). A repository
without a GitHub `origin` stays on `watch`.

A repository whose GitHub `origin` belongs to another owner also commits only on `<guest>`,
whatever its folder. The autopilot never pushes that branch, so nothing reaches upstream or a team
branch without you.

**Updates on a branch.** In a repository of mine with an `origin`, all updates go to the branch `autopilot/deps`
(`DEPS_BRANCH` in `autopilot.py`), and the autopilot pushes that branch. It never pushes another branch and never by force.
The commit is made in Sjel's worktree, so the checkout, its index and its branch stay as they are, also with uncommitted work.

- The branch starts from the pushed default branch, not from the checkout. So it never contains your unpushed commits.
  A folder that is not pushed yet waits.
- `push_deps_branch` refuses if the branch holds an unpushed commit that the autopilot did not make. Needs You names it.
- Needs You shows the branch with a link to its pull request form until the branch is merged or deleted.
  After a squash or rebase merge, delete the branch on GitHub. The next run starts it again from the default branch.
- Without an `origin`, a clean checkout gets its commits on the checked-out branch. A dirty one uses `autopilot/deps`, without a push.
- A dirty checkout of `<guest>` waits. The autopilot does not push `<guest>`.

**Merging `autopilot/deps`.** By default the branch waits for you. A `merge` entry in
`~/.config/sjel/update-policy.json` names the local branch that the autopilot may merge it into:

```json
{"merge": {"sjel": "main"}}
```

`run_merge` in `autopilot.py` then merges at the start of the next run, under all of these conditions:

- The checkout is clean and on that branch, and the repository has a completed scan.
- Each changed file is a manifest or a lockfile, and the [project check](#project-check) of its folder
  passes. A check that already failed before the update does not count as passed.
- The branch contains the present `main`. If `main` moved, the autopilot merges it in Sjel's worktree
  and runs the checks on the result.

The checkout only gets a fast-forward to the checked commit. After a conflict or a failed check, the
checkout and both branches stay as they were. A repository that commits on `<guest>` ignores the entry.

When `<guest>` is not checked out, the autopilot works in its own worktree of the repository,
`~/.local/state/sjel/security/guest-worktrees/<project>` (`guest_checkout` in `autopilot.py`).
Your checkout and its branch stay as they are. The first run creates `<guest>` from your HEAD.
Once your HEAD contains `<guest>` (you merged it), the next run moves `<guest>` up to your
HEAD. The worktree keeps its installed dependencies while at least 40 GB are free (`LOW_SPACE_BYTES`) and is detached between runs, so you can
check out `<guest>` yourself; while you have it checked out, the autopilot uses your checkout.
`autopilot/deps` uses the same mechanism, with one worktree per repository. Before the check, the
autopilot installs the locked npm packages in the worktree (`install_locked` in `remediate.py`).
The rescan reads your checkout, so a fix on `<guest>` shows as "check passed" until you merge
it. **Undo** reverts it on `<guest>`. If the worktree is ever dirty or broken, Needs You says
so; remove it with `git -C <repo> worktree remove --force <worktree>` and the next run makes a new one.

| Policy | What the autopilot does |
|---|---|
| `auto` | Applies security fixes and minor updates (`update-all --max-risk review`), then forces security fixes that the declared ranges block (see below). Requires a completed scan and a [project check](#project-check). Keeps a change only if the check passes or shows no new named failures. Commits only the manifest and lockfiles (`deps: …`), and names only the packages whose locked version changed (`changed_packages` in `remediate.py`), see [Updates on a branch](#autopilot). |
| `watch` | Never changes the project. Reports new advisories with their fix version, open Dependabot alerts (`gh api …/dependabot/alerts`), and lockfile changes that someone else pushed. |
| `upstream` | Never changes the project. Reports new commits on `upstream`, and flags them if they change dependency files. |
| `ignore` | Nothing. |

**GitHub.** Dependabot finds, and Sjel fixes and asks (`github_alerts.py`). Each run reads all repositories of
your own GitHub account with one `gh` query, also those without a checkout on this Mac:

- **Alerts without a checkout** show in Needs You. `security/decide accept` works for them too.
  A minor one without a fix does not count until the fix is there. Security features that are off on GitHub do not count either. Both stay in `autopilot.md`.
- **Alerts that the scan missed** in a checkout go to `github-alerts.json` beside `findings.csv`. The overview reads
  them like findings of the scan, so the policy, the project check and the risk tiers apply. An alert is left out if the lockfile here is
  already fixed. Needs You shows a critical or high one that the autopilot cannot fix.
- **Dependabot pull requests** come before the autopilot's own update (`run_pulls`). Sjel merges the pull request with the
  default branch in its worktree and runs the project check there. The answer decides:

  | Answer | What happens |
  |---|---|
  | Passes here, and on GitHub if it has checks | Needs You offers `security/decide merge <id>`. The autopilot leaves these packages to the pull request. |
  | Fails here | Needs You names the reason. The autopilot tries its own update. |
  | A release is younger than `COOLDOWN_DAYS` | Its code does not run yet. The pull request waits. |
  | `autopilot/deps` already has it | A note only. GitHub closes it after you merge the branch. |

  Sjel runs only a pull request that the Dependabot app opened in the repository itself, and that changes only manifests and
  lockfiles. `merge` takes only the commit that was checked. Without a checkout, the checks on GitHub decide.
- **Secret scanning and code scanning** of public repositories: each open secret is urgent, and critical or high code
  findings show once per rule. Sjel never reads the value of a secret. An analysis older than `ANALYSIS_DAYS` counts as off.
- **Features that are off** show in one notice, for public repositories and those with a checkout.
- **Verdicts go to GitHub** (`sync_verdicts`). A verdict that names a package or an advisory dismisses its alert as `tolerable_risk`.
  When the verdict ends, the alert opens again. Sjel opens only what it dismissed itself. GitHub never gets your
  reason. Malware and known exploited advisories stay open.

Turn on Dependabot alerts with `gh api -X PUT repos/<owner>/<repo>/vulnerability-alerts`, and its pull requests for security fixes
with `…/automated-security-fixes`. Leave the pull requests off where a workflow for pull requests runs on your own runner: it would
run the code of a new release there.
Without an answer from GitHub, the last file and the reported alerts stay. An offline run skips this step.

While a run applies changes, it writes the current step to
`~/.local/state/sjel/security/autopilot-progress.json` (`Progress` in `autopilot.py`) and removes
the file when the run ends. The file names the step, its position, the process ID and the last
run's duration (`last_run_seconds` in `autopilot-state.json`). `last_stage_seconds` holds the
seconds of each stage of the last run. A dry run writes no file.

The live library check (routine bumps from Bun, npm, uv, Cargo and Go) runs only for `auto`
projects. `watch` and `upstream` projects show their security advisories only.

Override a group or a single project in `~/.config/sjel/update-policy.json` ([example](update-policy.example.json) with every section):

```json
{"groups": {"Clients": "watch"}, "projects": {"forks/vector": "upstream"}}
```

**Severities.** Critical, high, KEV and malicious findings always become an update or a decision.
Medium, low and unknown findings become updates only in `auto` projects and only on the current
release line: no new major, no new minor of a 0.x version. Other findings at these severities
stay in `findings.csv` for review. A non-urgent fix that the autopilot cannot force is a
note, not an action. uv and Go would take the newest release, so Sjel limits them to the line of the fix.

**Security fixes beyond the range.** `remediate.py security-pin` forces one fixed version:

| Where the package is | Change |
|---|---|
| Direct npm/Bun dependency | Raises its spec in `package.json`, keeping the style (`8.4.1` → `8.4.2`, `^8.21.0` → `^8.23.0`). |
| Transitive npm/Bun dependency | Adds `"overrides": {"<pkg>": "<fix>"}`, only if every installed copy is on the fix's release line. |
| Cargo | `cargo update -p <pkg>@<locked> --precise <fix>`; Cargo refuses an incompatible version. |

The autopilot forces all such fixes of one folder together: one check and one commit, whose body lists each fix. If the check
fails, it forces them one at a time, so one bad fix does not block the others. Undo reverts the whole commit.

It refuses a change of release line (major, or minor for 0.x); that becomes an action item.
The exception is a fix inside a compiled binary (see [Update all projects](#update-all-projects)).
A local commit is not proof of a fix. Autopilot requires a successful rescan, a new generation,
a matching checksum for `findings.csv` and a checked repository with components and no scanner
error. It reports the advisory as fixed only if the rescan no longer lists it. Undo requires a
clean checkout.

**Incomplete scans.** The autopilot does not change a repository that has a scanner error or that is
not in the last scan (`mark_scan_gaps`). The other repositories still get their updates. If
`scan.py` itself fails, nothing changes in that run. Sjel reports an unresolved scan failure or a
failed step again each day (`DAILY_KEYS`). A missing osv-scanner is not a failure.

Sjel fingerprints the candidate manifest and lockfiles before the project check. If they change
during the check or before the commit, the autopilot stops and leaves the files for review.
Expand a commit in **Handled automatically** for the files, check, rescan evidence, diff and Undo.

**Release cooldown.** npm (`min-release-age`), Bun (`minimumReleaseAge`) and uv (`exclude-newer`)
hold back new releases themselves for 24 hours: `min-release-age=1` in `~/.npmrc`,
`minimumReleaseAge = 86400` in `~/.bunfig.toml`, `exclude-newer = "1 day"` in
`~/.config/uv/uv.toml`. Cargo and Go cannot, so the autopilot holds back routine Cargo and Go
releases younger than `COOLDOWN_DAYS` (`autopilot.py`), using the publish time from crates.io and
proxy.golang.org (cached in `~/.cache/sjel-security/release-times.json`). The autopilot does not
hold back Cargo and Go security fixes. npm, Bun and uv cannot tell a security fix apart, so they
hold back every release, fixes included: a fix younger than one day waits until it is one day old.
The posture check tests only that each key exists, not its value.
uv writes the cooldown into each `uv.lock`. CI that runs `uv run --locked` must set
`UV_EXCLUDE_NEWER: '1 day'`, or uv reports the lockfile as stale.

**Undo.** `autopilot.py undo --repo <repo> --commit <sha>` (or **Undo** in Sjel) reverts an
autopilot commit, reinstalls the packages, and snoozes those versions so the next run does not
reapply them. It refuses commits that the autopilot did not make.

**Agent-prepared fixes.** A security fix in an `auto` project that no rule can apply (a major
or SDK upgrade, a package no manifest owns, a fix that needs code changes) goes to `prepare.py`.
It gives the fix to pi on its own worktree and branch `autopilot/<package>-<version>`, inside
the [`agents/contain`](https://github.com/larsboes/agent-config/blob/main/contain/README.md) sandbox. It then runs the smoke test and
commits the result on that branch only. Sjel shows **Land** (fast-forward or cherry-pick into the
checkout, then reinstall; nothing is pushed) and **Discard** (delete the branch, snooze the
version). If the agent changes nothing, its reason shows instead. Fixes that wait for an
upstream release are not given to the agent.

The scheduled run prepares nothing until you turn it on in `~/.config/sjel/update-policy.json`.
**Prepare with pi** in Sjel runs one fix at any time:

```json
{"prepare": {"agent": "pi", "max_per_run": 2, "allow": ["opencode.ai"]}}
```

`allow` adds the model provider's domains to the sandbox allowlist (profile `dev` is always on).
The defaults are in `prepare.py` (`DEFAULT_SETTINGS`).

```bash
uv run security/autopilot.py prepare --key <project>:<package>:<version>
uv run security/autopilot.py land --key <project>:<package>:<version>
uv run security/autopilot.py discard --key <project>:<package>:<version>
```

Each step runs on its own: a failing step becomes an action item and the others still run. Sjel
warns if the last run is more than 48 hours old.

For every policy except `ignore`, it also flags pinned Node, Python and Go versions
(`.nvmrc`, `.node-version`, `engines.node`, `.python-version`, `requires-python`, `go.mod`)
that are end-of-life or end within 90 days. The dates come from
[endoflife.date](https://endoflife.date/docs/api/v1/), cached for 7 days. Only the product name
is sent.

**GitHub Actions.** In `auto` repositories it updates `uses:` references within the same major
version and keeps SHA pins as SHA pins (`@<sha> # v7.0.2`). It pins movable major tags (`@v7`)
to the commit they point to now, so the code does not change. It commits only the workflow
files. Major updates and branch references (`@main`) are reported. `watch` repositories get a
report only. Repositories whose Dependabot config covers `github-actions` are left to Dependabot.

**Scheduled runs.** For each `auto` repository it asks GitHub for the newest finished run of each scheduled workflow.
A failed one becomes an event with its link. The event goes away after a later scheduled run that passes.

**Client reports.** On the first run of each month it writes one dependency report per `watch`
repository to `Clients/<repo> YYYY-MM.md` next to `autopilot.md`, linked to the client's
project note in the vault. It lists open advisories, Dependabot alerts, runtime end-of-life and
available updates, with repository-relative locations only, so I can forward it.

It upgrades safe global tools: Homebrew formulae without a major bump, pin, or installed
dependents; uv tools and global npm packages without a major bump. The rest is listed for review.
The Homebrew rule lives only in `classify_brew_formulae`; Sjel for Mac gets the same risk labels
through `autopilot.py brew-plan`.

Results go to `autopilot.json` beside `scan.json` and to `autopilot.md` beside the dashboard. Sjel for Mac shows them in the Projects tab,
with an **Autopilot** count for unseen events. A macOS notification reports only new events
that need a decision. Commits do not notify; they are listed in `autopilot.md` and in Sjel.

```bash
uv run security/autopilot.py run --dry-run --skip-scan   # show what it would do now
nice -n 10 uv run security/autopilot.py run              # one run now, at low priority like the daily job
uv run security/autopilot.py ack                         # mark all events as seen
uv run security/autopilot.py ack --key <key> --time <time>  # mark one event as seen
uv run security/autopilot.py undo --repo <repo> --commit <sha>
```

### Update all projects

`update-all` plans one job per directory and package manager that owns the update.
It checks every reported location, so a fix can reach several lockfiles in one repository. A directory
with `bun.lock` and `Cargo.toml` gets a Bun job and a Cargo job (`update_manager` in
`remediate.py`). A finding inside a
compiled binary maps to the package that ships it: Go `stdlib` in
`node_modules/@esbuild/darwin-arm64` becomes `bun update esbuild` in the project directory.
A library inside a Python wheel in `.venv` maps to that wheel (`python_distribution` in `projects_overview.py`).
Only a newer release of that package can bring the fix, so the overview asks the npm registry
for its latest version:

| Installed release | Plan |
|---|---|
| Older than the latest | Updates in range, then raises the spec to the latest release, also across the release line (`^0.25.12` → `^0.28.2`). The smoke test decides whether it stays. |
| The latest | Skipped as "waits for upstream" (TypeScript 7 ships `golang.org/x/text` inside its Go binary). Nothing to do until a new release. |
| Unknown (offline) | Updates in range only. |

A security fix is the lowest fixed version on the current release line, never a downgrade.

| Option | Effect |
|---|---|
| `--max-risk safe\|review\|breaking` | Highest risk tier to include. Default `review`: security fixes, patch and minor updates. |
| `--security-only` | Skip the live outdated check and apply only fixes from the last scan. |
| `--group <name>`, `--project <name>` | Limit to one group or one overview project. |
| `--no-tests` | Do not run smoke tests. |
| `--rescan` | After `--apply`, run `scan.py --only repos --target` for each changed project. |

#### Project check

Sjel uses the project's `test` script, else its `build` script, `cargo test`, `swift test`,
`go build ./...` or the Python tests (`detect_smoke_test_command`). A project without a `test` or
`build` script can declare its check. A declaration never replaces a check that Sjel finds itself.

| Manifest | Declaration |
|---|---|
| `package.json` | `"sjel": {"check": "typecheck"}` names one of its `scripts` |
| `pyproject.toml` | `[tool.sjel]` with `check = ["uv", "run", "check.py"]` |

In a repository without a manifest at its root, Sjel finds the manifests in folders at depth 1 and
2, also a package inside another package. A linked worktree (`git worktree add`) is no project.

**Worktree setup.** Use `checks` in your own `~/.config/sjel/update-policy.json` for files
missing from a separate worktree. Key each entry by the exact project folder under
`~/Developer`, including the subfolder that owns the check. For example:

```json
{
  "checks": {
    "own/example/web": {
      "copy": ["local/test.json"],
      "setup": ["/usr/bin/make", "generate"]
    }
  }
}
```

Both fields are optional. The autopilot installs locked packages, copies the files, then runs
setup once before the update job or merge check. This applies only to its `autopilot/deps`
and `<guest>` worktrees, not your checkout, dry runs or agent-prepared branches.
Setup never replaces a project check.

- `copy` refreshes each file at the same relative path. Git must ignore it in both checkouts.
  Use regular files, not links. Do not copy secrets. Project code can read the files, and
  the worktree keeps them between runs.
- `setup` is an argument list with an absolute executable path. Sjel runs it directly in
  the project folder, without a shell. Only use commands and projects you trust.
  Use a regular policy file that you own, not a link. Remove group and other write permissions.
  Repository declarations cannot supply setup.
- A failed copy or command stops the job. Leave HEAD unchanged and produce only ignored files.
  Sjel omits command output from events. Run the command in the worktree to diagnose a failure.

#### Check and rollback

For each job, `project-update` backs up the manifest and lockfiles, then runs the project check
after the update, at low priority. Only if the check fails does it restore the old packages and run once more, to compare. A failed update command or a new test failure
restores the files and reinstalls the packages. If the test also fails without the update,
Sjel compares the names of the failing tests (pytest, unittest, cargo, Bun, Vitest, tsc and Go
errors): no new name keeps the update, a new one restores it. If no names can be read, the
update stays unverified and the result says so. A Python project that uses pytest runs
`uv run --with pytest pytest -q`. One failing project does not stop the others.
A busy Mac can push a good test over its time limit. So a check that fails only on the time limits of Bun or Vitest tests runs
once more, and the second result counts (`_only_timeouts`). This also applies to merges and Dependabot pull requests.
`--progress-file <path>` rewrites a JSON snapshot (project, step, elapsed time, last
duration from `~/.local/state/sjel/security/update-durations.json`) at every step; the Mac
sheet shows it as a live checklist with a time estimate.
Sjel for Mac calls the same command from **Update All…** in the Projects tab and from **Update…** on each project.
Without `--project`, `update-all` plans only projects with the `auto` policy. A client or fork
is updated only from its own row.

Every applied change appends a record to `~/.local/state/sjel/security/remediation-log.jsonl` (with sensitive token lines redacted from diffs).
A file change also keeps a `<name>.sjel-<time>.bak` copy next to the file, which `rollback` restores.
Local time-bounded false-positive rules live in `~/.local/state/sjel/security/decision-memory.json` and auto-invalidate on version drift, expiry, `MAL-*`, or CISA KEV matches.

## Limits

- grype matches by package name and version. Bundled libraries with common names (`ffmpeg`,
  Go `stdlib`) produce matches that need a check against the advisory.
- Homebrew formulae are not in OSV or the grype database as their own ecosystem. grype sees
  only what the binaries and bundled lockfiles inside the Cellar declare.
- Installed Ruby gems ship their own development `Gemfile.lock`. Those files never load, so
  scans of installed software skip them (`INSTALLED_GRYPE_EXCLUDES` in `scan.py`). The loaded
  gem versions come from `specifications/*.gemspec`.
- Some lockfile entries name a toolchain, not installed code: the CocoaPods `Flutter` pod (always
  1.0.0) and the `sdks:` lower bounds in `pubspec.lock`. grype matched them against SDK advisories.
  The scan skips them (`TOOLCHAIN_PLACEHOLDERS` in `scan.py`). It does not check the installed
  Flutter or Dart SDK.
- gitleaks scans committed history in repos plus top-level shell dotfiles; it does not scan
  arbitrary untracked files inside repositories.
- Static supply-chain checks inspect direct `node_modules` hooks, lockfiles, `build.rs`, and
  known agent configs; deep transitive code auditing is still Job 2 of the skill.

Requires `grype`, `gitleaks` and `uv` (`brew install grype gitleaks uv`). `osv-scanner` and `gh` are
optional (`brew install osv-scanner gh`).

## Tests

```bash
uv run --directory security python run_tests.py
```

`test_update_flow.py` covers scan failures, dirty checkouts, severities and project checks.
Each test module imports `_test_home` first, so tests use a temporary HOME and never touch the
real state, cache or config folders.

The live end-to-end check is opt-in. It needs the network, bun and the scanners, and takes
one to four minutes. In a temporary folder it pins a vulnerable `minimist`, then runs the real updater,
scanner, commit, rescan and Undo. It checks a dirty lockfile (fix on `autopilot/deps`), a failed project check, the fix,
a repeat run without a second commit, and that the advisory is open again after Undo. Nothing
outside the temporary folder changes.

```bash
SJEL_LIVE_E2E=1 uv run --directory security python -m unittest test_e2e_autopilot -v
```
