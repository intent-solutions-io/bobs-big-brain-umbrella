#!/usr/bin/env bash
# qmd-drift-check.sh: report when the brain's qmd falls behind upstream or its
# pins disagree.
#
# Standing rule (owner, 2026-07-26): the qmd the brain runs must not silently lag
# upstream. In July the box's qmd sat at 2.0.1 while the registrar pinned 2.5.3,
# and a govern re-index skipped silently, leaving newly approved memories
# unsearchable. Upstream then shipped 2.8.3 and 2.9.0 unnoticed. This check
# compares every version that has to move together:
#
#   installed   qmd --version of the binary the brain runs (QMD_BIN, else qmd on PATH)
#   registrar   the exact pin in the registrar's root package.json
#   runtime     the exact pin in the registrar's packages/qmd-runtime/package.json
#   plugin      stack.retrieve.version in the plugin's gsb.lock.json
#   upstream    npm view @tobilu/qmd version
#
# Exit 0 when all five agree; 1 when any differs (drift); 3 when a source could
# not be read, because an unverifiable check is the failure this exists to catch.
# A pin that is not one exact version (a range such as ^2.9.0) counts as unread.
# On 1 or 3 it sends one alert. The text names the versions, so each new state
# alerts once and a repeat of the same state does not.
#
# Where alerts go (same contract as teamkb-backup.sh, 000-docs/042):
#   TEAMKB_ALERT_CMD set   that command, as `<severity> sys-health <text>`; exit 0 = accepted.
#   unset                  this company's governed alert floor (AF_NOTIFY_ALERT_FLOOR,
#                          default ~/bin/lib/alert-floor.sh); when absent the log says so.
#   QMD_DRIFT_NO_ALERT=1   report only (for a manual run).
#
# It changes nothing: no install, no bump. Moving qmd is a deliberate lockstep
# change (registrar pins, plugin bundle, this box's binary, eval baseline).
set -uo pipefail

# Cron's PATH is /usr/bin:/bin; qmd lives under ~/.bun/bin and helpers under ~/bin.
export PATH="$HOME/.bun/bin:$HOME/bin:$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin"

PROJECTS="${BBB_PROJECTS_DIR:-$HOME/000-projects}"
REGISTRAR_DIR="${BBB_REGISTRAR_DIR:-$PROJECTS/bobs-big-brain-registrar}"
PLUGIN_DIR="${BBB_PLUGIN_DIR:-$PROJECTS/bobs-big-brain-plugin}"
QMD_BIN="${QMD_BIN:-qmd}"
NPM_BIN="${NPM_BIN:-npm}"
AF_CLI="${AF_NOTIFY_ALERT_FLOOR:-$HOME/bin/lib/alert-floor.sh}"
LOGDIR="${QMD_DRIFT_LOGDIR:-$HOME/.local/state/qmd-drift-check}"

# Open the log before any check, so a failed run is never mistaken for no run.
mkdir -p "$LOGDIR"
LOG="$LOGDIR/drift.log"
log() { printf '%s %s\n' "$(date -u +%FT%TZ)" "$*" | tee -a "$LOG"; }

# A full version, pre-release tag included, so 2.9.0-rc.1 never reads as 2.9.0.
VERSION_RE='[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?'
# First version in a line of output (qmd --version prints `qmd 2.9.0 (sha)`).
semver() { grep -oE "$VERSION_RE" | head -1; }
# A pin must be one exact version; a range such as ^2.9.0 is not a pin.
exact_pin() { grep -xE "$VERSION_RE"; }
json_field() { # <file> <python expression over d>
  python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(eval(sys.argv[2]))' "$1" "$2" 2>/dev/null
}

installed="$(timeout 30 "$QMD_BIN" --version 2>/dev/null | semver)"
registrar="$(json_field "$REGISTRAR_DIR/package.json" "d.get('devDependencies',{}).get('@tobilu/qmd') or d.get('dependencies',{}).get('@tobilu/qmd','')" | exact_pin)"
runtime="$(json_field "$REGISTRAR_DIR/packages/qmd-runtime/package.json" "d['dependencies']['@tobilu/qmd']" | exact_pin)"
plugin="$(json_field "$PLUGIN_DIR/gsb.lock.json" "d['stack']['retrieve']['version']" | exact_pin)"
upstream="$(timeout 60 "$NPM_BIN" view @tobilu/qmd version 2>/dev/null | exact_pin)"

summary="installed=${installed:-?} registrar=${registrar:-?} runtime=${runtime:-?} plugin=${plugin:-?} upstream=${upstream:-?}"

unread=()
for pair in "installed:$installed" "registrar:$registrar" "runtime:$runtime" "plugin:$plugin" "upstream:$upstream"; do
  [ -n "${pair#*:}" ] || unread+=("${pair%%:*}")
done

if [ "${#unread[@]}" -gt 0 ]; then
  verdict="unreadable"
  rc=3
  text="qmd drift check could not read: ${unread[*]} ($summary). The brain's qmd version is unverified."
else
  distinct="$(printf '%s\n' "$installed" "$registrar" "$runtime" "$plugin" "$upstream" | sort -u | wc -l)"
  if [ "$distinct" -eq 1 ]; then
    log "OK: in step at $installed ($summary)"
    exit 0
  fi
  verdict="drift"
  rc=1
  text="qmd drift: $summary. Move qmd in lockstep: registrar pins, plugin bundle, this box's binary, eval baseline."
fi

log "${verdict^^}: $text"

if [ "${QMD_DRIFT_NO_ALERT:-0}" = 1 ]; then
  log "alert skipped (QMD_DRIFT_NO_ALERT=1)"
  exit "$rc"
fi

arc=0
if [ -n "${TEAMKB_ALERT_CMD:-}" ]; then
  out="$("$TEAMKB_ALERT_CMD" high sys-health "$text" 2>&1)" || arc=$?
elif [ -f "$AF_CLI" ]; then
  out="$(AF_LLM_NORMALIZE=1 AF_HC_URL='' bash "$AF_CLI" dispatch \
    "$text" "qmd version drift; see the drift-check log." high sys-health 2>&1)" || arc=$?
else
  log "WARN: no alert sent (no TEAMKB_ALERT_CMD and no alert floor at $AF_CLI)"
  exit "$rc"
fi
printf '%s\n' "$out" >>"$LOG"
[ "$arc" -eq 0 ] || log "WARN: the alert was not accepted (rc=$arc)"
exit "$rc"
