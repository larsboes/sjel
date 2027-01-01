# Vault backup

The launch agent backs up the whole iCloud vault at 21:00, gated folders included, and the
[finance data](../finance/README.md#import-a-statement) in `~/Library/Application Support/Sjel/Finance` and the
[private values](../shell/README.md#private-values) in `~/.config/sjel`. It includes Sjel's iCloud folder with the
[item records](../item-records/README.md) when that folder exists.
It also includes the settings and the data copy of the [invitation app](https://github.com/larsboes/cloudflare-workers) in
`~/Library/Application Support/Invitations` when that folder exists.
It includes `~/Developer/sjel-private` with its Git history, and the copies of retired repositories in
`~/Library/Application Support/Sjel/Backups`, when these folders exist.
It includes `~/Documents`, the home of original documents outside the vault. A file sync is no backup, because it also syncs a deletion.
It fails when the finance folder holds no ledger. The local snapshots below hold only the vault.
Only the owner or launchd runs the live backup. Restic encrypts data on the Mac before
sending it over SFTP to the homelab USB disk. The job fails if the disk is unavailable.
It never falls back to Extreme. No job prunes snapshots.

`~/.config/sjel/vault-backup.json` names the destination: SSH `host`, `mount`, disk `label` and repository `path`.
Copy the [example](config.example.json) there and edit it. The job fails without it. A change of `host` or `path` starts new receipts.

Install Restic from the [Brewfile](../shell/Brewfile). The SSH alias must work without prompts
and the host key must already be trusted. Keep the recovery password outside this Mac.
On a replacement Mac, use the same password at the private prompt:
`security add-generic-password -a "$USER" -s local.sjel.vault-backup.restic -w`.
Never initialize a new repository to resolve an access error.

To run a backup now:

```sh
~/Developer/sjel/vault-backup/backup.sh
```

Run `vault-backup/backup.sh status` to query the newest homelab snapshot.
Check `~/Library/Logs/vault-backup.log` for job failures. A partial Restic run can create
a snapshot but does not update the completion receipt used by Sjel.

For recovery, set `RESTIC_REPOSITORY` to the destination printed by status.
Use `restic snapshots`, then `restic restore SNAPSHOT_ID --target NEW_PRIVATE_DIRECTORY --verify`.
Use the recovery password at the prompt. Never restore over the live vault.

Reload after changing the job:

```sh
shell/schedules/install.sh local.sjel.vault-backup
```

## Explicit local snapshots

An explicit `DEST` selects the local rsync backend, without encryption.
For the old snapshots, run `DEST=/Volumes/<drive>/Backup/vault vault-backup/backup.sh status`.
This shows the last attempt, completed snapshot and successful restore drill. Status checks
whether each recorded snapshot is present and resolves `latest` on the destination. An offline
attempt records a skip. Historical snapshots remain usable; receipts begin with the first run
of this version. Restore verification covers only the selected files.

Each run copies into a unique staging directory under the destination. A destination lock
serializes runs, and an atomic symlink replacement publishes the completed snapshot. An abrupt
termination can leave an unpublished directory. Snapshot retries use checksums so even an edit
that preserves a file’s size and modification time is captured. This requires reading unchanged
files during comparison. Private receipts are stored under `${XDG_STATE_HOME:-~/.local/state}/sjel/vault-backup/`
and contain timestamps, outcomes, snapshot names and verified file counts.

launchd needs Full Disk Access for `/bin/sh` (System Settings → Privacy & Security → Full
Disk Access). Without it, rsync fails with "Operation not permitted" on iCloud Drive and on the SSD.

## Independent backup and restore drill

Extreme snapshots alone do not protect the media library stored on Extreme. Use a separate encrypted
physical disk (or an independently managed encrypted backup destination), with separate backup sets
for the vault and the media library. `backup.sh` accepts `DEST` and uses `SJEL_VAULT` as the
source override for a distinct media snapshot. Its destination parent must already be present on
the intended mounted volume. Confirm both real snapshots before relying on them. The existing
launch agent's destination does not change automatically.

`backup.sh` copies the full vault, including gated folders. Only the owner or launchd runs it against
the live vault. Old snapshots are not pruned. Treat the existing unencrypted Extreme as sensitive.

Verify a selected set before cleanup: restore an admitted note and PDF from the vault snapshot and
an admitted video from the media snapshot. Use a new private scratch directory for each set. Run
this command once per set, substituting the live root, snapshot directory, and representative
relative paths. The verifier does not recurse into the live or snapshot trees or overwrite files.

```sh
python3 ~/Developer/sjel/vault-backup/verify-restore.py \
  "$LIVE_ROOT" "$SNAPSHOT_ROOT" "$NEW_SCRATCH_DIRECTORY" \
  "path/to/selected-file.ext"
```

It compares source, snapshot, and restored bytes and rejects protected paths, symlinks, and
placeholders. Select files unchanged since the snapshot; a current-source mismatch is reported,
not silently accepted. Byte verification does not test that every file was captured. Do not rely on
any snapshot for source removal before the independent copy is verified and the owner approves.

Run `python3 vault-backup/test-restore.py` from the repository root to exercise snapshot creation
and a restore using generated fixtures without reading the live vault or writing to Extreme.
