#!/usr/bin/env bash
# teamkb-alert-webhook.sh — the TEAMKB_ALERT_CMD contract as one JSON POST.
#
#   TEAMKB_ALERT_CMD=/path/to/teamkb-alert-webhook.sh
#   TEAMKB_ALERT_WEBHOOK_URL=https://hooks.example.com/...
#
# Called as: teamkb-alert-webhook.sh <info|high|critical> <topic> <text>
# (contract: bin/teamkb-alert-floor-adapter.sh). Sends
#
#   {"severity": "...", "topic": "...", "text": "[severity] topic: text",
#    "content": "[severity] topic: text"}
#
# with Content-Type application/json; "text" and "content" carry the same line
# so receivers that read either field show it. Exit 0 on a 2xx answer within
# 10 seconds; anything else exits non-zero. The URL is read from the
# environment only and never printed, because many webhook URLs embed their
# token.
set -uo pipefail

usage() { echo "usage: teamkb-alert-webhook.sh <info|high|critical> <topic> <text>" >&2; exit 64; }
[ "$#" -eq 3 ] || usage
case "$1" in info | high | critical) ;; *) usage ;; esac
[ -n "$2" ] && [ -n "$3" ] || usage

url="${TEAMKB_ALERT_WEBHOOK_URL:-}"
if [ -z "$url" ]; then
  echo "teamkb-alert-webhook: TEAMKB_ALERT_WEBHOOK_URL is not set" >&2
  exit 78
fi

# json.dumps builds the body, so no field can break out of its string.
body="$(python3 -c '
import json, sys
severity, topic, text = sys.argv[1:4]
line = f"[{severity}] {topic}: {text}"
print(json.dumps({"severity": severity, "topic": topic, "text": line, "content": line}))
' "$1" "$2" "$3")" || exit 70

# Success is a completed transfer AND a 2xx status. curl --fail lets redirects
# (3xx) through and redirects are not followed, so the status is checked
# separately; a transfer that fails after the status line (a truncated reply)
# makes curl exit non-zero while -w still prints that status, so curl's own
# exit code is checked first.
curl_rc=0
code="$(printf '%s' "$body" | curl -sS --max-time 10 -o /dev/null -w '%{http_code}' \
  -H 'Content-Type: application/json' --data-binary @- "$url" 2>/dev/null)" || curl_rc=$?
if [ "$curl_rc" -ne 0 ]; then
  echo "teamkb-alert-webhook: the request did not complete (curl exit $curl_rc, HTTP ${code:-000})" >&2
  exit 1
fi
case "$code" in
  2[0-9][0-9]) ;;
  *)
    echo "teamkb-alert-webhook: the webhook did not accept the alert (HTTP ${code:-000})" >&2
    exit 1
    ;;
esac
