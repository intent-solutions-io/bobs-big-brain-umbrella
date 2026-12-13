#!/usr/bin/env bash
# Self-test for bin/qmd-drift-check.sh with stand-in qmd, npm and alert commands.
# Touches nothing outside a temporary directory.
# ok/no always return 0, so `test && ok || no` is a plain if/else (SC2015); the
# single-quoted printf formats write stub scripts whose $1..$3 must stay literal (SC2016).
# shellcheck disable=SC2015,SC2016
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CHECK="$HERE/bin/qmd-drift-check.sh"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
pass=0
fail=0

ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
no() { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; }

# setup <installed|""> <registrar> <runtime> <plugin> <upstream|"">
setup() {
  rm -rf "$T/case"
  mkdir -p "$T/case/reg/packages/qmd-runtime" "$T/case/plugin" "$T/case/bin" "$T/case/log"
  printf '{"devDependencies":{"@tobilu/qmd":"%s"}}\n' "$2" >"$T/case/reg/package.json"
  printf '{"dependencies":{"@tobilu/qmd":"%s"}}\n' "$3" >"$T/case/reg/packages/qmd-runtime/package.json"
  printf '{"stack":{"retrieve":{"version":"%s"}}}\n' "$4" >"$T/case/plugin/gsb.lock.json"
  if [ -n "$1" ]; then
    printf '#!/bin/sh\necho "qmd %s"\n' "$1" >"$T/case/bin/qmd"
  else
    printf '#!/bin/sh\nexit 127\n' >"$T/case/bin/qmd"
  fi
  if [ -n "$5" ]; then
    printf '#!/bin/sh\necho "%s"\n' "$5" >"$T/case/bin/npm"
  else
    printf '#!/bin/sh\necho "npm ERR! network" >&2\nexit 1\n' >"$T/case/bin/npm"
  fi
  printf '#!/bin/sh\nprintf "%%s|%%s|%%s\\n" "$1" "$2" "$3" >>"%s/case/alerts"\n' "$T" >"$T/case/bin/alert"
  chmod +x "$T/case/bin/"*
}

run() { # extra env assignments as arguments
  env -i HOME="$T/case" PATH=/usr/bin:/bin \
    BBB_REGISTRAR_DIR="$T/case/reg" BBB_PLUGIN_DIR="$T/case/plugin" \
    QMD_BIN="$T/case/bin/qmd" NPM_BIN="$T/case/bin/npm" \
    TEAMKB_ALERT_CMD="$T/case/bin/alert" QMD_DRIFT_LOGDIR="$T/case/log" \
    "$@" bash "$CHECK" >"$T/case/out" 2>&1
}
alerts() { [ -f "$T/case/alerts" ] && wc -l <"$T/case/alerts" | tr -d ' ' || echo 0; }

setup 2.9.0 2.9.0 2.9.0 2.9.0 2.9.0
run; rc=$?
[ "$rc" = 0 ] && [ "$(alerts)" = 0 ] && grep -q 'OK: in step at 2.9.0' "$T/case/log/drift.log" \
  && ok "all five agree: exit 0, no alert, logged" || no "all five agree (rc=$rc alerts=$(alerts))"

setup 2.5.3 2.5.3 2.5.3 2.5.3 2.9.0
run; rc=$?
[ "$rc" = 1 ] && [ "$(alerts)" = 1 ] \
  && grep -q '^high|sys-health|qmd drift: installed=2.5.3 registrar=2.5.3 runtime=2.5.3 plugin=2.5.3 upstream=2.9.0' "$T/case/alerts" \
  && ok "upstream newer: exit 1, one high sys-health alert naming every version" || no "upstream newer (rc=$rc)"

setup 2.0.1 2.5.3 2.5.3 2.5.3 2.5.3
run; rc=$?
[ "$rc" = 1 ] && grep -q 'installed=2.0.1 registrar=2.5.3' "$T/case/alerts" \
  && ok "July's case, installed behind the pin: drift" || no "installed behind the pin (rc=$rc)"

setup 2.5.3 2.5.3 2.9.0 2.5.3 2.9.0
run; rc=$?
[ "$rc" = 1 ] && ok "pins disagree with each other: drift" || no "pins disagree (rc=$rc)"

setup "" 2.5.3 2.5.3 2.5.3 2.5.3
run; rc=$?
[ "$rc" = 3 ] && grep -q 'could not read: installed' "$T/case/alerts" \
  && ok "qmd not runnable: exit 3 and an alert, never a silent pass" || no "qmd not runnable (rc=$rc)"

setup 2.5.3 2.5.3 2.5.3 2.5.3 ""
run; rc=$?
[ "$rc" = 3 ] && grep -q 'could not read: upstream' "$T/case/alerts" \
  && ok "npm unreachable: exit 3 and an alert" || no "npm unreachable (rc=$rc)"

setup 2.5.3 2.5.3 2.5.3 2.5.3 2.9.0
rm "$T/case/plugin/gsb.lock.json"
run; rc=$?
[ "$rc" = 3 ] && grep -q 'could not read: plugin' "$T/case/alerts" \
  && ok "missing plugin lock: exit 3" || no "missing plugin lock (rc=$rc)"

setup 2.9.0 2.9.0-rc.1 2.9.0 2.9.0 2.9.0
run; rc=$?
[ "$rc" = 1 ] && grep -q 'registrar=2.9.0-rc.1' "$T/case/alerts" \
  && ok "a pre-release pin is not the release: drift, tag kept" || no "pre-release pin (rc=$rc)"

setup 2.9.0 '^2.9.0' 2.9.0 2.9.0 2.9.0
run; rc=$?
[ "$rc" = 3 ] && grep -q 'could not read: registrar' "$T/case/alerts" \
  && ok "a range is not a pin: exit 3" || no "range pin (rc=$rc)"

setup 2.5.3 2.5.3 2.5.3 2.5.3 2.9.0
run QMD_DRIFT_NO_ALERT=1; rc=$?
[ "$rc" = 1 ] && [ "$(alerts)" = 0 ] && grep -q 'alert skipped' "$T/case/log/drift.log" \
  && ok "report-only mode: drift exit 1, no alert" || no "report-only mode (rc=$rc alerts=$(alerts))"

setup 2.5.3 2.5.3 2.5.3 2.5.3 2.9.0
env -i HOME="$T/case" PATH=/usr/bin:/bin \
  BBB_REGISTRAR_DIR="$T/case/reg" BBB_PLUGIN_DIR="$T/case/plugin" \
  QMD_BIN="$T/case/bin/qmd" NPM_BIN="$T/case/bin/npm" QMD_DRIFT_LOGDIR="$T/case/log" \
  AF_NOTIFY_ALERT_FLOOR="$T/case/none.sh" bash "$CHECK" >"$T/case/out" 2>&1; rc=$?
[ "$rc" = 1 ] && grep -q 'WARN: no alert sent' "$T/case/log/drift.log" \
  && ok "no alert route: drift still exits 1 and the log says no alert went out" || no "no alert route (rc=$rc)"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
