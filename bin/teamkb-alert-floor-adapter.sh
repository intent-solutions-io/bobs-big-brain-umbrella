#!/usr/bin/env bash
# teamkb-alert-floor-adapter.sh — the TEAMKB_ALERT_CMD contract, delivered
# through the Intent Solutions alert floor (bin/lib/alert-floor.sh on our hosts).
#
# The contract, shared by the brain's scheduled jobs (backup, nightly compile,
# ops sweeps):
#
#   $TEAMKB_ALERT_CMD <severity> <topic> <text>
#
#   severity  info | high | critical
#   topic     a short channel name, for example sys-backups
#   text      one line; never secrets or memory content
#   exit 0    the alert was accepted for delivery
#
# Unset TEAMKB_ALERT_CMD means "log only". Other installs point it at their own
# command: bin/teamkb-alert-webhook.sh, or anything that takes the same three
# arguments.
#
# Accepted here means the floor took it: delivered, suppressed as a duplicate,
# or below its delivery threshold (routine events are audit-logged by design).
set -uo pipefail

usage() { echo "usage: teamkb-alert-floor-adapter.sh <info|high|critical> <topic> <text>" >&2; exit 64; }
[ "$#" -eq 3 ] || usage
severity=$1 topic=$2 text=$3
case "$severity" in info | high | critical) ;; *) usage ;; esac
[ -n "$topic" ] && [ -n "$text" ] || usage

floor="${AF_NOTIFY_ALERT_FLOOR:-$HOME/bin/lib/alert-floor.sh}"
if [ ! -f "$floor" ]; then
  echo "teamkb-alert-floor-adapter: alert floor not found at $floor" >&2
  exit 69
fi

rc=0
out="$(AF_LLM_NORMALIZE=1 bash "$floor" dispatch "$text" "$text" "$severity" "$topic" 2>&1)" || rc=$?
printf '%s\n' "$out"
case "$out" in
  *status=delivered* | *status=dedup_suppressed* | *status=below_threshold*) exit 0 ;;
esac
echo "teamkb-alert-floor-adapter: the alert floor did not accept the alert (rc=$rc)" >&2
[ "$rc" -ne 0 ] && exit "$rc"
exit 1
