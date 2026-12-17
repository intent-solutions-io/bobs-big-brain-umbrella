#!/usr/bin/env bash
# Hermetic proof for the TeamKB full-brain backup Buzz migration.
set -Eeuo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$ROOT/bin/teamkb-backup.sh"
TMP="$(mktemp -d)"
trap 'rm -rf -- "$TMP"' EXIT

PASS=0
FAIL=0

pass() {
  printf 'PASS: %s\n' "$*"
  PASS=$((PASS + 1))
}

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  FAIL=$((FAIL + 1))
}

assert_file() {
  local path="$1" label="$2"
  [[ -e "$path" ]] && pass "$label" || fail "$label (missing $path)"
}

assert_not_file() {
  local path="$1" label="$2"
  [[ ! -e "$path" ]] && pass "$label" || fail "$label (unexpected $path)"
}

assert_contains() {
  local needle="$1" path="$2" label="$3"
  grep -Fq -- "$needle" "$path" && pass "$label" || fail "$label (missing '$needle')"
}

for token in notify-lib intent-runtime cron_fail ntfy slack_post hooks.slack.com buzz-notify.sh; do
  if grep -Fqi -- "$token" "$SCRIPT"; then
    fail "canonical source contains retired reach: $token"
  fi
done
[[ "$FAIL" -eq 0 ]] && pass 'canonical source has no retired delivery or liveness reach'

make_case() {
  local name="$1"
  CASE="$TMP/$name"
  HOME_DIR="$CASE/home"
  TEAMKB_HOME="$CASE/teamkb"
  DB="$TEAMKB_HOME/teamkb.db"
  ICO_DB="$TEAMKB_HOME/brain/.ico/state.db"
  BACKUP_DIR="$CASE/backups"
  LOG_DIR="$CASE/log"
  LIVENESS_DIR="$CASE/liveness"
  FAKEBIN="$CASE/bin"
  AF_LOG="$CASE/af.log"
  mkdir -p "$HOME_DIR" "$TEAMKB_HOME/brain/.ico" "$TEAMKB_HOME/brain/raw" \
    "$TEAMKB_HOME/brain/audit" "$TEAMKB_HOME/spool" \
    "$TEAMKB_HOME/audit" "$TEAMKB_HOME/brain/wiki" "$TEAMKB_HOME/feedback" \
    "$TEAMKB_HOME/eval-anchor" "$TEAMKB_HOME/corpus-machine" \
    "$FAKEBIN"
  : > "$DB"
  : > "$ICO_DB"
  printf 'source\n' > "$TEAMKB_HOME/brain/raw/source.md"
  printf 'receipt\n' > "$TEAMKB_HOME/brain/audit/log.md"
  printf 'spool\n' > "$TEAMKB_HOME/spool/item.jsonl"
  printf '{"anchor":1}\n' > "$TEAMKB_HOME/audit/anchors.jsonl"
  printf 'wiki\n' > "$TEAMKB_HOME/brain/wiki/index.md"
  printf 'feedback\n' > "$TEAMKB_HOME/feedback/item.jsonl"
  printf 'frozen eval\n' > "$TEAMKB_HOME/eval-anchor/snapshot.tar.zst"
  printf 'machine corpus\n' > "$TEAMKB_HOME/corpus-machine/item.json"
  printf '{"token":"hashed"}\n' > "$TEAMKB_HOME/tokens.json"
  printf 'age-key\n' > "$CASE/age.key"

  cat > "$FAKEBIN/sqlite3" <<'EOF'
#!/usr/bin/env bash
set -u
sql="${2-}"
if [[ "${FAKE_SQLITE_MODE:-ok}" == fail ]]; then
  exit 7
fi
if [[ "$sql" == VACUUM\ INTO\ * ]]; then
  output="${sql#VACUUM INTO }"
  output="${output#\'}"
  output="${output%\'}"
  mkdir -p "$(dirname "$output")"
  printf 'sqlite-snapshot\n' > "$output"
  exit 0
fi
case "$sql" in
  'PRAGMA integrity_check;'*) printf 'ok\n' ;;
  *'count(*) FROM sqlite_master'*) printf '3\n' ;;
  *) exit 8 ;;
esac
EOF

  cat > "$FAKEBIN/age" <<'EOF'
#!/usr/bin/env bash
set -u
printf 'age %s\n' "$*" >> "${FAKE_AGE_LOG:-/dev/null}"
if [[ "${FAKE_AGE_MODE:-ok}" == fail && "$*" == *' -d '* ]]; then
  exit 7
fi
output=''
input=''
while [[ "$#" -gt 0 ]]; do
  case "$1" in
    -o) output="${2-}"; shift 2 ;;
    -i|-r) shift 2 ;;
    -d) shift ;;
    *) input="$1"; shift ;;
  esac
done
[[ -n "$output" && -n "$input" ]] || exit 8
cp -f -- "$input" "$output"
EOF

  cat > "$FAKEBIN/tar" <<'EOF'
#!/usr/bin/env bash
set -u
archive=''
destination=''
mode=''
while [[ "$#" -gt 0 ]]; do
  case "$1" in
    -cf) mode=create; archive="${2-}"; shift 2 ;;
    -xf) mode=extract; archive="${2-}"; shift 2 ;;
    -C) destination="${2-}"; shift 2 ;;
    *) shift ;;
  esac
done
if [[ "$mode" == create ]]; then
  printf 'archive\n' > "$archive"
  exit 0
fi
[[ "$mode" == extract && -f "$archive" && -n "$destination" ]] || exit 8
mkdir -p "$destination/dbs" "$destination/brain/raw" "$destination/brain/audit" "$destination/audit" \
  "$destination/eval-anchor" "$destination/corpus-machine"
: > "$destination/dbs/teamkb.db"
: > "$destination/dbs/ico-state.db"
if [[ "${FAKE_TAR_MODE:-ok}" != corrupt ]]; then
  printf 'source\n' > "$destination/brain/raw/source.md"
  printf 'receipt\n' > "$destination/brain/audit/log.md"
  printf '{"anchor":1}\n' > "$destination/audit/anchors.jsonl"
  printf '{"token":"hashed"}\n' > "$destination/tokens.json"
  if [[ "${FAKE_TAR_MODE:-ok}" != missing-eval ]]; then
    printf 'frozen eval\n' > "$destination/eval-anchor/snapshot.tar.zst"
  fi
  if [[ "${FAKE_TAR_MODE:-ok}" != missing-corpus ]]; then
    printf 'machine corpus\n' > "$destination/corpus-machine/item.json"
  fi
fi
if [[ "${FAKE_TAR_MODE:-ok}" == ok ]]; then
  mkdir -p "$destination/spool"
  printf 'spool\n' > "$destination/spool/item.jsonl"
fi
EOF

  cat > "$FAKEBIN/rsync" <<'EOF'
#!/usr/bin/env bash
set -u
args="$*"
if [[ "$args" == *' -e '* || "$args" == '-e '* ]] && [[ "${FAKE_RSYNC_MODE:-ok}" == fail ]]; then
  exit 7
fi
if [[ "$args" == *' -e '* || "$args" == '-e '* ]]; then
  exit 0
fi
src="${@: -2:1}"
dest="${@: -1}"
src="${src%/}"
dest="${dest%/}"
mkdir -p "$dest"
cp -a "$src"/. "$dest"/
EOF

  cat > "$FAKEBIN/flock" <<'EOF'
#!/usr/bin/env bash
set -u
if [[ "${FAKE_FLOCK_MODE:-ok}" == fail ]]; then
  exit 1
fi
exec /usr/bin/flock "$@"
EOF

  cat > "$FAKEBIN/ssh" <<'EOF'
#!/usr/bin/env bash
set -u
printf 'ssh %s\n' "$*" >> "${FAKE_SSH_LOG:?}"
if [[ "${FAKE_SSH_MODE:-ok}" == fail ]]; then
  exit 7
fi
exit 0
EOF

  # Fake rclone over a local directory. FAKE_RCLONE_MODE: ok | md5-mismatch | no-md5 | no-md5-short.
  # A copy without --s3-no-head stores the file and then fails, like rclone v1.60 against
  # R2 (the post-upload read-back by versionId gets 501 NotImplemented).
  cat > "$FAKEBIN/rclone" <<'EOF'
#!/usr/bin/env bash
set -u
printf 'rclone %s\n' "$*" >> "${FAKE_RCLONE_LOG:?}"
local_path() { printf '%s/%s' "${FAKE_R2_DIR:?}" "${1#*:}"; }
cmd="$1"; shift
no_head=0
[[ "${1:-}" == --s3-no-head ]] && { no_head=1; shift; }
case "$cmd" in
  copy)
    dest="$(local_path "$2")"; mkdir -p "$dest"; cp "$1" "$dest/"
    [[ "$no_head" -eq 1 ]] || { echo 'Failed to copy: NotImplemented: Not Implemented' >&2; exit 1; }
    ;;
  md5sum)
    f="$(local_path "$1")"
    case "${FAKE_RCLONE_MODE:-ok}" in
      ok) printf '%s  %s\n' "$(md5sum "$f" | cut -d' ' -f1)" "$(basename "$f")" ;;
      md5-mismatch) printf '%s  %s\n' 00000000000000000000000000000000 "$(basename "$f")" ;;
      no-md5*) printf '%34s%s\n' '' "$(basename "$f")" ;;
    esac
    ;;
  lsf)
    if [[ "$1" == --format ]]; then
      size="$(stat -c %s "$(local_path "$3")")"
      [[ "${FAKE_RCLONE_MODE:-ok}" == no-md5-short ]] && size=$((size - 1))
      echo "$size"
    else ls "$(local_path "$1")"; fi
    ;;
  deletefile) rm -f "$(local_path "$1")" ;;
  *) exit 2 ;;
esac
EOF

  cat > "$FAKEBIN/alert-floor.sh" <<'EOF'
#!/usr/bin/env bash
set -u
printf 'mode=%s normalize=%s topic=%s raw=%s fallback=%s severity=%s\n' \
  "${FAKE_AF_MODE:-delivered}" "${AF_LLM_NORMALIZE:-}" "${5-}" "${2-}" "${3-}" "${4-}" >> "${FAKE_AF_LOG:?}"
case "${FAKE_AF_MODE:-delivered}" in
  delivered) printf 'af_dispatch: status=delivered topic=%s\n' "${5-}"; exit 0 ;;
  dedup) printf 'af_dispatch: status=dedup_suppressed topic=%s\n' "${5-}"; exit 5 ;;
  fail) printf 'af_dispatch: status=failed topic=%s\n' "${5-}"; exit 3 ;;
  *) exit 9 ;;
esac
EOF

  cat > "$FAKEBIN/alert-cmd.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s|%s|%s\n' "$1" "$2" "$3" >> "${FAKE_ALERT_CMD_LOG:?}"
exit "${FAKE_ALERT_CMD_RC:-0}"
EOF

  cat > "$FAKEBIN/zstd" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF

  cat > "$CASE/systemmap.sh" <<'EOF'
#!/usr/bin/env bash
printf 'systemmap refreshed\n' >> "${SYSTEMMAP_LOG:?}"
EOF

  chmod 700 "$FAKEBIN"/* "$CASE/systemmap.sh"
  FAKE_AF_MODE=delivered
  FAKE_AGE_MODE=ok
  FAKE_FLOCK_MODE=ok
  FAKE_RSYNC_MODE=ok
  FAKE_SQLITE_MODE=ok
  FAKE_TAR_MODE=ok
  FAKE_SSH_MODE=ok
  FAKE_RCLONE_MODE=ok
  TEST_VPS_REMOTE=''
  TEST_R2_REMOTE=''
  TEST_PROFILE=''
  TEST_RECIPIENT=local
  TEST_RECIPIENT_VPS=vps
  TEST_ALLOW_LOCAL_ONLY=''
  TEST_ALERT_CMD=''
  FAKE_ALERT_CMD_RC=0
  TEST_AGE_BIN="$FAKEBIN/age"
  TEST_INTENT_OS_LIVENESS_DIR="$LIVENESS_DIR"
}

run_backup() {
  env \
    HOME="$HOME_DIR" \
    TEAMKB_HOME="$TEAMKB_HOME" \
    TEAMKB_DB="$DB" \
    TEAMKB_ICO_DB="$ICO_DB" \
    TEAMKB_BACKUP_DIR="$BACKUP_DIR" \
    TEAMKB_BACKUP_LOGDIR="$LOG_DIR" \
    TEAMKB_BACKUP_PROFILE="$TEST_PROFILE" \
    TEAMKB_BACKUP_ALLOW_LOCAL_ONLY="$TEST_ALLOW_LOCAL_ONLY" \
    TEAMKB_AGE_RECIPIENT="$TEST_RECIPIENT" \
    TEAMKB_AGE_RECIPIENT_VPS="$TEST_RECIPIENT_VPS" \
    FAKE_AGE_LOG="$CASE/age.log" \
    SOPS_AGE_KEY_FILE="$CASE/age.key" \
    AGE_BIN="$TEST_AGE_BIN" \
    TEAMKB_R2_REMOTE="$TEST_R2_REMOTE" \
    TEAMKB_VPS_REMOTE="$TEST_VPS_REMOTE" \
    TEAMKB_SYSTEMMAP="$CASE/systemmap.sh" \
    AF_NOTIFY_ALERT_FLOOR="$FAKEBIN/alert-floor.sh" \
    TEAMKB_ALERT_CMD="$TEST_ALERT_CMD" \
    FAKE_ALERT_CMD_LOG="$CASE/alert-cmd.log" \
    FAKE_ALERT_CMD_RC="$FAKE_ALERT_CMD_RC" \
    INTENT_OS_LIVENESS_DIR="$TEST_INTENT_OS_LIVENESS_DIR" \
    TEAMKB_BACKUP_LIVENESS_DIR= \
    FAKE_AF_MODE="$FAKE_AF_MODE" \
    FAKE_AF_LOG="$AF_LOG" \
    FAKE_AGE_MODE="$FAKE_AGE_MODE" \
    FAKE_FLOCK_MODE="$FAKE_FLOCK_MODE" \
    FAKE_RSYNC_MODE="$FAKE_RSYNC_MODE" \
    FAKE_SQLITE_MODE="$FAKE_SQLITE_MODE" \
    FAKE_TAR_MODE="$FAKE_TAR_MODE" \
    FAKE_SSH_MODE="$FAKE_SSH_MODE" \
    FAKE_SSH_LOG="$CASE/ssh.log" \
    FAKE_RCLONE_MODE="$FAKE_RCLONE_MODE" \
    FAKE_RCLONE_LOG="$CASE/rclone.log" \
    FAKE_R2_DIR="$CASE/r2" \
    SYSTEMMAP_LOG="$CASE/systemmap.log" \
    PATH="$FAKEBIN:$PATH" \
    bash "$SCRIPT"
}

make_case success
if run_backup; then
  pass 'verified local backup completes'
else
  fail 'verified local backup completes'
fi
compgen -G "$BACKUP_DIR/teamkb-full-*.tar.zst.age" >/dev/null && pass 'encrypted backup artifact exists' || fail 'encrypted backup artifact exists'
assert_file "$LIVENESS_DIR/teamkb-backup.beat" 'success writes beat'
assert_file "$LIVENESS_DIR/teamkb-backup.ok" 'success writes .ok only after restore'
assert_not_file "$LIVENESS_DIR/teamkb-backup.skipped" 'success clears skipped marker'
assert_contains 'restore round-trip OK' "$LOG_DIR/backup.log" 'restore proof is logged'
assert_contains 'spool(1)' "$LOG_DIR/backup.log" 'canonical spool is counted in restore proof'
assert_contains 'eval-anchor(1)' "$LOG_DIR/backup.log" 'eval anchor is counted in restore proof'
assert_contains 'corpus-machine(1)' "$LOG_DIR/backup.log" 'corpus machine is counted in restore proof'
assert_contains 'systemmap refreshed' "$CASE/systemmap.log" 'post-restore system map hook remains'

make_case missing-spool
FAKE_TAR_MODE=missing-spool
if run_backup >/dev/null; then
  fail 'missing restored spool fails closed'
else
  pass 'missing restored spool fails closed'
fi
assert_not_file "$LIVENESS_DIR/teamkb-backup.ok" 'missing restored spool withholds .ok'
assert_contains 'spool_missing' "$LOG_DIR/backup.log" 'missing restored spool is explicit'

make_case missing-eval
FAKE_TAR_MODE=missing-eval
if run_backup >/dev/null; then
  fail 'missing restored eval anchor fails closed'
else
  pass 'missing restored eval anchor fails closed'
fi
assert_not_file "$LIVENESS_DIR/teamkb-backup.ok" 'missing eval anchor withholds .ok'
assert_contains 'eval_anchor_missing' "$LOG_DIR/backup.log" 'missing eval anchor is explicit'

make_case missing-corpus
FAKE_TAR_MODE=missing-corpus
if run_backup >/dev/null; then
  fail 'missing restored corpus machine fails closed'
else
  pass 'missing restored corpus machine fails closed'
fi
assert_not_file "$LIVENESS_DIR/teamkb-backup.ok" 'missing corpus machine withholds .ok'
assert_contains 'corpus_machine_missing' "$LOG_DIR/backup.log" 'missing corpus machine is explicit'

make_case lock-skip
FAKE_FLOCK_MODE=fail
if run_backup >/dev/null; then
  pass 'lock contention exits gracefully'
else
  fail 'lock contention exits gracefully'
fi
assert_file "$LIVENESS_DIR/teamkb-backup.beat" 'lock skip writes beat'
assert_file "$LIVENESS_DIR/teamkb-backup.skipped" 'lock skip writes explicit skipped marker'
assert_not_file "$LIVENESS_DIR/teamkb-backup.ok" 'lock skip never creates false .ok'
if compgen -G "$BACKUP_DIR/teamkb-full-*.tar.zst.age" >/dev/null; then
  fail 'lock skip creates no archive'
else
  pass 'lock skip creates no archive'
fi

make_case missing-db
DB="$TEAMKB_HOME/missing.db"
if run_backup >/dev/null; then
  fail 'missing DB fails closed'
else
  pass 'missing DB fails closed'
fi
assert_file "$LIVENESS_DIR/teamkb-backup.beat" 'fatal preflight writes beat'
assert_not_file "$LIVENESS_DIR/teamkb-backup.ok" 'fatal preflight withholds .ok'
assert_contains 'topic=sys-backups' "$AF_LOG" 'fatal path uses governed sys-backups topic'
assert_contains 'normalize=1' "$AF_LOG" 'fatal path requests MiniMax normalization'

make_case restore-failure
FAKE_TAR_MODE=corrupt
if run_backup >/dev/null; then
  fail 'restore failure is non-zero'
else
  pass 'restore failure is non-zero'
fi
assert_not_file "$LIVENESS_DIR/teamkb-backup.ok" 'restore failure withholds .ok'
assert_contains 'restore round-trip failed' "$AF_LOG" 'restore failure is presented through governed dispatch'

make_case dispatch-failure
DB="$TEAMKB_HOME/missing.db"
FAKE_AF_MODE=fail
if run_backup >/dev/null; then
  fail 'missing DB remains non-zero when alert delivery fails'
else
  pass 'missing DB remains non-zero when alert delivery fails'
fi
assert_not_file "$LIVENESS_DIR/teamkb-backup.ok" 'failed alert receipt withholds .ok'
assert_contains 'mode=fail' "$AF_LOG" 'failed alert receipt remains visible'

make_case marker-failure
mkdir -p "$LIVENESS_DIR/teamkb-backup.ok"
if run_backup >/dev/null; then
  fail 'marker failure is non-zero'
else
  pass 'marker failure is non-zero'
fi
assert_file "$LIVENESS_DIR/teamkb-backup.beat" 'marker failure preserves beat'
assert_contains 'success marker write failed' "$AF_LOG" 'marker failure is governed'

make_case offhost-failure
TEST_VPS_REMOTE='fake-vps:/backups'
FAKE_RSYNC_MODE=fail
if run_backup >/dev/null; then
  pass 'off-host push failure retains a verified local backup'
else
  fail 'off-host push failure retains a verified local backup'
fi
assert_file "$LIVENESS_DIR/teamkb-backup.ok" 'off-host failure does not erase local restore success'
assert_contains 'off-host push failed' "$AF_LOG" 'off-host failure is alerted through governed dispatch'
assert_contains 'topic=sys-backups' "$AF_LOG" 'off-host alert stays on sys-backups'

# ── customer profile: no built-in keys or destinations, and never this company's keys ──
IS_LOCAL='age1me3vkelljqe2u4zcagja9ru5fdpfpw72xmch39fwle2cr0yfr4cs8vr5d8'
IS_VPS='age1csyjrdez6fhe97zsu3zden8j7x7xes6zm3yzce5fzz524wmqav4sc0vgz3'

refused_customer_case() { # <case name> <log needle> <label>
  if run_backup >/dev/null 2>&1; then
    fail "$3"
  else
    pass "$3"
  fi
  assert_contains "$2" "$LOG_DIR/backup.log" "$3: the reason is logged"
  if compgen -G "$BACKUP_DIR/teamkb-full-*" >/dev/null; then
    fail "$3: no archive is written"
  else
    pass "$3: no archive is written"
  fi
  assert_not_file "$CASE/age.log" "$3: nothing is encrypted"
  assert_not_file "$LIVENESS_DIR/teamkb-backup.ok" "$3: no success marker"
}

make_case customer-no-recipient
TEST_PROFILE=customer TEST_RECIPIENT='' TEST_RECIPIENT_VPS='' TEST_VPS_REMOTE='their-host:/backups'
refused_customer_case customer-no-recipient 'set TEAMKB_AGE_RECIPIENT to your own age recipient' \
  'customer profile without a recipient is refused'

make_case customer-our-first-key
TEST_PROFILE=customer TEST_RECIPIENT="$IS_LOCAL" TEST_RECIPIENT_VPS='' TEST_VPS_REMOTE='their-host:/backups'
refused_customer_case customer-our-first-key 'a recipient belongs to Intent Solutions' \
  "customer profile refuses this company's dev-box key"

make_case customer-our-second-key
TEST_PROFILE=customer TEST_RECIPIENT=age1customerkey TEST_RECIPIENT_VPS="$IS_VPS" TEST_VPS_REMOTE='their-host:/backups'
refused_customer_case customer-our-second-key 'a recipient belongs to Intent Solutions' \
  "customer profile refuses this company's host key as a second recipient"

make_case customer-nowhere
TEST_PROFILE=customer TEST_RECIPIENT=age1customerkey TEST_RECIPIENT_VPS=''
refused_customer_case customer-nowhere 'set TEAMKB_R2_REMOTE or TEAMKB_VPS_REMOTE to your own off-host storage' \
  'customer profile with no off-host destination is refused'

make_case unknown-profile
TEST_PROFILE=somebody-else
refused_customer_case unknown-profile "TEAMKB_BACKUP_PROFILE must be 'intent-solutions' or 'customer'" \
  'an unknown profile is refused'

make_case customer-local-only
TEST_PROFILE=customer TEST_RECIPIENT=age1customerkey TEST_RECIPIENT_VPS='' TEST_ALLOW_LOCAL_ONLY=1
if run_backup >/dev/null; then
  pass 'customer profile runs local-only when the operator accepts it'
else
  fail 'customer profile runs local-only when the operator accepts it'
fi
assert_file "$LIVENESS_DIR/teamkb-backup.ok" 'customer local-only run is restore-verified'
assert_contains 'encrypted (1 recipient(s))' "$LOG_DIR/backup.log" 'customer run encrypts to exactly one recipient'
assert_contains ' -r age1customerkey ' "$CASE/age.log" "customer run encrypts to the customer's key"
if grep -Fq -e "$IS_LOCAL" -e "$IS_VPS" "$CASE/age.log" || grep -Fq -e 'intentsolutions:' -e 'r2-teamkb:' "$LOG_DIR/backup.log"; then
  fail "customer run never names this company's keys or destinations"
else
  pass "customer run never names this company's keys or destinations"
fi
assert_not_file "$CASE/ssh.log" 'customer local-only run contacts no other machine'

# A machine that is not ours: age is found on PATH (no ~/bin/age), and the
# liveness markers stay beside the backup state, not in an Intent OS directory.
make_case customer-plain-machine
TEST_PROFILE=customer TEST_RECIPIENT=age1customerkey TEST_RECIPIENT_VPS='' TEST_ALLOW_LOCAL_ONLY=1
TEST_AGE_BIN='' TEST_INTENT_OS_LIVENESS_DIR=''
if run_backup >/dev/null; then
  pass 'customer profile finds age on PATH when ~/bin/age does not exist'
else
  fail 'customer profile finds age on PATH when ~/bin/age does not exist'
fi
assert_contains ' -r age1customerkey ' "$CASE/age.log" 'customer run used the age found on PATH'
assert_file "$HOME_DIR/.local/state/teamkb-backup/liveness/teamkb-backup.ok" \
  'customer liveness markers default beside the backup state'
assert_not_file "$HOME_DIR/.local/state/intent-os/liveness/teamkb-backup.ok" \
  'customer run writes nothing into an Intent OS liveness directory'

# A customer brain run by the plugin alone has no compiler trees (brain/raw,
# brain/audit). Their absence must not fail the restore gate there.
make_case customer-plugin-only
rm -rf "$TEAMKB_HOME/brain/raw" "$TEAMKB_HOME/brain/audit"
TEST_PROFILE=customer TEST_RECIPIENT=age1customerkey TEST_RECIPIENT_VPS='' TEST_ALLOW_LOCAL_ONLY=1
if run_backup >/dev/null; then
  pass 'customer brain without compiler trees backs up and restores'
else
  fail 'customer brain without compiler trees backs up and restores'
fi
assert_file "$LIVENESS_DIR/teamkb-backup.ok" 'customer plugin-only run is restore-verified'

make_case customer-two-keys-offhost
TEST_PROFILE=customer TEST_RECIPIENT=age1customerkey TEST_RECIPIENT_VPS=age1customersecond TEST_VPS_REMOTE='their-host:/backups'
if run_backup >/dev/null; then
  pass 'customer profile with its own keys and destination completes'
else
  fail 'customer profile with its own keys and destination completes'
fi
assert_contains 'encrypted (2 recipient(s))' "$LOG_DIR/backup.log" 'customer run with two keys encrypts to both'
assert_contains 'their-host' "$CASE/ssh.log" "customer run pushes to the customer's own host"

# The default profile is unchanged: both company recipients, as before.
make_case default-profile-recipients
TEST_RECIPIENT="$IS_LOCAL" TEST_RECIPIENT_VPS="$IS_VPS"
if run_backup >/dev/null; then
  pass 'default profile still accepts the company recipients'
else
  fail 'default profile still accepts the company recipients'
fi
assert_contains 'encrypted (2 recipient(s))' "$LOG_DIR/backup.log" 'default profile still encrypts to two recipients'

# ── alerts through TEAMKB_ALERT_CMD (000-docs/042) ──
make_case customer-alert-command
TEST_PROFILE=customer TEST_RECIPIENT=age1customerkey TEST_RECIPIENT_VPS='' TEST_VPS_REMOTE='their-host:/backups'
FAKE_RSYNC_MODE=fail TEST_ALERT_CMD="$FAKEBIN/alert-cmd.sh"
run_backup >/dev/null || fail 'customer off-host failure keeps a verified local backup'
assert_contains 'high|sys-backups|TeamKB backup local restore passed but VPS off-host push failed: their-host:/backups' \
  "$CASE/alert-cmd.log" 'customer off-host failure goes to the alert command'
assert_not_file "$AF_LOG" "customer run never calls this company's alert floor"

make_case customer-refused-alert-command
TEST_PROFILE=customer TEST_RECIPIENT=age1customerkey TEST_RECIPIENT_VPS='' TEST_ALERT_CMD="$FAKEBIN/alert-cmd.sh"
run_backup >/dev/null 2>&1 && fail 'customer run with no destination is refused'
assert_contains 'high|sys-backups|TeamKB full-brain backup failed: customer profile: set TEAMKB_R2_REMOTE' \
  "$CASE/alert-cmd.log" 'a refused customer run alerts through the command'

make_case customer-no-alert-command
TEST_PROFILE=customer TEST_RECIPIENT=age1customerkey TEST_RECIPIENT_VPS='' TEST_VPS_REMOTE='their-host:/backups'
FAKE_RSYNC_MODE=fail
run_backup >/dev/null || fail 'customer run without an alert command still completes'
assert_contains 'no alert sent (set TEAMKB_ALERT_CMD' "$LOG_DIR/backup.log" 'customer run without a command logs that no alert was sent'
assert_not_file "$AF_LOG" "customer run without a command does not fall back to this company's floor"

make_case default-profile-alert-command
DB="$TEAMKB_HOME/missing.db" TEST_ALERT_CMD="$FAKEBIN/alert-cmd.sh"
run_backup >/dev/null && fail 'missing DB fails closed with an alert command'
assert_contains 'high|sys-backups|TeamKB full-brain backup failed' "$CASE/alert-cmd.log" 'a configured command replaces the floor in the company profile'
assert_not_file "$AF_LOG" 'the floor is not also called'

make_case alert-command-refuses
DB="$TEAMKB_HOME/missing.db" TEST_ALERT_CMD="$FAKEBIN/alert-cmd.sh" FAKE_ALERT_CMD_RC=1
if run_backup >/dev/null; then
  fail 'a refused alert does not turn a failure into success'
else
  pass 'a refused alert does not turn a failure into success'
fi
assert_contains 'the alert command did not accept the sys-backups alert (rc=1)' "$LOG_DIR/backup.log" 'a refused alert is logged'

# ── R2 push: skip rclone's versionId read-back (R2 answers 501) and verify the copy here ──
make_case r2-verified
TEST_R2_REMOTE='fake-r2:teamkb-backups'
run_backup >/dev/null || fail 'R2 push with a matching md5 completes'
assert_contains 'off-host push OK -> fake-r2:teamkb-backups (md5 verified)' "$LOG_DIR/backup.log" 'R2 copy is md5-verified, not assumed'
assert_contains 'copy --s3-no-head' "$CASE/rclone.log" 'R2 upload skips the versionId read-back that R2 rejects'
assert_not_file "$AF_LOG" 'a verified R2 copy raises no alert'

make_case r2-md5-mismatch
TEST_R2_REMOTE='fake-r2:teamkb-backups' FAKE_RCLONE_MODE=md5-mismatch
run_backup >/dev/null || fail 'an R2 md5 mismatch keeps the verified local backup'
assert_contains 'R2 copy md5 mismatch' "$LOG_DIR/backup.log" 'an R2 md5 mismatch is logged'
assert_contains 'R2 off-host push failed' "$AF_LOG" 'an R2 md5 mismatch is alerted'

make_case r2-no-md5
TEST_R2_REMOTE='fake-r2:teamkb-backups' FAKE_RCLONE_MODE=no-md5
run_backup >/dev/null || fail 'a remote without md5 still completes'
assert_contains '(size matched; remote reports no md5)' "$LOG_DIR/backup.log" 'a remote without md5 falls back to a stated size check'

make_case r2-no-md5-short
TEST_R2_REMOTE='fake-r2:teamkb-backups' FAKE_RCLONE_MODE=no-md5-short
run_backup >/dev/null || fail 'a short copy on a remote without md5 keeps the verified local backup'
assert_contains 'R2 copy size mismatch' "$LOG_DIR/backup.log" 'a short copy on a remote without md5 is caught'
assert_contains 'R2 off-host push failed' "$AF_LOG" 'a short copy on a remote without md5 is alerted'

printf 'Focused checks: %d passed, %d failed\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
