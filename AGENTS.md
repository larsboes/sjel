# Sjel agent rules

Use the [vision](docs/Vision.md) to choose between options and to rank open work. Ask only when it does not decide.
Read [Design](docs/Design.md) before you change or design a screen. Save new wishes about the look there.

The README says [which data has which home](README.md#where-data-lives), and how to move a kind of data.
The private repository `~/Developer/sjel-private` is the overlay for data and settings. Its `docs/README.md` names the current focus and holds workstreams, tasks, experiments and research.
The direction and the long-term plans are there too, in `Projects/LifeOS/LifeOS.md`.
Follow the nearest `AGENTS.md` and the tool’s README. Work inside the affected tool; keep its
build and dependencies independent.

## Already there

Look here before you make something new. The global section "Use what exists" has the rule.

| You need | It is in |
|---|---|
| A tool | The table in the [README](README.md) |
| A trained room, its photos and cameras | `~/Library/Application Support/Sjel/Captures`. `uv run --locked room_capture.py list` in `room-capture/` shows them. `train` keeps the previous pair. Use `versions` and `restore` for earlier trainings. |
| A room scan | The vault, as the [Room capture](room-capture/README.md#data) and [Rooms](web/README.md#rooms) sections say |
| Live records, scans and trained views | The [web app](web/README.md) on the homelab. [`web/record`](web/README.md#from-a-shell) reads and changes tasks, goals and other records from a shell. |
| A screen, its logic or its look | The native app and `web/`. Compare both before you design a third version, and keep the same default view. |
| Results, measurements and rejected ideas | `~/Developer/sjel-private/docs` |

## Web or Swift

The best fit decides, for each screen. A new screen that shows, connects or explores records starts as a web page inside the apps:
one page serves the iPhone, the Mac and the browser, and a trial takes minutes instead of an app release.

| Build it in | When |
|---|---|
| Web, shown inside the apps | A new view of the records. A web library, the technique or the interface gives a better result, such as the map, the graph, 3D or a free canvas. The interaction still needs quick trials. |
| Swift | Native has better functions for it or shows it better: sensors, sound, sleep, widgets, Siri, the Watch, Photos, Calendar, quick capture, live travel, and what must open at once or without a network. |

- **One view for one job.** Extend the one map and the one graph with a layer or a filter. Do not add another map, graph or tab.
- **A web page must feel like a part of the app.** It uses the tokens, light and dark, has no menu of its own, opens with the right record, leads its links to the right tab, and says so when it shows a saved copy. [Single web screens](web/README.md#single-web-screens) has the frame. Do not add an entry for the whole web app.
- **A web page stays until its native screen is really good enough.** Do not port a page only because it is web. When the owner asks for a native version, compare both side by side: looks, functions, speed, offline. Port what the web page does better first. Then the owner decides.
- **A native screen also stays** until the owner asks for its removal. It can be hidden.
- **The owner can switch the apps to native.** Settings → Screens has **Best of Both** and **Native Only**. A new web page needs an answer in `SjelWebArea.standIn` of each app:
  the native screen that does the same job, or none.
- **A new screen starts hidden.** It gets a row in `LibraryScreen` (iPhone) and `SjelTool` (Mac), off by default. The owner decides which screens show. [Design](docs/Design.md#both-devices) has the structure.
- **Say why a page is web** in the table of [Single web screens](web/README.md#single-web-screens).
- Share the server and the records. A rule about the records lives on the server.
- The browser keeps the whole web app with its menu, for prototypes and other computers.

Personal data and settings never go into this repository, also not as an example or a default. [This repository is public](#this-repository-is-public) names their homes.

## Keep the Mac cool

- **Before joining a build queue**, use `shell/build-slot --status`. Let one session own the combined gate and release.
- **For a small edit**, `bash shell/verify-all --quick --plan` previews the [focused checks](shell/README.md#checks-while-editing).
  Drop `--plan` to run them. Keep `--changed` for the batch.
- **Run selective checks for what you changed.** Run the smallest type check, test or build that covers the files you edited (for example `bun run check` and focused `bun test` for `web/`, `ruff` for Python). Do not rebuild Swift or run unrelated suites when no Swift files changed.
- **While editing** use `web/smoke --page /explore` or `web/smoke --flow "graph to map"` on a current web build. In `ios/Sjel`, `bash deploy.sh --test ExploreTests` selects a unit test class. Substitute the page, flow or class you changed. Keep the combined gate for the batch.
- **After the last simulator check** shut down a simulator used only for this batch once no session is using it. Leave other devices and shared build services alone.
- **Swift changed:** test the changed package or app. `bash shell/verify-all --changed` picks the suites that a change can reach and skips each one that already passed.
  It leaves out the [iPhone UI flows](ios/Sjel/README.md#build-and-install). They run each night, not before a release.
  Leave `verify-all --all` to the nightly run, or run it when the owner asks.
- When asked to test, run the smallest test that checks the change.
- Let macOS manage temperature during builds, tests and room reconstruction. Keep the [job limits](shell/README.md#build-load) and the shared build slot.
  Never use `SJEL_FAST=1` without explicit approval for that run.
- `build.sh`, `deploy.sh`, Swift checks in `verify-all` and [room reconstruction](room-capture/README.md#limits) take the build slot automatically.
  Run other heavy commands through `shell/build-slot <command>`, including `swift test`.
- If asked to stop, stop this run and verify that its child processes exited. Leave other sessions alone.
- Keep the required release checks before a release.

## Clean-code gate

The global prompt's Code changes and Verify sections apply. Sjel adds these, before you call a change done:

1. **No shared layer across tools.** Keep a helper in the affected tool or in the feature package that owns the contract. Similar code in independent tools does not justify a repo-wide utility package or shared build layer. The sole exception is the root [`Package.swift`](Package.swift), which runs the six non-Soundscape Swift package test suites in one build graph so `SjelKit` compiles once; individual `Package.swift` files stay independent for XcodeGen and standalone builds.
2. **Generated copies follow their source.** If a platform needs generated copies, update them from the source and check that they agree. Keep compatibility code only for an explicit migration.
3. **Keep the diff about the job.** Do not rename for style or split a file only to reach a line count.
4. **Verify what you changed.** Run the smallest type check or test covering the edited area. Add a focused regression check for bugs where practical, distinguish a passing build from a live check, and use temp roots (never real user state). Always state what you did not run or verify.
5. **Repo gate before a merge of a batch.** `bash shell/verify-all` runs every tool's tests plus `ruff` (lint and format check), `typos`, `shellcheck`, the offline doc link check, and `shell/check-readme-index` (configs: `ruff.toml`, `_typos.toml`) and exits 0 when all pass. Use `--changed` when checking a batch of edits; use `--all` after an Xcode or macOS update. A new test suite goes into `shell/verify-all` in the same change. The gate also runs `uvx ruff format --check`, so format each Python file you change with `uvx ruff format <file>`.
6. **Close the loop in the notes** (`~/Developer/sjel-private/docs`). Tick the task items that your change completes, with the commit. When it completes the next step of a project, set the new one with [`web/record`](web/README.md#from-a-shell), not in the note. Add the follow-ups you flagged. Do not tick an item that you did not verify.

## Improvement sweep

When you finish a task, or the owner asks "anything to improve?", check these items and
report the findings with a recommendation (see "Decide or ask" in the global prompt):

| Check | Command or place |
|---|---|
| Repo gate | Use `shell/gate-log` to review the nightly `--all` run. Follow the [clean-code gate](#clean-code-gate) for this change. |
| uv locks match the release cooldown (`exclude-newer` in `~/.config/uv/uv.toml`) | `uv lock --check` in each folder with a `uv.lock`; fix with `uv lock` |
| npm updates | `npm outdated` in `gatherings/` and each `obsidian/` plugin; majors need a decision |
| Stale tasks | open items the code already does (`~/Developer/sjel-private/check` catches closed notes with open items) |
| Profile review | `~/Developer/agent-config/prompt/prompt profile`; when a review is due, ask the owner to check **About Me** in Sjel → AI Agents |
| Leftover lanes and builds | `shell/lane` lists the lanes, and more than its limit are too many. `shell/clear-builds --help` clears the builds of one checkout. Remove your own folders in `/tmp` |
| Leftover old names | `rg -i smiverk`; rename only internal names, not the compatibility identifiers in the [README](README.md) |

**Suggest improvements without being asked.** At the end of a batch, name the one to three that would help most in daily use, best first, each with its
cost in one line. Start the first one when it is local, reversible and fits the vision. Save the others in the owning note. Do not repeat a rejected one.

## Work in parallel

The session that talks to the owner is the lead. It chooses its mode for each piece of work and may switch at any time without asking:

| Mode | When | The lead | Workers |
|---|---|---|---|
| Alone (default) | One piece, or pieces in the same files | Does everything | None, or read-only research |
| Orchestrating | At least two independent pieces in different files | Writes the prompts, does one piece itself, reviews and joins the rest | Write code, one piece each |

**Workers build and test their own piece.** The lead gets code that compiles and that somebody looked at. The [build slot](#keep-the-mac-cool) runs one
heavy command at a time for all of them, so several workers do not heat the Mac more than one does. They wait for each other instead.

| | Lead | Worker |
|---|---|---|
| Read, search, write code, commit to its own branch | yes | yes |
| Checks, builds and tests of its own piece: `bun run check`, `bun test`, `swift test`, web and app builds, `web/smoke --page`, a simulator | yes | yes, the smallest that covers the change |
| The gate for the whole batch: `verify-all --changed`, `github-check` | yes, once | no |
| Merge, push, install, release, edit the notes | yes | no |

Write this table's worker column into each worker's prompt, with these rules:

- Run each heavy command through `shell/build-slot`, unless the tool takes the slot itself. Never use `SJEL_FAST=1`.
- Use an own port, browser session and simulator. Stop them at the end. Never stop those of another session.

- Research across many files, and the review of a risky change: a read-only subagent, without a worktree. The lead saves the findings.
- Code: at most three workers at once. Name the files that each worker owns in its prompt.
- Sessions of other leads share the [build slot](#keep-the-mac-cool).

**Use one worktree and one branch per code change**, also when you work alone. Other sessions use the main checkout.
Only a change to prose or a single small file may go directly to `main`. The notes in `sjel-private` always do.

| Worker | Start |
|---|---|
| Claude subagent | The lead runs `shell/lane start <name>` and gives the folder in the prompt. A lane is already compiled, a new worktree is not. |
| Pi | `handoff start` from the `pi-handoff` skill |
| Antigravity or a second Claude Code | `shell/lane start <name>`, write the task to `.build/task.md` there, then start it in auto mode in a Rex pane in that folder |
| The session itself | `shell/lane start <name>` |

**A worker** commits to its branch. It reports the branch, what it changed, what it ran with the result, what it did not check, and the follow-ups.

**The lead** merges finished branches as one batch:

1. Read each diff. Compare it with the task and look for removed behavior.
2. Rebase the first branch onto `main` and each next branch onto the one before it.
3. Run `shell/github-check` on the last branch when the batch reaches an app. For a [small change](#small-changes-release-first) it returns at once.
   Otherwise GitHub runs the full app suites, and the Mac stays free.
   Then run `bash shell/verify-all --changed` once for the whole batch. It reuses those results. Without a network, or when GitHub fails for a
   reason of its own, `verify-all` runs the suites here.
4. In the main checkout, run `git merge --ff-only <last branch>`. If Git refuses because of another session's files, stop and tell the owner.
5. Push. Update the notes in `~/Developer/sjel-private/docs`, then commit and push them there. Run `shell/lane done <folder>` for each lane.

Ask the owner only when a conflict needs a product decision.

A new worktree compiles everything once, so the few lanes are used again. Do not move or delete a lane: the builds depend on its path.
When all lanes are in use, finish one first. `shell/lane` lists them.

## Release the apps

The owner authorizes routine Sjel rebuilds, releases and deployments without another request.
After the checks pass, push the finished batch to `main` and deploy the affected services.
Install native changes through `shell/release` on the affected platforms. Skip unchanged platforms.
Keep the release checks, build slot and night guard. Follow any narrower instruction for the current task.

| Command | Result |
|---|---|
| `shell/release --pending` | lists the app changes on `main` since the last release |
| `shell/release --check` | repeats every suite, also the ones that passed today, and both builds, without a tag or an install |
| `shell/release` | checks the pushed `main`, tags it, and installs that commit on the iPhone, the Watch and the Mac |
| `shell/release --mac` or `--phone` | the same for one side |

**Use plain `shell/release`.** It reuses each result of the last day whose files did not change, and runs no iPhone UI flow.
Do not run `--check` or `verify-all --all` first: the nightly run already repeats everything. Use them only when the owner asks for a complete run,
or after an Xcode or macOS update.

### Web changes go out alone

The apps load their web pages from the homelab. So a change in `web/` reaches the iPhone and the Mac without a build, a tag or an install of an app.

1. Work with `bun run demo` in `web/`. It shows each saved change at once.
2. Run `bash shell/verify-all --changed` and merge. Without a Swift file in the batch it runs no Swift suite.
3. Run [`web/release <node>`](web/README.md#run-on-a-node). Do not run `shell/release`.

- Keep Swift out of the batch. Put a native change that the page does not need into its own commit, and release the page first.
- A page needs Swift only when the apps list it for the first time, or when a native screen reads a field that changed.
  Open the page in the browser or through a link until the next app release.

### Small changes release first

The owner chose this on 2026-12-31: a small change goes out before the full app tests, which take 11 minutes. Sleep, alarms and stored data still wait.
[`affected`](shell/affected) decides, not the session. `shell/affected --waits` prints each reason to wait, and nothing for a small change.

1. Before the merge, run the test class of what you changed and look at the change in the simulator or in a drawing. The gate no longer does it for you.
2. Merge and release as usual. The Swift packages, the web app and the light checks still run before the release.
3. Then run `shell/github-check --after` in the background, and tell the owner that the full tests still run.
4. If they fail, fix the fault at once and release again. Until `main` passes, each release waits for the full tests.

- If a small change can still harm sleep, an alarm or stored data, use `shell/github-check --always`. Then add its file to `WAITS`.
- Never split a change, or reword a line, to get below the limit.

### Tags and installs

The tag is `v` and the date, such as `v2026.12.23`. A second release on that day ends in `.2`. The release command pushes its tag; do not create one by hand.
`build.sh --install` and `deploy.sh` refuse a checkout that is not a clean tagged release. Use `--unreleased` only when the
owner approves that install.

Before the merge, check a UI change with a snapshot test or the simulator. Add what only a device can show to
`docs/Tasks/Live checks.md` of the private notes. After a release, open the changed views in the running app.

Never install during a Sjel night. Both install scripts refuse while a night or nap
runs on that device ([night guard](soundscape/README.md#night-guard)). Use `--allow-during-night` only when the owner
approves that install.

## This repository is public

Each push to `larsboes/sjel` publishes at once, with every commit, message and mail address in it.

- Write no fact about a person, a home, an account or a device here. It goes into `~/.config/sjel`, `sjel-private` or the vault.
- The [hooks](shell/README.md#private-values) stop known private values and secrets. They cannot see a personal fact in a sentence, so read the diff before you push.
- Never use `--no-verify`. If a hook stops you, remove the value from the commit itself. A later commit does not unpublish it.
- Commit with the name and address that Git is set to. The push hook refuses the address of anyone else. Do not propose another address.
- Push only `main`, a branch for a pull request, the `check/` branch of `shell/github-check`, or the tag that `shell/release` makes. Never use `git push --tags`, `--all` or `--mirror`.
- Never add a self-hosted runner. A pull request from a stranger could run code on it.
- The history before 2026-12-27 is private and not on GitHub. Never push it or add it as a remote here.

## Code Review Rules

[Claude](.github/workflows/claude-review.yml) and Codex read these rules when they review a pull request. They only comment.

- **Private values:** flag a name, address, account, device or real record in code, tests, samples or text. This repository is public. Invented data is fine.
- **Records:** flag a write that can lose a field it does not know, skip the revision check or leave no undo.
- **Results:** flag code that replaces or deletes a scan, a training, a backup or another stored result without keeping the old one.
- **Night:** flag an install, restart or sound that can happen while a Sjel night or nap runs.
- **Access:** flag a route, socket or script that answers without the login check of its neighbours.

## Install what you change

For the apps, follow [Release the apps](#release-the-apps). Install other changes once they pass `shell/verify-all --changed` and reach `main`.

| Changed | Command | Check |
|---|---|---|
| Agent prompt (`~/Developer/sjel-private/agents/overlay/prompt/`) | `~/Developer/agent-config/prompt/prompt apply` | `~/Developer/sjel-private/agents/check-setup` exits 0 |
| Agent overlay (`~/Developer/sjel-private/agents/overlay/install.json`) | `~/Developer/agent-config/install` | `~/Developer/sjel-private/agents/check-setup` exits 0 |
| Obsidian plugin (`~/Developer/obsidian-config`) | the command in [obsidian/README.md](obsidian/README.md) | reload the plugin in Obsidian and open its view |
| A tool with a LaunchAgent | the reload command in its README | `launchctl print gui/$(id -u)/<label>` |
