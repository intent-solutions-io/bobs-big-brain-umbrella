#!/usr/bin/env bash
#
# teamkb-backup.sh — quiesced, restore-tested, client-encrypted backup of the
# WHOLE governed-brain store under ~/.teamkb. Bead compile-then-govern-c5k.4.
#
# The brain is one directory on this box. Earlier this script backed up ONLY the
# govern DB (teamkb.db); that left the compile DB, the raw corpus (the source of
# truth), the hash-chained audit receipts, and the spool handoff unprotected. A
# restore from a teamkb.db-only backup could not reconstruct the brain. This now
# captures the correct scope:
#
#   Tier A — must-have (source of truth, receipts, secret):
#     teamkb.db                 govern DB        -> VACUUM INTO (quiesced)
#     brain/.ico/state.db       compile DB       -> VACUUM INTO (quiesced)
#     brain/raw/                corpus (SOT)     -> archived
#     brain/audit/              receipts chain   -> archived
#     audit/                    external anchor log (anchors.jsonl + .git) -> archived  [receipts trust root, R4/e06.11]
#     spool/                    ICO->INTKB queue -> archived
#     tokens.json               SECRET           -> archived (whole archive is age-encrypted)
#     origin-secret             SECRET           -> archived: plugin local mode's per-install
#                                                   HMAC key; without it pending spool captures
#                                                   are rejected after a restore
#     revoked-actors.json       removed people   -> archived: the team API's durable revocation
#                                                   list; without it a restore can re-admit them
#     local.json                recorded tenant  -> archived: without it a restored brain opens
#                                                   as tenant "local"
#   Tier B — expensive-derived, cheaper to restore than recompute:
#     brain/wiki/               compiled markdown
#     feedback/
#     eval-anchor/              frozen eval snapshot + dense prebuilt index
#     corpus-machine/           expensive machine-readable eval corpus
#   Skipped — cheaply re-derived from Tier A:
#     kb-export/, qmd-index/, brain/recall/, brain/outputs/, brain/tasks/
#
# Pipeline:
#   1. VACUUM INTO both SQLite DBs   -> clean, consistent snapshots (safe with the
#                                       live teamkb-brain-api writer; brief read lock).
#   2. PRAGMA integrity_check        -> each snapshot must report "ok".
#   3. tar (zstd) the snapshots + Tier-A/B paths + a MANIFEST into one archive.
#   4. age-encrypt to TWO recipients (dev-box SOPS key + VPS host key) so it is
#      restorable even if the dev box is lost; shred the plaintext archive.
#   5. restore round-trip  -> decrypt + extract on tmpfs (/dev/shm); both DBs
#                             integrity_check + table-count match, Tier-A presence
#                             is asserted, AND the restored external anchor is
#                             re-verified against the restored chain with the
#                             standalone verifier (the trust root must survive
#                             CONSISTENT, not just present). The backup is KEPT
#                             ONLY if it provably restores. An unrestorable
#                             backup is deleted.
#   6. off-host push -> (a) VPS over the tailnet (default — the VPS holds a
#                        decrypting key) via rsync, with a sha256 byte-match check
#                        and remote retention; and (b) Cloudflare R2 via rclone
#                        when TEAMKB_R2_REMOTE is set (pending bucket provisioning).
#   7. retention prune       -> keep newest TEAMKB_BACKUP_RETAIN; prune legacy
#                               teamkb-*.db.age single-DB backups too.
#
# Key custody: the .age files decrypt with EITHER
#   - the dev-box age key  ~/.config/sops/age/keys.txt   (recipient age1me3v…), or
#   - the VPS host age key  /etc/intentsolutions/age.key  (recipient age1csyjr…).
# Plaintext staging: the staged copy and the plaintext archive are built in a
# temporary directory under TMPDIR (normally /tmp, which can be durable disk);
# the archive is shredded right after encryption, the staged secrets
# (tokens.json, origin-secret) are shredded at exit, and the rest is removed.
# shred is best effort on journaling or copy-on-write filesystems. The restore
# test decrypts onto /dev/shm when it exists.
#
# Install profile (TEAMKB_BACKUP_PROFILE): the recipients and destinations named
#   above are this company's and apply only to the default "intent-solutions"
#   profile. "customer" has no built-in recipient or destination and refuses to
#   start without the operator's own: TEAMKB_AGE_RECIPIENT (required),
#   TEAMKB_AGE_RECIPIENT_VPS (optional second), and TEAMKB_R2_REMOTE or
#   TEAMKB_VPS_REMOTE (or TEAMKB_BACKUP_ALLOW_LOCAL_ONLY=1). It also refuses this
#   company's two recipients. Runbook: 000-docs/006-AT-RNBK, "On an install that
#   is not ours".
#
# Concurrency (bead compile-then-govern-e06.12 / risk 010-AT-RISK R13 / umbrella #27):
#   All brain writes (this backup + brain_govern, including govern invoked by the
#   nightly or on-push compiler) serialize on one exclusive flock at
#   $TEAMKB_HOME/.write.lock. The outer teamkb-compile-daily.sh wrapper deliberately
#   uses .compile.lock so its brain_govern child can acquire this writer lock.
#   The govern pipeline mutates SQLite + file export + qmd index + anchor-git
#   NON-atomically, so a backup snapshot taken mid-compile would VACUUM a DB that no
#   longer matches the exported wiki / qmd index / anchor head — an internally
#   inconsistent brain that "restores" but is skewed. WAL prevents DB *corruption*,
#   not cross-artifact skew. The lock closes that window. The backup WAITS up to
#   TEAMKB_LOCK_WAIT seconds for an in-flight compile to finish (a delayed nightly
#   backup is fine); if it still can't acquire, it skips gracefully (exit 0) rather
#   than snapshot a half-written brain.

set -euo pipefail

TEAMKB_HOME="${TEAMKB_HOME:-$HOME/.teamkb}"
DB="${TEAMKB_DB:-$TEAMKB_HOME/teamkb.db}"
ICO_DB="${TEAMKB_ICO_DB:-$TEAMKB_HOME/brain/.ico/state.db}"
BACKUP_DIR="${TEAMKB_BACKUP_DIR:-$TEAMKB_HOME/backups}"
# Whose install this is (TEAMKB_BACKUP_PROFILE):
#   intent-solutions (default)  this company's own box: its two recipients and
#                               its two off-host destinations are the defaults.
#   customer                    any other install: NO built-in recipient and NO
#                               built-in destination. The run refuses to start
#                               unless the operator supplies their own (checked
#                               below, after logging and the failure trap exist).
# A customer backup encrypted to this company's keys would let this company
# read the customer's brain, so the customer profile also refuses those keys.
PROFILE="${TEAMKB_BACKUP_PROFILE:-intent-solutions}"
IS_AGE_RECIP_LOCAL='age1me3vkelljqe2u4zcagja9ru5fdpfpw72xmch39fwle2cr0yfr4cs8vr5d8' # dev-box SOPS key
IS_AGE_RECIP_VPS='age1csyjrdez6fhe97zsu3zden8j7x7xes6zm3yzce5fzz524wmqav4sc0vgz3'   # VPS host key
if [ "$PROFILE" = customer ]; then
  AGE_RECIP_LOCAL="${TEAMKB_AGE_RECIPIENT:-}"
  AGE_RECIP_VPS="${TEAMKB_AGE_RECIPIENT_VPS:-}" # optional second recipient (a second machine that may restore)
  R2_REMOTE="${TEAMKB_R2_REMOTE:-}"             # rclone remote:path; empty = skip
  VPS_REMOTE="${TEAMKB_VPS_REMOTE:-}"           # ssh-alias:dir; empty = skip
else
  # Dev-box SOPS recipient (key: ~/.config/sops/age/keys.txt) + VPS host recipient.
  AGE_RECIP_LOCAL="${TEAMKB_AGE_RECIPIENT:-$IS_AGE_RECIP_LOCAL}"
  AGE_RECIP_VPS="${TEAMKB_AGE_RECIPIENT_VPS:-$IS_AGE_RECIP_VPS}"
  R2_REMOTE="${TEAMKB_R2_REMOTE-r2-teamkb:teamkb-backups}" # 2nd off-host target (Cloudflare R2); empty = skip
  # Off-host over the tailnet to the VPS (which holds a decrypting key). ssh-alias:dir; empty disables.
  VPS_REMOTE="${TEAMKB_VPS_REMOTE-intentsolutions:teamkb-backups}"
fi
AGE_KEY="${SOPS_AGE_KEY_FILE:-$HOME/.config/sops/age/keys.txt}"
# age: AGE_BIN when set, else ~/bin/age where this company's hosts keep it, else age on PATH.
if [ -z "${AGE_BIN:-}" ]; then
  if [ -x "$HOME/bin/age" ]; then AGE_BIN="$HOME/bin/age"; else AGE_BIN="$(command -v age 2>/dev/null || echo age)"; fi
fi
RETAIN="${TEAMKB_BACKUP_RETAIN:-14}"
LOGDIR="${TEAMKB_BACKUP_LOGDIR:-$HOME/.local/state/teamkb-backup}"
AF_CLI="${AF_NOTIFY_ALERT_FLOOR:-$HOME/bin/lib/alert-floor.sh}"
# Liveness markers: this company's hosts feed the Intent OS liveness sweep; any
# other install keeps them beside its own backup state.
if [ "$PROFILE" = customer ]; then
  LIVENESS_DIR="${TEAMKB_BACKUP_LIVENESS_DIR:-${INTENT_OS_LIVENESS_DIR:-$HOME/.local/state/teamkb-backup/liveness}}"
else
  LIVENESS_DIR="${INTENT_OS_LIVENESS_DIR:-$HOME/.local/state/intent-os/liveness}"
fi
LIVENESS_BEAT="$LIVENESS_DIR/teamkb-backup.beat"
LIVENESS_OK="$LIVENESS_DIR/teamkb-backup.ok"
LIVENESS_SKIPPED="$LIVENESS_DIR/teamkb-backup.skipped"

# Tier-A/B paths, RELATIVE to $TEAMKB_HOME. Only those that exist are archived.
# `audit` = the top-level external anchor log (anchors.jsonl + its .git) — the
# receipts trust root (R4/e06.11); DISTINCT from brain/audit (the ICO receipts).
# `origin-secret` + `local.json` belong to the plugin's local mode (src/local-server.ts,
# src/local-config.ts): the per-install key that signs captures, and the recorded tenant.
# `revoked-actors.json` is the team API's: it is applied to tokens.json at boot.
TIER_A_PATHS=(brain/raw brain/audit spool tokens.json audit origin-secret local.json revoked-actors.json)
TIER_B_PATHS=(brain/wiki feedback eval-anchor corpus-machine)

mkdir -p "$BACKUP_DIR" "$LOGDIR"
LOG="$LOGDIR/backup.log"
log() { printf '%s %s\n' "$(date -u +%FT%TZ)" "$*" | tee -a "$LOG"; }

# Failure presentation is governed by Intent OS af_dispatch. The cleanup EXIT
# trap is installed before work/shm exist, so every fatal preflight path still
# gets an honest owner-neutral heartbeat and a content-safe sys-backups receipt.
# The backup result remains authoritative: a missing alert floor must never turn
# a verified local restore into a fabricated success or destroy a good archive.
FAILURE_ALERT_ATTEMPTED=0
RUN_ACCEPTED=0
RUN_SKIPPED=0
FAILURE_REASON=""
# Set just before encryption. Until the restore gate accepts the run, the
# archive at $enc is unverified, and the EXIT trap deletes it on any exit.
ENC_WRITTEN=0

write_marker() {
  local path="$1"
  if [ -e "$path" ] && [ ! -f "$path" ]; then
    return 1
  fi
  : > "$path" 2>/dev/null
}

# Where alerts go:
#   TEAMKB_ALERT_CMD set   that command, as `<severity> sys-backups <text>`; exit 0
#                          means accepted (contract: 000-docs/042). Any install.
#   unset, company profile this company's governed alert floor (AF_CLI), as before.
#   unset, customer        no alert is sent; the log says so. A customer install
#                          never calls this company's floor.
dispatch_alert() {
  local raw="$1" fallback="$2" severity="${3:-high}" output rc=0
  if [ -n "${TEAMKB_ALERT_CMD:-}" ]; then
    output="$("$TEAMKB_ALERT_CMD" "$severity" sys-backups "$raw" 2>&1)" || rc=$?
    printf '%s\n' "$output" >>"$LOG" 2>/dev/null || true
    [ "$rc" -eq 0 ] && return 0
    log "WARN: the alert command did not accept the sys-backups alert (rc=$rc)"
    return 1
  fi
  if [ "$PROFILE" = customer ]; then
    log "WARN: no alert sent (set TEAMKB_ALERT_CMD to receive backup alerts)"
    return 1
  fi
  if [ ! -f "$AF_CLI" ]; then
    log "WARN: governed alert floor missing at $AF_CLI"
    return 1
  fi
  output="$(AF_LLM_NORMALIZE=1 AF_HC_URL='' bash "$AF_CLI" dispatch \
    "$raw" "$fallback" "$severity" sys-backups 2>&1)" || rc=$?
  printf '%s\n' "$output" >>"$LOG" 2>/dev/null || true
  if [[ "$output" == *"status=dedup_suppressed"* ]]; then
    return 0
  fi
  if [ "$rc" -eq 0 ] && [[ "$output" == *"status=delivered"* ]]; then
    return 0
  fi
  log "WARN: governed sys-backups receipt was not accepted (rc=$rc)"
  return 1
}

_backup_on_exit() {
  local rc=$?
  local sf
  for sf in tokens.json origin-secret; do
    # Never shred through a symlink: shred follows it and would destroy the live secret.
    # Staging dereferences links, so a staged link should not exist; refuse it anyway.
    [ -z "${work:-}" ] || [ -L "$work/stage/$sf" ] || [ ! -f "$work/stage/$sf" ] || shred -u "$work/stage/$sf" 2>/dev/null || true
  done
  rm -rf "${work:-}" "${shm:-}" 2>/dev/null || true
  # An archive that never passed the restore gate must not survive the run,
  # whatever stopped it (a set -e abort included). The runbook promises this.
  if [ "$ENC_WRITTEN" -eq 1 ] && [ "$RUN_ACCEPTED" -ne 1 ] && [ -e "${enc:-}" ]; then
    rm -f "$enc" 2>/dev/null || true
    [ "$rc" -ne 0 ] || rc=1
    [ -n "$FAILURE_REASON" ] || FAILURE_REASON="backup stopped before the restore gate passed (rc=$rc)"
    log "discarded the unverified archive $enc"
  fi
  mkdir -p "$LIVENESS_DIR" 2>/dev/null || {
    FAILURE_REASON="liveness directory unavailable: $LIVENESS_DIR"
    rc=1
  }
  if ! write_marker "$LIVENESS_BEAT"; then
    FAILURE_REASON="liveness heartbeat write failed: $LIVENESS_BEAT"
    rc=1
  fi
  if [ "$RUN_SKIPPED" -eq 1 ]; then
    write_marker "$LIVENESS_SKIPPED" 2>/dev/null || true
  elif [ "$rc" -eq 0 ] && [ "$RUN_ACCEPTED" -eq 1 ]; then
    if write_marker "$LIVENESS_OK"; then
      rm -f "$LIVENESS_SKIPPED" 2>/dev/null || true
    else
      FAILURE_REASON="liveness success marker write failed: $LIVENESS_OK"
      rc=1
    fi
  fi
  if [ "$rc" -ne 0 ] && [ "$FAILURE_ALERT_ATTEMPTED" -eq 0 ]; then
    [ -n "$FAILURE_REASON" ] || FAILURE_REASON="backup exited rc=$rc"
    local detail="TeamKB full-brain backup failed: $FAILURE_REASON"
    [ -f "$LOG" ] && detail="${detail}; recent log: $(tail -n 3 "$LOG" 2>/dev/null | tr '\n' ' ' | cut -c1-400)"
    FAILURE_ALERT_ATTEMPTED=1
    dispatch_alert "$detail" "TeamKB backup failed; inspect the content-safe backup log." high || true
  fi
  trap - EXIT
  exit "$rc"
}
trap _backup_on_exit EXIT

# ── whose install is this? refuse a customer run that would use our keys or go nowhere ──
# Checked before the lock and before any file is read, so a misconfigured
# install fails in milliseconds with one clear line.
refuse() {
  FAILURE_REASON="$1"
  log "FATAL: $1"
  exit 1
}
case "$PROFILE" in
  intent-solutions) ;;
  customer)
    [ -n "$AGE_RECIP_LOCAL" ] ||
      refuse "customer profile: set TEAMKB_AGE_RECIPIENT to your own age recipient (there is no built-in one)"
    for recipient in "$AGE_RECIP_LOCAL" "$AGE_RECIP_VPS"; do
      if [ "$recipient" = "$IS_AGE_RECIP_LOCAL" ] || [ "$recipient" = "$IS_AGE_RECIP_VPS" ]; then
        refuse "customer profile: a recipient belongs to Intent Solutions; a customer backup is encrypted only to the customer's own keys"
      fi
    done
    if [ -z "$R2_REMOTE" ] && [ -z "$VPS_REMOTE" ] && [ "${TEAMKB_BACKUP_ALLOW_LOCAL_ONLY:-0}" != 1 ]; then
      refuse "customer profile: set TEAMKB_R2_REMOTE or TEAMKB_VPS_REMOTE to your own off-host storage, or TEAMKB_BACKUP_ALLOW_LOCAL_ONLY=1 to accept a backup that never leaves this machine"
    fi
    ;;
  *) refuse "TEAMKB_BACKUP_PROFILE must be 'intent-solutions' or 'customer', not '$PROFILE'" ;;
esac
# Every configured recipient, as age arguments. The second one is optional in the customer profile.
AGE_RECIPIENT_ARGS=(-r "$AGE_RECIP_LOCAL")
[ -z "$AGE_RECIP_VPS" ] || AGE_RECIPIENT_ARGS+=(-r "$AGE_RECIP_VPS")

# ── ~/.teamkb single-writer lock (e06.12 / R13 / #27) ─────────────────────────
# Acquire an EXCLUSIVE flock BEFORE any DB/file mutation, hold it for the whole
# run (flock auto-releases when fd 9 closes on process exit). Serializes against
# brain_govern (including govern invoked by teamkb-compile-daily.sh or e06.5's
# on-push compile) so a snapshot is never taken across a non-atomic govern write.
# The backup waits for an in-flight writer (TEAMKB_LOCK_WAIT, default 300s); a
# delayed nightly backup is fine.
LOCK="${TEAMKB_LOCK:-$TEAMKB_HOME/.write.lock}"
LOCK_WAIT="${TEAMKB_LOCK_WAIT:-300}"
if command -v flock >/dev/null 2>&1; then
  mkdir -p "$TEAMKB_HOME"
  exec 9>"$LOCK"
  if ! flock -w "$LOCK_WAIT" 9; then
    RUN_SKIPPED=1
    FAILURE_REASON="writer lock remained held for ${LOCK_WAIT}s"
    log "another ~/.teamkb writer holds $LOCK after ${LOCK_WAIT}s — skipping this backup run"
    exit 0
  fi
else
  log "WARN: flock not on PATH — proceeding WITHOUT the ~/.teamkb writer lock (concurrent compile could skew this snapshot)"
fi

[ -f "$DB" ] || { FAILURE_REASON="govern DB not found"; log "FATAL: govern DB not found: $DB"; exit 1; }
[ -x "$AGE_BIN" ] || { FAILURE_REASON="age binary not found or executable"; log "FATAL: age binary not found/executable: $AGE_BIN"; exit 1; }
if [ ! -r "$AGE_KEY" ]; then
  # The restore gate decrypts with this identity. Without it every run would
  # snapshot and encrypt the brain only to fail the gate, so stop here instead.
  FAILURE_REASON="age identity file not readable (SOPS_AGE_KEY_FILE)"
  log "FATAL: age identity file not readable: $AGE_KEY (set SOPS_AGE_KEY_FILE to the key matching a recipient)"
  exit 1
fi
if ! command -v sqlite3 >/dev/null; then
  FAILURE_REASON="sqlite3 not on PATH"
  log "FATAL: sqlite3 not on PATH"
  exit 1
fi
if ! command -v zstd >/dev/null; then
  FAILURE_REASON="zstd not on PATH"
  log "FATAL: zstd not on PATH"
  exit 1
fi
if ! command -v cmp >/dev/null; then
  FAILURE_REASON="cmp not on PATH"
  log "FATAL: cmp not on PATH (diffutils); the restore gate compares secret files byte for byte"
  exit 1
fi

ts="$(date -u +%Y%m%dT%H%M%SZ)"
work="$(mktemp -d)"
shm="$(mktemp -d -p /dev/shm 2>/dev/null || mktemp -d)"
# (temp-dir cleanup is handled by the merged _backup_on_exit EXIT trap installed
# near the top, so work/shm are cleaned on every exit path including early FATALs)
stage="$work/stage"
mkdir -p "$stage/dbs"
arc="$work/teamkb-full-$ts.tar.zst"
enc="$BACKUP_DIR/teamkb-full-$ts.tar.zst.age"

log "=== full-brain backup start: $TEAMKB_HOME ==="

# 1. quiesced snapshots of both SQLite DBs (govern + compile)
sqlite3 "$DB" "VACUUM INTO '$stage/dbs/teamkb.db'"
gov_ic="$(sqlite3 "$stage/dbs/teamkb.db" 'PRAGMA integrity_check;')"
[ "$gov_ic" = "ok" ] || { FAILURE_REASON="govern DB integrity_check failed"; log "FATAL: govern DB integrity_check: $gov_ic"; exit 1; }
gov_tables="$(sqlite3 "$stage/dbs/teamkb.db" "SELECT count(*) FROM sqlite_master WHERE type='table';")"

ico_tables="-"
db_components=(dbs/teamkb.db)
if [ -f "$ICO_DB" ]; then
  sqlite3 "$ICO_DB" "VACUUM INTO '$stage/dbs/ico-state.db'"
  ico_ic="$(sqlite3 "$stage/dbs/ico-state.db" 'PRAGMA integrity_check;')"
  [ "$ico_ic" = "ok" ] || { FAILURE_REASON="compile DB integrity_check failed"; log "FATAL: compile DB integrity_check: $ico_ic"; exit 1; }
  ico_tables="$(sqlite3 "$stage/dbs/ico-state.db" "SELECT count(*) FROM sqlite_master WHERE type='table';")"
  db_components+=(dbs/ico-state.db)
else
  log "WARN: compile DB not found at $ICO_DB — backing up govern DB + corpus only"
fi
log "snapshots ok: govern integrity=ok tables=$gov_tables; compile tables=$ico_tables"

# Collect the Tier-A/B paths that actually exist (tar errors on missing paths).
present=()
for p in "${TIER_A_PATHS[@]}" "${TIER_B_PATHS[@]}"; do
  [ -e "$TEAMKB_HOME/$p" ] && present+=("$p")
done

# 2. Quiesce Tier-A/B paths into the stage under the same writer lock as the
# DB snapshots. Tar-from-live can race the growing audit/provenance tree; a
# restore must be internally consistent, so archive only the staged copy.
for p in "${present[@]}"; do
  dest="$stage/$p"
  mkdir -p "$(dirname "$dest")"
  if [ -d "$TEAMKB_HOME/$p" ]; then
    mkdir -p "$dest"
    if command -v rsync >/dev/null 2>&1; then
      rsync -a --delete "$TEAMKB_HOME/$p/" "$dest/"
    else
      rm -rf "$dest"
      cp -a "$TEAMKB_HOME/$p" "$dest"
    fi
  else
    # Files (tokens.json, origin-secret, local.json, revoked-actors.json) are staged as independent regular
    # copies: -L dereferences a symlink, so the archive holds the secret itself rather
    # than a link, and the cleanup's shred can never reach the live file.
    cp -L --preserve=mode,timestamps "$TEAMKB_HOME/$p" "$dest"
  fi
done
log "tier paths staged into $stage (${#present[@]} components)"

# 3. MANIFEST — records what was captured + the verification fingerprints.
# Counts come from the staged tree so restore checks match the archive.
raw_files="$( [ -d "$stage/brain/raw" ] && find "$stage/brain/raw" -type f | wc -l || echo 0)"
audit_files="$( [ -d "$stage/brain/audit" ] && find "$stage/brain/audit" -type f | wc -l || echo 0)"
spool_files="$( [ -d "$stage/spool" ] && find "$stage/spool" -type f | wc -l || echo 0)"
anchor_files="$( [ -d "$stage/audit" ] && find "$stage/audit" -type f | wc -l || echo 0)"
eval_anchor_files="$( [ -d "$stage/eval-anchor" ] && find "$stage/eval-anchor" -type f | wc -l || echo 0)"
corpus_machine_files="$( [ -d "$stage/corpus-machine" ] && find "$stage/corpus-machine" -type f | wc -l || echo 0)"
{
  echo "schemaVersion: 1"
  echo "createdAt: $(date -u +%FT%TZ)"
  echo "host: $(hostname)"
  echo "teamkbHome: $TEAMKB_HOME"
  echo "govern_db_tables: $gov_tables"
  echo "compile_db_tables: $ico_tables"
  echo "raw_files: $raw_files"
  echo "audit_files: $audit_files"
  echo "spool_files: $spool_files"
  echo "anchor_files: $anchor_files"
  echo "eval_anchor_files: $eval_anchor_files"
  echo "corpus_machine_files: $corpus_machine_files"
  echo "tierA: ${TIER_A_PATHS[*]}"
  echo "tierB: ${TIER_B_PATHS[*]}"
  # Only what this archive actually holds: no compile DB line when none was snapshotted.
  echo "components: ${db_components[*]} ${present[*]}"
  echo "note: tier paths snapshotted under writer lock before tar"
} > "$stage/MANIFEST.txt"

# 4. one archive: everything from $stage (DBs + MANIFEST + staged Tier-A/B)
tar --zstd -cf "$arc" \
  -C "$stage" MANIFEST.txt dbs "${present[@]}"
log "archived: dbs + [${present[*]}] -> $(du -h "$arc" | cut -f1)"

# 5. encrypt to every configured recipient, then shred the plaintext archive + staged DBs
# Never adopt an existing file: two runs in the same second compute the same name, and the
# cleanup deletes $enc on failure only because this run wrote it.
if [ -e "$enc" ]; then
  FAILURE_REASON="archive name already exists: $enc"
  log "FATAL: $enc already exists; refusing to overwrite or adopt it"
  exit 1
fi
ENC_WRITTEN=1
"$AGE_BIN" "${AGE_RECIPIENT_ARGS[@]}" -o "$enc" "$arc"
shred -u "$arc" 2>/dev/null || rm -f "$arc"
rm -rf "$stage/dbs"
log "encrypted ($((${#AGE_RECIPIENT_ARGS[@]} / 2)) recipient(s)) -> $enc ($(du -h "$enc" | cut -f1))"

# 6. restore round-trip on tmpfs: decrypt + extract + verify BOTH DBs + Tier-A presence
# Every gate failure goes through discard_unverified: archive deleted, reason
# recorded for the alert, non-zero exit. A failed decrypt or extract must not
# take the set -e shortcut out of the script with the archive still on disk.
discard_unverified() {
  FAILURE_REASON="restore round-trip failed: $1"
  log "FATAL: restore round-trip FAILED — $1 — discarding unrestorable backup"
  rm -f "$enc"
  exit 1
}
rdir="$shm/restore"
mkdir -p "$rdir"
if ! age_err="$("$AGE_BIN" -d -i "$AGE_KEY" -o "$shm/restore.tar.zst" "$enc" 2>&1)"; then
  log "decrypt: $(printf '%s' "$age_err" | head -n 1 | cut -c1-200)"
  discard_unverified "decrypt_failed (the identity in SOPS_AGE_KEY_FILE does not open the archive)"
fi
if ! tar --zstd -xf "$shm/restore.tar.zst" -C "$rdir"; then
  discard_unverified "extract_failed"
fi

fail=""
rgov_ic="$(sqlite3 "$rdir/dbs/teamkb.db" 'PRAGMA integrity_check;' 2>/dev/null || echo MISSING)"
rgov_tab="$(sqlite3 "$rdir/dbs/teamkb.db" "SELECT count(*) FROM sqlite_master WHERE type='table';" 2>/dev/null || echo -1)"
{ [ "$rgov_ic" = "ok" ] && [ "$rgov_tab" = "$gov_tables" ]; } || fail="$fail govern(ic=$rgov_ic tab=$rgov_tab/$gov_tables)"
if [ "$ico_tables" != "-" ]; then
  rico_ic="$(sqlite3 "$rdir/dbs/ico-state.db" 'PRAGMA integrity_check;' 2>/dev/null || echo MISSING)"
  rico_tab="$(sqlite3 "$rdir/dbs/ico-state.db" "SELECT count(*) FROM sqlite_master WHERE type='table';" 2>/dev/null || echo -1)"
  { [ "$rico_ic" = "ok" ] && [ "$rico_tab" = "$ico_tables" ]; } || fail="$fail compile(ic=$rico_ic tab=$rico_tab/$ico_tables)"
fi
# Tier-A presence: the corpus and receipts must be in the restored tree. On this
# company's brain they always exist, so their absence is itself a failure. A
# customer install that runs the plugin without the compiler has neither
# directory; there they are required exactly when the source had them.
compile_tree_required() { [ "$PROFILE" != customer ] || [ -d "$TEAMKB_HOME/brain/$1" ]; }
{ ! compile_tree_required raw || { [ -d "$rdir/brain/raw" ] && [ "$(find "$rdir/brain/raw" -type f | wc -l)" = "$raw_files" ]; }; } || fail="$fail raw_missing"
{ ! compile_tree_required audit || { [ -d "$rdir/brain/audit" ] && [ "$(find "$rdir/brain/audit" -type f | wc -l)" = "$audit_files" ]; }; } || fail="$fail audit_missing"
# The canonical spool is Tier A even when it contains only archived receipts.
# If it exists at snapshot time, require the restored directory and exact file
# count; silently dropping it would erase pending intake or its handoff proof.
{ [ ! -d "$TEAMKB_HOME/spool" ] || { [ -d "$rdir/spool" ] && [ "$(find "$rdir/spool" -type f | wc -l)" = "$spool_files" ]; }; } || fail="$fail spool_missing"
# External anchor log (the receipts trust root, R4/e06.11): if it exists on the
# source it MUST restore non-empty with a matching file count — a restore that
# silently drops it would lose all external tamper-evidence.
{ [ ! -d "$TEAMKB_HOME/audit" ] || { [ -s "$rdir/audit/anchors.jsonl" ] && [ "$(find "$rdir/audit" -type f | wc -l)" = "$anchor_files" ]; }; } || fail="$fail anchor_missing"
# These files are judged against the staged copy, not the live source: plugin
# writers do not take .write.lock and create origin-secret lazily, so the live
# tree can gain (or lose) a file between staging and this gate.
{ [ ! -e "$stage/tokens.json" ] || [ -f "$rdir/tokens.json" ]; } || fail="$fail tokens_missing"
# Plugin local mode: the per-install origin secret and the recorded tenant. When
# the source has them, the restored copy must be byte-identical to what was
# archived; a different secret rejects every pending capture, a missing
# local.json reopens the brain as tenant "local", and a missing or altered
# revoked-actors.json lets a removed person's token work again.
for f in origin-secret local.json revoked-actors.json; do
  [ -e "$stage/$f" ] || continue
  if [ ! -s "$rdir/$f" ]; then
    fail="$fail ${f//[.-]/_}_missing"
  elif ! cmp -s "$stage/$f" "$rdir/$f"; then
    fail="$fail ${f//[.-]/_}_mismatch"
  fi
done
# Tier-B eval reproducibility roots: when present on the source host, a
# brain-scoped restore must carry every file. The frozen eval snapshot cannot be
# reconstructed after the corpus advances; corpus-machine is expensive derived
# state whose restoration avoids a large rebuild.
{ [ ! -d "$TEAMKB_HOME/eval-anchor" ] || { [ -d "$rdir/eval-anchor" ] && [ "$(find "$rdir/eval-anchor" -type f | wc -l)" = "$eval_anchor_files" ]; }; } || fail="$fail eval_anchor_missing"
{ [ ! -d "$TEAMKB_HOME/corpus-machine" ] || { [ -d "$rdir/corpus-machine" ] && [ "$(find "$rdir/corpus-machine" -type f | wc -l)" = "$corpus_machine_files" ]; }; } || fail="$fail corpus_machine_missing"

# RE-VERIFY the restored anchor against the restored chain (bead compile-then-govern-6ps.8).
# Presence + file-count (above) prove the trust root was CARRIED; they do NOT prove it
# is still CONSISTENT with the restored DB. Run the standalone, zero-dependency verifier
# (the exact one a skeptic runs) against the restored anchors.jsonl + restored teamkb.db:
# a FAIL (exit 1 = HISTORY_REWRITTEN / hash / linkage break) means the receipts trust root
# did NOT survive the restore intact — treat the backup as unrestorable. WARN (exit 0, e.g.
# the restored audit repo has no remote) is fine. Absent verifier / node → NOTE, not fail
# (the presence gate above still stands, and a backup must not hard-fail on optional tooling).
ANCHOR_VERIFIER="${TEAMKB_ANCHOR_VERIFIER:-$HOME/000-projects/bobs-big-brain-plugin/scripts/verify-anchors.mjs}"
anchor_check="no anchor log on the source, re-verify not applicable"
if [ -d "$TEAMKB_HOME/audit" ] && [ -s "$rdir/audit/anchors.jsonl" ]; then
  anchor_check="restored anchor re-verify SKIPPED (verifier or node absent)"
  if [ -f "$ANCHOR_VERIFIER" ] && command -v node >/dev/null 2>&1; then
    # if/else (not `A && B || C`) so the verifier's exit is evaluated as the `if`
    # condition — safe under `set -e`, and $? in the else branch is the verifier's.
    if node "$ANCHOR_VERIFIER" --anchors "$rdir/audit/anchors.jsonl" --db "$rdir/dbs/teamkb.db" >/dev/null 2>&1; then
      : # exit 0 = PASS/WARN — the restored anchor re-verifies against the restored chain
      anchor_check="restored anchor re-verified against restored chain"
    else
      vrc=$?
      if [ "$vrc" = "1" ]; then
        fail="$fail anchor_reverify_failed"
      else
        log "NOTE: restored-anchor re-verify inconclusive (verifier exit $vrc) — presence gate still enforced"
        anchor_check="restored anchor re-verify INCONCLUSIVE (verifier exit $vrc)"
      fi
    fi
  else
    log "NOTE: standalone anchor verifier not found ($ANCHOR_VERIFIER) or node absent — restored-anchor re-verify skipped (presence gate still enforced)"
  fi
fi

[ -z "$fail" ] || discard_unverified "${fail# }"
# Report only the checks that ran: an absent compile DB, tokens.json, origin
# secret or local.json, and a skipped anchor re-verify, are named as such.
if [ "$ico_tables" != "-" ]; then db_check="govern+compile integrity verified"; else db_check="govern integrity verified (no compile DB, not archived)"; fi
present_check() { if [ -e "$stage/$1" ]; then printf '%s %s' "$1" "$2"; else printf '%s absent' "$1"; fi; }
log "restore round-trip OK: $db_check, corpus($raw_files)/audit($audit_files)/spool($spool_files)/anchor($anchor_files)/eval-anchor($eval_anchor_files)/corpus-machine($corpus_machine_files) restored on tmpfs, $(present_check tokens.json present), $(present_check origin-secret matched), $(present_check local.json matched), $(present_check revoked-actors.json matched), $anchor_check"
RUN_ACCEPTED=1

# 5b. refresh the umbrella system map's live-stats block now that the brain is
#     provably backed up. Non-fatal: the map is documentation, not the backup.
SYSTEMMAP="${TEAMKB_SYSTEMMAP:-$HOME/000-projects/bobs-big-brain-umbrella/bin/teamkb-systemmap.sh}"
if [ -x "$SYSTEMMAP" ]; then
  if "$SYSTEMMAP" >>"$LOG" 2>&1; then
    log "system map refreshed via $SYSTEMMAP"
  else
    log "WARN: system map refresh FAILED (non-fatal — backup is good)"
  fi
else
  log "system map refresh SKIPPED (not executable: $SYSTEMMAP)"
fi

# 6. off-host push (R2, or any rclone remote).
# --s3-no-head: after an upload, rclone v1.60 reads the object back by versionId, which R2
# answers with 501 NotImplemented. The upload itself had succeeded, so rclone's retry then
# skipped the "existing" file and reported success without ever checking it. Skip that
# read-back and compare MD5s here instead. For a multipart upload the remote MD5 is the one
# rclone recorded from the source while uploading (R2 checks each part as it arrives), so a
# match means the object R2 accepted is this archive. Backends that report no MD5 fall back
# to a byte-count match, and the log says which check ran.
r2_push() {
  local name local_md5 remote_md5 local_size remote_size
  name="$(basename "$enc")"
  rclone copy --s3-no-head "$enc" "$R2_REMOTE/" || return 1
  local_md5="$(md5sum < "$enc" | cut -d' ' -f1)"
  remote_md5="$(rclone md5sum "$R2_REMOTE/$name" 2>/dev/null | awk '{print $1}')"
  if [[ "$remote_md5" =~ ^[0-9a-f]{32}$ ]]; then
    if [ "$remote_md5" != "$local_md5" ]; then
      log "R2 copy md5 mismatch: local $local_md5, remote $remote_md5"
      return 1
    fi
    log "off-host push OK -> $R2_REMOTE (md5 verified)"
    return 0
  fi
  local_size="$(stat -c %s "$enc")"
  remote_size="$(rclone lsf --format s "$R2_REMOTE/$name" 2>/dev/null)"
  if [ "$remote_size" != "$local_size" ]; then
    log "R2 copy size mismatch: local $local_size, remote ${remote_size:-missing}"
    return 1
  fi
  log "off-host push OK -> $R2_REMOTE (size matched; remote reports no md5)"
}
if [ -n "$R2_REMOTE" ] && command -v rclone >/dev/null; then
  if r2_push; then
    # remote retention: keep newest $RETAIN on R2 too. R2 has no bucket lifecycle rule,
    # so without this it grows unbounded (a backup target must not accumulate forever).
    # Filenames are UTC-timestamped -> lexical sort == chronological; delete all but newest.
    r2_pruned=0
    while read -r old_r2; do
      [ -z "$old_r2" ] && continue
      rclone deletefile "$R2_REMOTE/$old_r2" 2>/dev/null && r2_pruned=$((r2_pruned + 1)) || true
    done < <(rclone lsf "$R2_REMOTE" 2>/dev/null | grep -E '^teamkb-full-.*\.tar\.zst\.age$' | sort | head -n -"$RETAIN")
    [ "$r2_pruned" -gt 0 ] && log "R2 retention: pruned $r2_pruned old archive(s); retained newest $RETAIN"
  else
    log "WARN: off-host push to $R2_REMOTE FAILED (local encrypted backup retained)"
    dispatch_alert \
      "TeamKB backup local restore passed but R2 off-host push failed: $R2_REMOTE" \
      "TeamKB backup is locally verified; R2 off-host copy failed." high || true
  fi
else
  log "off-host R2 push SKIPPED — set TEAMKB_R2_REMOTE (+ rclone remote) to enable."
fi

# 6b. off-host push over the tailnet to the VPS. The archive is already encrypted
#     to the VPS host key, so the VPS is a valid restore site; we still verify the
#     remote copy byte-for-byte by sha256 (the .age is opaque). Non-fatal on
#     failure — the local encrypted backup is retained.
if [ -n "$VPS_REMOTE" ]; then
  vhost="${VPS_REMOTE%%:*}"
  vdir="${VPS_REMOTE#*:}"
  SSHO=(-o ConnectTimeout=10 -o BatchMode=yes)
  if ssh "${SSHO[@]}" "$vhost" "mkdir -p '$vdir' && chmod 700 '$vdir'" 2>/dev/null \
     && rsync -aq -e "ssh ${SSHO[*]}" "$enc" "$VPS_REMOTE/"; then
    lsum="$(sha256sum "$enc" | cut -d' ' -f1)"
    rsum="$(ssh "${SSHO[@]}" "$vhost" "sha256sum '$vdir/$(basename "$enc")' 2>/dev/null | cut -d' ' -f1" || true)"
    if [ "$lsum" = "$rsum" ]; then
      log "off-host VPS push OK -> $VPS_REMOTE (sha256 verified)"
      # remote retention: keep newest $RETAIN on the VPS too
      ssh "${SSHO[@]}" "$vhost" "ls -1t '$vdir'/teamkb-full-*.tar.zst.age 2>/dev/null | tail -n +$((RETAIN + 1)) | xargs -r rm -f" 2>/dev/null || true
    else
      log "WARN: off-host VPS push sha256 MISMATCH (local=$lsum remote=$rsum) — remote copy suspect"
      dispatch_alert \
        "TeamKB backup local restore passed but VPS archive sha256 mismatched" \
        "TeamKB backup is locally verified; VPS off-host copy is suspect." high || true
    fi
  else
    log "WARN: off-host VPS push to $VPS_REMOTE FAILED (local encrypted backup retained)"
    dispatch_alert \
      "TeamKB backup local restore passed but VPS off-host push failed: $VPS_REMOTE" \
      "TeamKB backup is locally verified; VPS off-host copy failed." high || true
  fi
else
  log "off-host VPS push SKIPPED (TEAMKB_VPS_REMOTE empty)."
fi

# 7. retention prune (newest $RETAIN full archives; also drop legacy single-DB backups)
mapfile -t old < <(ls -1t "$BACKUP_DIR"/teamkb-full-*.tar.zst.age 2>/dev/null | tail -n +"$((RETAIN + 1))")
if [ "${#old[@]}" -gt 0 ]; then
  rm -f "${old[@]}"
  log "pruned ${#old[@]} old full backup(s); retained newest $RETAIN"
fi
mapfile -t legacy < <(ls -1 "$BACKUP_DIR"/teamkb-*.db.age 2>/dev/null)
if [ "${#legacy[@]}" -gt 0 ]; then
  rm -f "${legacy[@]}"
  log "removed ${#legacy[@]} legacy single-DB backup(s) (superseded by full-brain archive)"
fi

log "=== full-brain backup done ==="
