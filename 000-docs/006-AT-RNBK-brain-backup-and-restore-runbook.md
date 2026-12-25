# 006-AT-RNBK — Governed-brain backup & restore runbook

Operational companion to [`005-AT-ARCH`](005-AT-ARCH-grounded-system-map-and-backup-scope.md)
(which defines *what* the brain stores and *why* the backup scope is what it is). This doc is
*how* the backup runs and *how to restore it*. Bead `compile-then-govern-c5k.4`.

The whole live brain is one directory on the dev box: `~/.teamkb/`. The backup captures the
**source-of-truth + receipts plus expensive reproducibility roots**, not cheaply-derived views.

The canonical source is [`bin/teamkb-backup.sh`](../bin/teamkb-backup.sh); `~/bin/teamkb-backup.sh`
is a deployed copy and must be changed only by the reviewed deploy helper. The failure path uses
Intent OS `af_dispatch` on `sys-backups` with MiniMax-M3 normalization requested, and requires a
`delivered` or `dedup_suppressed` receipt when an alert is attempted. It owns
`~/.local/state/intent-os/liveness/teamkb-backup.{beat,ok,skipped}`: `.beat` records every attempt,
`.ok` advances only after the local restore gate passes, and a writer-lock skip records `.skipped`
without falsely advancing `.ok`.

## What runs

| | |
|---|---|
| Script | `bin/teamkb-backup.sh` (canonical; deployed to `~/bin/teamkb-backup.sh`) |
| Schedule | systemd **user** timer `teamkb-backup.timer` — daily `04:30` (after `borg-backup.timer` at `00:00`), `Persistent=true` |
| Output | `~/.teamkb/backups/teamkb-full-<UTC>.tar.zst.age` (one self-contained encrypted archive) |
| Retain | newest 14 locally (`TEAMKB_BACKUP_RETAIN`) |
| Log | `~/.local/state/teamkb-backup/backup.log` |

borg still runs separately and gives a live whole-`$HOME` hot copy; it is **not** a substitute
for this — borg hot-copies a WAL-mode SQLite file (possibly mid-write) and is not restore-tested
per-brain. This script is the quiesced, restore-tested, brain-scoped path.

## What's in the archive

Captured (per `005-AT-ARCH` scope):

- **Tier A (must-have):** `dbs/teamkb.db` (govern DB, `VACUUM INTO` snapshot) · `dbs/ico-state.db`
  (compile DB, `VACUUM INTO` snapshot) · `brain/raw/` (corpus = source of truth) · `brain/audit/`
  (hash-chained compile receipts) · `spool/` (shared ICO/plugin→INTKB handoff) · `audit/`
  (external anchor log + git witness) · `tokens.json` (secret — protected by the archive's age
  encryption) · `origin-secret` (the plugin local mode's per-install HMAC key that signs each
  capture; a secret, protected the same way) · `local.json` (the brain's recorded tenant) ·
  `revoked-actors.json` (the team API's list of removed people). Each is
  archived only when present: a plugin-only brain has no compile DB and no `brain/raw/` or
  `brain/audit/`, and `origin-secret` is created by the first capture or govern run. A host
  that supplies the secret through `TEAMKB_ORIGIN_SECRET` may have no file; the backup carries
  only the file, so keep that value in your own secret store. Without `origin-secret` a
  restored brain rejects the captures still pending in `spool/`; without `local.json` it opens as
  tenant `local`; without `revoked-actors.json` a removed person whose token is still in the restored
  `tokens.json` gets access back.
- **Tier B (expensive-derived):** `brain/wiki/` (compiled markdown) · `feedback/` ·
  `eval-anchor/` (frozen eval snapshot + dense prebuilt) · `corpus-machine/`
- **`MANIFEST.txt`** — timestamp, table counts, corpus/receipt/spool/anchor/eval-root file counts,
  and the list of components this archive actually holds (`dbs/ico-state.db` only when a compile DB
  was snapshotted)

Deliberately **skipped** (cheaply re-derived from Tier A): `kb-export/`, `qmd-index/`,
`brain/recall/`, `brain/outputs/`, `brain/tasks/`.

## Encryption & key custody

The archive is `age`-encrypted to **two recipients**, so it restores even if the dev box is lost:

- dev-box SOPS key — `~/.config/sops/age/keys.txt` → recipient `age1me3v…`
- VPS host key — `/etc/intentsolutions/age.key` (root) → recipient `age1csyjr…`

Either private key decrypts any archive. The script builds its plaintext staging copy and archive
under `TMPDIR` (normally `/tmp`, which can be durable disk): the archive is shredded right after
encryption, the staged `tokens.json` and `origin-secret` are shredded at exit, and the rest is
removed. `shred` is best effort on journaling or copy-on-write filesystems. The in-script restore
test decrypts onto `/dev/shm` (tmpfs) when it exists.

## On an install that is not ours

Everything above names this company's keys and destinations. They are the defaults only for the
default profile. Any other install sets `TEAMKB_BACKUP_PROFILE=customer`, which has **no built-in
recipient and no built-in destination**:

| Variable | Customer profile |
| --- | --- |
| `TEAMKB_AGE_RECIPIENT` | Required. The operator's own age recipient. |
| `TEAMKB_AGE_RECIPIENT_VPS` | Optional second recipient, for a second machine that may restore. |
| `SOPS_AGE_KEY_FILE` | The identity file matching a recipient. The per-run restore check decrypts with it. A missing or unreadable file stops the run before the brain is read; a key that does not match fails the restore gate, which deletes the archive and alerts. |
| `TEAMKB_VPS_REMOTE` / `TEAMKB_R2_REMOTE` | The operator's own off-host storage (`ssh-alias:dir`, rclone `remote:path`). At least one, unless the next row is set. |
| `TEAMKB_BACKUP_ALLOW_LOCAL_ONLY=1` | Accepts a backup that never leaves the machine. |
| `TEAMKB_BACKUP_LIVENESS_DIR` | Optional. Where the `.beat` / `.ok` / `.skipped` markers go. Default `~/.local/state/teamkb-backup/liveness`. |
| `TEAMKB_ANCHOR_VERIFIER` | Optional but recommended. Path to the plugin's `scripts/verify-anchors.mjs` in your plugin checkout; the restore gate then re-verifies the restored anchors against the restored chain. Without it the run logs a NOTE and keeps only the presence check. |
| `AGE_BIN` | Optional. Default: `age` on `PATH` (this company's hosts keep it at `~/bin/age`, which wins when present). |
| `TEAMKB_ALERT_CMD` | Optional. Failure alerts go to this command as `<severity> sys-backups <text>` ([042](042-AT-DSGN-alert-command-contract.md)), for example `bin/teamkb-alert-webhook.sh`. Unset: no alert is sent and the log says so; this company's alert floor is never called. |

The run refuses to start, before reading any brain file, when the recipient is missing, when no
destination is set, or when a recipient is one of this company's two keys. A customer backup
encrypted to our keys would let us read the customer's brain, so that is refused outright.

In the default profile, `TEAMKB_ALERT_CMD` also replaces the alert floor when it is set; unset, the
floor is used as before, and the liveness markers stay in the Intent OS liveness directory.
Proof: `scripts/teamkb-backup-buzz-test.sh` (stand-in tools), plus one real run on 2026-12-12 in a
fresh `node:22-bookworm` container with nothing from our box mounted: Debian's `age`, a new age key,
a plugin-only brain (no compiler trees), `TEAMKB_BACKUP_ALLOW_LOCAL_ONLY=1` and
`TEAMKB_ANCHOR_VERIFIER` set. The run passed its restore gate, the anchor re-verify passed, and a
manual `age -d | zstd -d | tar -x` with the customer's key gave a database with `integrity_check`
ok. Off-host storage was not exercised there.

## Acceptance gate (runs every backup)

A backup is **kept only if it provably restores**. After encrypting, the script decrypts +
extracts onto tmpfs and asserts: the govern DB (and the compile DB, when one was snapshotted)
`PRAGMA integrity_check = ok` **and** their `sqlite_master` table counts match the pre-encryption
snapshot; `brain/raw/` and `brain/audit/` restore with the recorded file counts; `spool/` and
top-level `audit/` restore with their exact recorded file counts; `audit/anchors.jsonl` is non-empty
and, when the standalone verifier and `node` are available, re-verifies against the restored govern
DB; `eval-anchor/` and `corpus-machine/` restore with their exact file counts when present;
`tokens.json` is present when the source has it; `origin-secret`, `local.json` and
`revoked-actors.json`, when the source has them, restore byte-identical to what was archived. Any failure, including a decrypt that the
identity cannot open or an extract that fails, → the archive is deleted (an unrestorable backup is
worse than a missing one), the reason is alerted, and the run exits non-zero. An archive that never
reached the end of the gate is also deleted when the run stops for any other reason.

The success line names only the checks that ran: a missing compile DB, `tokens.json`,
`origin-secret`, `local.json` or `revoked-actors.json` is logged as absent, and a skipped or inconclusive anchor
re-verify is logged as such, never as re-verified.
The local archive remains available when an off-host push is degraded; that degradation is logged
and sent through `sys-backups`, while `.ok` continues to mean only that the local restore gate
passed.

## Restore procedure (disaster recovery)

From the encrypted artifact alone (works with any private key matching a recipient). The steps run
on our box and on a customer host that runs only the plugin: every step that touches a part of the
brain checks the archive first, because a plugin-only brain has no compile DB, no `brain/raw/`, no
`brain/audit/`, and may have no `tokens.json`.

Prerequisites on the restore host: `age`, `zstd`, `tar`, `sqlite3`, and `node` for the anchor
check (step 5). `age` is whatever is on `PATH`; this company's hosts also keep a copy at `~/bin/age`.

```bash
ENC=$(/usr/bin/ls -1t ~/.teamkb/backups/teamkb-full-*.tar.zst.age | head -1)   # or the off-host copy
KEY=~/.config/sops/age/keys.txt   # our dev box; our VPS: /etc/intentsolutions/age.key; customer: your SOPS_AGE_KEY_FILE
# A fresh, empty staging dir for every restore: leftovers from an interrupted earlier restore would
# otherwise be copied in step 3 (for example an older archive's local.json or origin-secret).
R="$(mktemp -d -p /dev/shm teamkb-restore.XXXXXX)"   # tmpfs keeps plaintext off disk; use mktemp -d on a private disk dir only if it lacks room
# These steps assume the brain lives at ~/.teamkb. If you set TEAMKB_HOME or TEAMKB_BASE_PATH,
# use that directory everywhere ~/.teamkb appears below.

# 1. decrypt + extract to a staging dir
chmod 700 "$R"
age -d -i "$KEY" -o "$R/b.tar.zst" "$ENC"
tar --zstd -xf "$R/b.tar.zst" -C "$R"
cat "$R/MANIFEST.txt"             # sanity: table/file counts and the components this archive holds

# 2. verify before trusting. Check only databases that exist in the archive:
#    sqlite3 on a path that does not exist CREATES an empty database there and still prints
#    "ok", which proves nothing.
for db in "$R/dbs/teamkb.db" "$R/dbs/ico-state.db"; do
  if [ -f "$db" ]; then
    printf '%s: %s\n' "$db" "$(sqlite3 "$db" 'PRAGMA integrity_check;')"   # expect: ok
  else
    printf '%s: not in this archive\n' "$db"
  fi
done
```

**3. Stop every writer.** Nothing may write to `~/.teamkb` during the swap.

- *Our dev box:* `systemctl --user stop teamkb-brain-api`.
- *A customer host running only the plugin:* there is no service. Quit every Claude Code (or other
  MCP host) session that has the plugin loaded, and any job of yours that writes to the brain, such
  as a scheduled backup.

**4. Swap the brain into place.**

```bash
mv ~/.teamkb ~/.teamkb.bak-$(date -u +%Y%m%dT%H%M%SZ)
mkdir -p ~/.teamkb && chmod 700 ~/.teamkb
cp "$R/dbs/teamkb.db" ~/.teamkb/teamkb.db
if [ -f "$R/dbs/ico-state.db" ]; then
  mkdir -p ~/.teamkb/brain/.ico && cp "$R/dbs/ico-state.db" ~/.teamkb/brain/.ico/state.db
fi
# Every tree and file below is copied only when the archive holds it (compiler trees are
# absent on a plugin-only brain).
for p in brain/raw brain/audit brain/wiki spool audit feedback eval-anchor corpus-machine local.json; do
  [ -e "$R/$p" ] || continue
  mkdir -p "$(dirname ~/.teamkb/"$p")"
  cp -a "$R/$p" ~/.teamkb/"$p"
done
# Secrets: keep them owner-only.
for f in tokens.json origin-secret revoked-actors.json; do
  [ -e "$R/$f" ] || continue
  cp "$R/$f" ~/.teamkb/"$f" && chmod 600 ~/.teamkb/"$f"
done
```

An archive only knows the removals made before it was taken, and archives from before 2026-12-26 carry
no revocation list. Before restarting a team server, check `~/.teamkb/revoked-actors.json` and
`tokens.json` against the people you have removed since.

Restart the writers: on our dev box `systemctl --user start teamkb-brain-api`; on a customer host,
start the Claude Code sessions again.

```bash
# 5. prove the receipts chain survived (the whole point of the brand)
#    in qmd-team-intent-kb: curator-cli verify-audit-chain --db ~/.teamkb/teamkb.db
#    in bobs-big-brain-plugin (or its npm package's scripts/): node scripts/verify-anchors.mjs \
#      --anchors ~/.teamkb/audit/anchors.jsonl --db ~/.teamkb/teamkb.db
#    then in a plugin session: brain_status should report your tenant from local.json
#    (tenantSource "local.json", not "default"; it reads "env" when TEAMKB_TENANT_ID is set),
#    and brain_audit_verify should pass.

# 6. remove the plaintext staging copy
rm -rf "$R"
```

The derived dirs (`kb-export/`, `qmd-index/`) are intentionally absent after a restore — rebuild
them from the restored corpus + DBs (re-index / re-export); they were never the source of truth.

## Off-host (LIVE — VPS over the tailnet)

Every run pushes the encrypted archive off the dev box to the VPS `intentsolutions` over the
tailnet (`TEAMKB_VPS_REMOTE=intentsolutions:teamkb-backups`, on by default): `rsync` the `.age`,
verify the remote copy **byte-for-byte by `sha256`**, then prune the VPS to the newest
`TEAMKB_BACKUP_RETAIN`. Non-fatal if the tailnet/VPS is unreachable — the local copy is retained
and the next run re-pushes. The failure is not silent: the source emits a governed `sys-backups`
receipt and accepts only `delivered` or `dedup_suppressed`; an unaccepted receipt is recorded as a
delivery failure without deleting the verified local artifact. Set `TEAMKB_VPS_REMOTE=` explicitly
to disable the target in a hermetic or intentionally local-only run.

This is a real DR site, not just a file drop: the archive is encrypted to the VPS host key
(`age1csyjr…`) and the VPS holds the matching private key (`/etc/intentsolutions/age.key`,
readable by the `intentsolutions` user via the `adm` group). **Verified end-to-end** — the VPS
decrypts its own copy with the host key and the corpus (726 files) extracts cleanly. Note: the VPS
has `age` + `zstd` but **not** `sqlite3`, so treat it as **cold storage** — decrypt there, then
restore the DBs onto a brain host (which has `sqlite3`) per the restore procedure above.

**R2 (second off-host target — `c5k.6`, LIVE 2026-06-25):** each backup run also pushes the `.age`
to `r2-teamkb:teamkb-backups` (Cloudflare R2, rclone S3; default `TEAMKB_R2_REMOTE`). The S3 access
key id + secret live in the runbook `secrets.prod.sops.yaml` (keys `r2_teamkb_*`, age-encrypted) and
in `~/.config/rclone/rclone.conf` for runtime; bucket created and first push verified. This is a
belt-and-suspenders **backup** (encrypted blobs) on top of the VPS off-host — **not** the team brain
bridge (that is the INTKB tailnet API + the unified plugin's team mode). Restore from R2: `rclone
copy r2-teamkb:teamkb-backups/<archive>.age .` then follow the decrypt+restore procedure above.
Set `TEAMKB_R2_REMOTE=` explicitly to skip R2; an empty override is distinct from the default
`r2-teamkb:teamkb-backups` target.
