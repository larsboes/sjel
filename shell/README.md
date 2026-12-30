# Shell

The terminal setup for this Mac and the repo-wide checks.

| Path | What it does | Check |
|---|---|---|
| [`machine.zsh`](machine.zsh) | Interactive shell setup. `~/.zshrc` sources it. | — |
| [`home/`](home) | Dotfiles: zsh, git, Ghostty, atuin, bat. | `shell/link --check` |
| [`link`](link) | Links each file in `home/` into the home folder. Changes nothing for a conflict. | `python3 -m unittest shell/test_link.py` |
| [`agent-env`](agent-env) | Keeps the agents' environment variables in the macOS keychain. `~/.zprofile` runs `agent-env load`. | `python3 -m unittest shell/test_agent_env.py` |
| [`keys`](keys) | Saves, replaces and removes [API keys](#api-keys) in the macOS keychain. Never shows a value. | `python3 -m unittest shell/test_keys.py` |
| [`private-values`](private-values) | Copies [all settings](#private-values) to iCloud Drive, and back on a new Mac. On by default. | `python3 -m unittest shell/test_private_values.py` |
| [`check-personal`](check-personal) | Finds your own private values in files, commits and pushes. Prints the place, never the value. The [hooks](#private-values) run it. | `python3 -m unittest shell/test_check_personal.py` |
| [`Brewfile`](Brewfile) | The Homebrew installs on this Mac. | `brew bundle check --file shell/Brewfile` |
| [`schedules/`](schedules) | Opt-in LaunchAgents for rail, security, feed triage, the [night queue](https://github.com/larsboes/agent-config/blob/main/night-queue/README.md) [reading cache expiry](../vault-intake/README.md#run-a-local-reading-batch) and the web app's [overview files](../web/README.md#run-on-a-node) [backup copy](../web/README.md#backup), [unlock](../web/README.md#unlock-after-a-restart) and the [history of goals](../web/README.md#goals-and-the-board). Select the last five by name. `schedules/install.sh [label …]` loads them. `--uninstall` removes them. | `launchctl print gui/$(id -u)/<label>` |
| [`verify-all`](verify-all) | The repo gate: each tool's tests, then ruff, typos, shellcheck, doc links and the README index. A check whose files passed before is [not repeated](#build-load). `--all` runs everything and adds the Swift packages, the record contract and the Apple apps. Checks run at the same time, except the two Xcode builds. A file that changes during the run fails it. | exits 0 |
| [`gate-log`](gate-log) | Lists the checks that failed and passed with the same files, the slowest checks and the waiting time of the build slot. | `python3 -m unittest shell/test_gate_log.py` |
| [`record-contract`](record-contract) | Tests the record store of the apps against the real web app with invented records. `verify-all` runs it after a change of `sjel-kit/` or of a web file that the record store imports (`STARTS` in [`affected`](affected)). | `python3 -m unittest shell/test_record_contract.py` |
| [`queue`](queue) | Runs the web, Python and shell checks of the current commit on the homelab [job queue](#job-queue). | `python3 -m unittest shell/test_queue.py` |
| [`build-slot`](build-slot) | Runs one heavy command at a time on this Mac ([build load](#build-load)). | `python3 -m unittest shell/test_build_slot.py` |
| [`time-limit`](time-limit) | Ends a command and everything that it started after a number of seconds. | `python3 -m unittest shell/test_time_limit.py` |
| [`lane`](lane) | Hands out the worktrees for code changes, so that a session starts in a compiled one. | `python3 -m unittest shell/test_lane.py` |
| [`clear-builds`](clear-builds) | [Preview or clear generated builds](#build-cleanup). The low-space rule runs after `lane done` and `release`. | `python3 -m unittest shell/test_clear_builds.py` |
| [`release`](release) | Checks the pushed `main`, tags it and [installs native changes](../AGENTS.md#release-the-apps) on the Mac, iPhone and Watch. `--pending` lists what waits. `--plan` [previews the work](#preview-a-release). | `python3 -m unittest shell/test_release.py` |
| [`background`](background) | Runs a long command apart from the session that starts it ([background tasks](#background-tasks)). | `python3 -m unittest shell/test_background.py` |
| [`check-readme-index`](check-readme-index) | Fails when a top-level folder has no README or the root README does not link to it. | exits 0 |
| [`audit-sjel-ui.sh`](audit-sjel-ui.sh) | Takes background screenshots of Sjel's main screens through Interceptor. | — |
| [`ui-sheet`](ui-sheet) | Stitches screenshots into one labelled comparison sheet using ImageMagick (`magick montage`). | `shell/ui-sheet -o /tmp/sheet.png --columns 2 <folder>` (excludes the output on reruns) |

## Build load

Several sessions work on this Mac at the same time. These rules keep their builds from slowing it down:

- **Updates from the Mac app.** `release` puts Homebrew before the system tools on `PATH` and adds Cargo.
  The system Python on some Macs lacks the `process_group` option that `time-limit` needs.
- **One at a time.** `build.sh`, `deploy.sh` and the Swift suites of `verify-all` wait in [`build-slot`](build-slot). The waiting command names the one that runs.
  A gate without a Swift suite to run never waits for the build slot.
- **Light checks take turns.** `verify-all` locks `light` before the file snapshot and releases it before waiting for the build slot.
  While a build holds the slot, the gate starts at most three light checks at once instead of eight.
  A gate already inside the slot skips the light lock to avoid deadlock. `--queue` uses neither lock.
- **Short commands first.** The log gives the usual duration of a command. Waiting moves each command forward, so a long one also gets its turn:
  `AGING` in `build-slot` sets how fast.
- **Quiet.** They run at the utility level of macOS, so the apps in use go first. This level alone does not reduce heat, because a build still takes every free core.
  So a build compiles with at most `JOBS` processes (in `build-slot`), and no new command starts while macOS reports heat, for at most `COOL_SECONDS`.
  A command that already runs goes on. `notifyutil -g com.apple.system.thermalpressurelevel` shows the heat: 0 is normal.
  Set `SJEL_FAST=1` to turn off these limits and the pause below. A release keeps them, unless you set it.
- **The complete run is at night.** In the quiet hours of the night queue, `verify-all --all` runs once a night (`local.sjel.night-check`). `night-queue report` and `shell/gate-log` show the result.
- **Cooling.** [The slot](build-slot) pauses compilers at `PAUSE_DEGREES`. A steady warm chip allows `FEW` compilers to resume.
  App test builds limit both Xcode jobs and Swift driver jobs. The Mac runs one test bundle at a time.
  The iPhone tests build first. `--before-simulator` waits for `START_DEGREES` or less before boot.
  Both apps check for cooling again before running tests.
  Local Xcode tests need a live `macmon` reading. A steady reading above `MAX_START_DEGREES` cannot start a test.
  At `STOP_TEST_DEGREES` the slot ends that Xcode test or test build and reports failure.
  Let the Mac cool and repeat the same command. An interrupted test does not count as a pass.
  This limit applies to sampled averages. Temperatures can rise between samples. Installs and unrelated apps stay running.
  `log.jsonl` records each Xcode phase and the whole run. Check `degrees` for the peak, `peak_after` for seconds to peak and `paused` for cooling time.
  The outer run includes the inner phases. Do not add their durations.
  The simulator is a separate service and does not follow this level. Do not use the background level (`taskpolicy -b`): on 2026-12-23 a clean build
  of `rooms` took 125 s with it, 14 s at the utility level and 11 s at full priority. It also used three times the processor time.
- **Not twice.** `verify-all` prints `SAME` for a check or Swift suite whose files passed in the last day, in any worktree, with the same tools.
  Normal releases reuse both light and Swift results. A failed repeat invalidates the matching pass.
  `verify-all --all` and `release --check` run everything. Changing either gate script invalidates every cached result.
- **What a check reads.** `CHECKS` in [`affected`](affected) lists it for each check. A check without a list runs every time.
  `EXCLUDE` removes paths from both the list and the sandbox. A page edit leaves the Python tests of `web/scripts` current.
  An edit to a Python-only command such as `web/send-scans` leaves the web build and browser checks current.
  Both checks use `web/smoke`, `web/load-trips` and the sample trips. Keep new commands in both lists until their uses are known.
  A check with a list runs in a sandbox that refuses all other files of the repository. So a gap in its list fails the check with `Operation not permitted`.
  `UNCONFINED` names the checks that cannot run in one. Only a complete run shows a gap in their list. A package that you change by hand in `node_modules` is not noticed.
- **Not forever.** [`time-limit`](time-limit) ends a check that hangs, and the summary names it. It also ends the check when the command that started it is aborted or killed. The limits are `LIMIT` and `LIMITS` in `affected`.
  A test run that you start yourself has one in the slot: `TEST_LIMITS` in `build-slot`. A check also ends when its gate ends.
- **Not in vain.** When a check has failed, `verify-all` builds no further Swift suite.
- **On record.** [`gate-log`](gate-log) shows unstable and slow checks from `gates.jsonl`. A check that passes in a second run after a failure with the
  same files is marked `UNSTABLE` in the summary. Its failure is a finding, also when the gate passes.
  Each command in the slot adds its waiting time, duration and processor time to `log.jsonl`. This prints the most expensive ones:

  ```sh
  duckdb -no-agent -c "select command, count(*) runs, sum(cpu)/60 cpu_minutes, sum(waited)/60 waited_minutes
    from '~/.local/state/sjel/build/log.jsonl' group by all order by cpu_minutes desc limit 15"
  ```

- **Compiled folders.** [`lane`](lane) gives a session a worktree that is already compiled.

The locks and the results are in `~/.local/state/sjel/build`. Each lock ends with its process. You can delete the folder when nothing builds.

## Preview a release

Run `shell/release --plan` before a release. Add `--mac` or `--phone` to preview one destination.
It lists checks to run, recent passes, unavailable checks and the apps to build.
A tagged commit needs no gate. The preview does not fetch, lock the build slot, run checks, tag or install.

The preview uses local `origin/main`. It reports unpushed commits and a busy or dirty release checkout.
For a new tag, preview from a clean main checkout. A release fetches again and checks the cache at run time.
The plan cannot predict individual compiler jobs, signing, device availability or night guards.

For a worktree estimate, use `bash shell/verify-all --plan`. One missing package pass runs the shared test bundle.
`NON_BUILD_INPUTS` in [affected](affected) excludes non-build files from Swift selection, cache keys and the app update count.
The Python reading check still covers the PDF scripts.

## Build cleanup

Run [Storage Review](../mac/Sjel/README.md#storage-review) first. Use these commands from the Sjel checkout:

```sh
shell/clear-builds --all --preview
shell/clear-builds --all --clean
shell/clear-builds --all --preview
```

Check the preview before cleaning. It lists allocated KiB, not guaranteed savings. The command checks eligibility again at cleanup.
`--all` includes main, clean detached lanes and the detached release checkout. It skips busy lanes and unrelated worktrees.
Omit `--all` to target the current checkout or pass one checkout root as the last argument.
Manual cleanup ignores free space. A busy build slot or a conflicting release stops cleanup before deletion.
Only known output directories and test results under Git-ignored `.build` folders qualify.
The command keeps review files, dependency checkouts, links, live edits and receipts.
It protects the release's iPhone build for Watch retries and Mac builds that do not match the installed build ID.
A deletion failure reports the folder, continues with the remaining candidates and returns a nonzero status.
Preview again after a failure. The next build recompiles removed products.

Without a mode the existing low-space rule applies to one checkout.
[`MIN_FREE_GB`](clear-builds) sets the threshold. `SJEL_MIN_FREE_GB` overrides it.
This rule never clears external Cargo targets, simulator devices, game files or Docker data.

## Job queue

[`queue`](queue) sends the current commit to a homelab node, waits and shows the result. It loads this Mac very little.
It adds a place to test. [`verify-all`](verify-all) stays the gate and runs every check here.

```sh
shell/queue                  # both parts: web and tools
shell/queue web              # type check, production build and tests of the web app
shell/queue --dry-run        # what would be sent, without sending
shell/queue archive FILE     # the packages for the guest, after a change of a lock file
```

- **Checks:** a guest without a network runs `verify-all --queue web` or `--queue tools`. The summary names each check that does not run there, with the reason.
  `not_on_queue` in [`verify-all`](verify-all) holds the reasons. A new check runs on the queue until it gets one.
- **Input:** only tracked files of the folders that the job file `modules/dispatch/jobs/sjel.toml` in the homelab repository lists.
  A check that needs another folder needs it there first. So does a new binary file.
- **Packages:** after a change of `web/package.json`, `web/bun.lock` or a `uv.lock` that the job file lists, each job fails with
  `dependency archive does not match <file>`. Build the archive again, put its digest into the job file and install it on each node. The
  steps are in `docs/development.md` of the homelab repository.

## Background tasks

[`background`](background) runs a long command, such as a large copy, that must not end with a terminal or an agent session.
[Today](../mac/Sjel/README.md#today) in Sjel shows its progress.

```sh
shell/background start nas-copy --title "Photos to the NAS" -- sh copy.sh
shell/background status nas-copy
shell/background stop nas-copy
shell/background resume nas-copy
```

- **Progress:** the command prints `@progress DONE TOTAL UNIT [MESSAGE]`, such as `@progress 12.4 70.1 GB Sending photos`.
- **Resume:** runs the same command again. Use it only for a command that continues where it stopped. A restart of the Mac also needs it.
- **Permissions:** the command keeps the file access of the terminal that started it. A LaunchAgent would need its own approval for
  external drives and iCloud Drive (unverified).

The state and the log are in `~/Library/Application Support/Sjel/Background`. Do not put a secret in the command, because the state file keeps it.
Use `night-queue` for a heavy job that should wait until the Mac is not in use.

## Passwords and iCloud

Use Apple Passwords for website and app logins, passkeys and verification codes.
[iCloud Passwords & Keychain](https://support.apple.com/en-us/109016) syncs these across approved devices.
Keep command-line secrets in the local Keychain through [`keys`](#api-keys). Keep secret values out of dotfiles.

### API keys

`shell/keys list` shows each key, whether it is saved and since when. **Sjel › Settings… → Keys** is the same list with buttons.

```sh
shell/keys set discord-bot   # a key of a tool. It asks for the value
shell/keys set EXAMPLE_KEY   # an environment variable of each new terminal
shell/keys remove EXAMPLE_KEY
```

- [`keys.json`](keys.json) lists the keys of the tools. For a new tool with a key, add one entry there.
- A variable reaches every program of a new terminal, also each agent. Save only keys there that an agent may use.
- `keys` cannot show a value, but the keychain does not hide it from other programs of this user: `security` reads these entries without a question.
- The password of the vault backup cannot change here, because it opens every existing backup.

[Keychain sync requires an explicit opt-in](https://support.apple.com/guide/security/secure-keychain-syncing-sec0a319b35f/web).
[Apple’s OpenSSH implementation](https://github.com/apple-oss-distributions/OpenSSH/blob/main/openssh/keychain.m)
stores passphrases in a separate access group without that flag. Treat them as local to each Mac.
A generic `security find-generic-password` lookup can miss them.

## SSH on macOS

Keep passphrase-protected private keys in `~/.ssh`, outside Git and iCloud Drive.
Give each Mac its own keys so you can revoke one device without replacing the others.
On a new Mac, authorize its public keys through an existing trusted connection.
Test the new login before retiring the old one. Keep an independent recovery route.

### Normal SSH connections

Copy the [example](ssh-hosts.example) to `~/.config/sjel/ssh-hosts` and put your hosts in it.
Review changes before use. SSH configuration can execute local commands.
The link leaves `~/.ssh` alone. In your own Terminal, back up `~/.ssh/config` and keep OrbStack first.
Replace the migrated hosts and obsolete agent override with the second include. Preserve unrelated entries.

```sshconfig
Include ~/.orbstack/ssh/config
Include ~/.config/sjel/ssh-hosts
```

Use `/usr/bin/ssh` and the login agent. Do not start a second agent in a shell profile.
The example has a direct alias for the LAN and a `-via-pi` alias that uses a jump host without agent forwarding.
Both routes require the pinned host keys in `UserKnownHostsFile`. If verification fails, check the checkout path
and confirm the host key independently. Do not disable verification.

Before connecting, run `ssh -G HOST` for each alias. Check the user, hostname, key path and any jump host.
Check `ssh -G orb` separately. These checks do not authenticate.

`IdentitiesOnly` limits which keys SSH offers. [UseKeychain](https://developer.apple.com/library/archive/technotes/tn2449/_index.html)
looks up the passphrase and saves it after a successful unlock. `AddKeysToAgent` caches the identity
for the specified time. Expiry removes it from the agent, not from Keychain or disk.

### Recovery

Plan for a separate, encrypted local backup. Before relying on it, test recovery to a private location.
Keep its recovery password accessible without the original Mac. Do not treat iCloud sync as a backup.
The backup method and timing are open. This setup does not enable Time Machine or copy private keys.

### Tools that require an agent

A client using `-F /dev/null` ignores the host entries above. With `IdentityFile=none`, it cannot
load a key from disk. In your own Terminal, load only the required keys and run the tool in that tab:

```sh
/usr/bin/ssh-add -t 30m KEY_FILE
```

Replace `KEY_FILE` with the private key path. Add `--apple-use-keychain` to save a passphrase on this Mac.
Never paste a passphrase into a command or chat.

If another process sees no identities, run `stat -f '%d:%i' "$SSH_AUTH_SOCK"` in both environments.
Different IDs mean different sockets. Start the tool from the working tab so it inherits the same socket.
Check availability with `/usr/bin/ssh-add -l >/dev/null; echo $?`. Exit 0 means at least one key is loaded.
Exit 1 can mean an empty agent. Exit 2 means the agent is unreachable. See `man ssh-add` and `man ssh_config`.

## Private values

Personal values stay out of the code, in files under `~/.config/sjel` that Git does not track. The tools read them there.

**The copy is on by default.** [`private-values`](private-values) `save` copies every file in that folder and the settings of the Mac app
to iCloud Drive → Sjel → Private values. The schedule `local.sjel.private-values` runs it at login, after a file is added or replaced, and every day at 20:30.
The copy goes one way, from this Mac to iCloud. [`vault-backup`](../vault-backup/README.md) keeps encrypted versions.

| To | Do |
|---|---|
| See what is saved | `shell/private-values status` |
| Stop or start the copy | `shell/private-values off` or `on` |
| Use another folder, or leave files out | Set `folder` or `exclude` in `~/.config/sjel/settings-copy.json` (format: `shell/private-values --help`) |

Do not put a password or a key in these files. The copy refuses a file whose name or content looks like one, but it cannot find every key.

| File | Holds | Format |
|---|---|---|
| `gitconfig` | Git name and email, and the CodeRabbit device ID. [`home/gitconfig`](home/gitconfig) includes it, and git refuses to commit without it | `[user]` with `name` and `email` |
| `rail.json` | Home and work stations, commute corridors | [example](../rail/config.example.json) |
| `mail-triage.json` | Mail rules by sender | [example](../mail-triage/rules.example.json) |
| `drive-publish.json` | Drive folder ID | [example](../drive-publish/config.example.json) |
| `apps.json` | Homelab hosts and repository, places and road section in Travel. The Mac app reads it at launch. The iPhone gets it at the next install | [example](../ios/Sjel/apps.example.json) |
| `ssh-hosts` | [SSH hosts](#normal-ssh-connections) | [example](ssh-hosts.example) |
| `vault-backup.json` | Backup destination | [example](../vault-backup/config.example.json) |
| `update-policy.json` | What the security autopilot may change, and its branch in repositories of other people | [example](../security/update-policy.example.json) |
| `project-groups.json` | Groups for project folders outside the usual ones | A JSON object: project to group. A name that ends in `/` is a whole folder |
| `services.json` | Names and descriptions of your own background programs in Services | [example](../security/services.example.json) |
| `web-url` | Address of the web app | One line |
| `atlas-folder` | Folder with the YAML files of the [atlas](../web/README.md#atlas) | One line |
| `project-folders` | Folders with the notes for the [Projects page](../web/README.md#projects) | One `<name> = <folder>` per line |

**Git stops a private value before it is public.** Turn the [hooks](hooks) on once per clone: `git config core.hooksPath shell/hooks`.
Each commit is checked for secrets and for the values above. A push publishes at once, so it checks every new commit, its message and its
author. Your own name and address from `gitconfig` may be public as the author, but not in a file or a message. The hooks find only values that are in these files. They cannot see another personal fact.

The vault path is no private value: every tool uses the iCloud vault named `Vault`, or `SJEL_VAULT`. A LaunchAgent does not inherit the shell, so
`schedules/install.sh` writes the path of `SJEL_VAULT` into it.

## Set up a new Mac

1. Install the tools: `brew bundle --file shell/Brewfile`.
2. Link the dotfiles: `shell/link`. Resolve each conflict it prints, then run it again.
3. Create the [private values](#private-values) in `~/.config/sjel`, or run `shell/private-values restore` when iCloud Drive is ready.
4. [Connect the SSH host definitions](#normal-ssh-connections) after provisioning this Mac’s keys.
5. Store the agent variables: `shell/keys import <dotenv file>`, then move the file to
   the Trash.
6. Set up the agents: clone [agent-config](https://github.com/larsboes/agent-config) to
   `~/Developer/agent-config` and follow its README. Install with
   `./install --private ~/Developer/sjel-private/agents/overlay`. Then run `agents/check-setup` in `~/Developer/sjel-private`.
7. Set up the Obsidian plugins: clone [obsidian-config](https://github.com/larsboes/obsidian-config) to
   `~/Developer/obsidian-config`. Install with the command in [obsidian/README.md](../obsidian/README.md).
8. Run the gate: `bash shell/verify-all`.
