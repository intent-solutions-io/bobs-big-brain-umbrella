#!/usr/bin/env bash
# Prove the two TEAMKB_ALERT_CMD commands: bin/teamkb-alert-floor-adapter.sh
# against a stand-in alert floor, and bin/teamkb-alert-webhook.sh against a
# local HTTP receiver. No network beyond 127.0.0.1, nothing outside a temp dir.
set -uo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
receiver_pid=""
trap '[ -n "$receiver_pid" ] && kill "$receiver_pid" 2>/dev/null; rm -rf "$work"' EXIT
failures=0
pass() { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; failures=$((failures + 1)); }
expect_rc() { # <want> <label> <cmd...>
  local want=$1 label=$2 got=0; shift 2
  "$@" >"$work/out" 2>&1 || got=$?
  if [ "$got" -eq "$want" ]; then pass "$label"; else fail "$label (exit $got, wanted $want)"; cat "$work/out"; fi
}

adapter="$root/bin/teamkb-alert-floor-adapter.sh"
floor="$work/alert-floor.sh"
# A stand-in floor: records its arguments and answers with $FLOOR_STATUS / $FLOOR_RC.
cat >"$floor" <<'FLOOR'
[ "$1" = dispatch ] || exit 64
printf '%s\n' "$2|$3|$4|$5" >>"$FLOOR_LOG"
echo "af_dispatch: corr=x status=$FLOOR_STATUS"
exit "${FLOOR_RC:-0}"
FLOOR
export AF_NOTIFY_ALERT_FLOOR="$floor" FLOOR_LOG="$work/floor.log"

FLOOR_STATUS=delivered expect_rc 0 'adapter: a delivered alert is accepted' "$adapter" high sys-backups 'backup failed'
if [ "$(tail -1 "$work/floor.log")" = 'backup failed|backup failed|high|sys-backups' ]; then
  pass 'adapter: passes text, severity and topic to the floor dispatch'
else
  fail 'adapter: passes text, severity and topic to the floor dispatch'; cat "$work/floor.log"
fi
FLOOR_STATUS=below_threshold expect_rc 0 'adapter: a routine event the floor only logs is accepted' "$adapter" info sys-health ok
FLOOR_STATUS=dedup_suppressed expect_rc 0 'adapter: a suppressed duplicate is accepted' "$adapter" high sys-health again
FLOOR_STATUS=failed expect_rc 1 'adapter: an alert the floor did not take is refused' "$adapter" high sys-health x
FLOOR_STATUS=failed FLOOR_RC=7 expect_rc 7 'adapter: the floor exit code is kept when it failed' "$adapter" high sys-health x
expect_rc 64 'adapter: an unknown severity is a usage error' "$adapter" warning sys-health x
expect_rc 64 'adapter: an empty text is a usage error' "$adapter" high sys-health ''
AF_NOTIFY_ALERT_FLOOR="$work/absent.sh" expect_rc 69 'adapter: a missing floor is reported, not ignored' "$adapter" high sys-health x

webhook="$root/bin/teamkb-alert-webhook.sh"
# A local receiver: answers $RECEIVER_CODE and saves each body.
cat >"$work/receiver.py" <<'PY'
import http.server, os, sys
class H(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
        with open(os.environ["BODY_LOG"], "ab") as f:
            f.write(self.headers.get("Content-Type", "").encode() + b"\t" + body + b"\n")
        mode = open(os.environ["RECEIVER_CODE_FILE"]).read().strip()
        if mode == "200-truncated":
            # Promise 100 bytes, send 5, hang up: curl sees status 200, then a failed transfer.
            self.send_response(200); self.send_header("Content-Length", "100"); self.end_headers()
            self.wfile.write(b"short"); self.wfile.flush()
            self.close_connection = True
            return
        self.send_response(int(mode)); self.end_headers()
    def log_message(self, *a): pass
s = http.server.HTTPServer(("127.0.0.1", 0), H)
open(os.environ["PORT_FILE"], "w").write(str(s.server_address[1]))
s.serve_forever()
PY
export BODY_LOG="$work/bodies" RECEIVER_CODE_FILE="$work/code" PORT_FILE="$work/port"
echo 204 >"$work/code"
python3 "$work/receiver.py" & receiver_pid=$!
for _ in $(seq 50); do [ -s "$work/port" ] && break; sleep 0.1; done
port="$(cat "$work/port")"
export TEAMKB_ALERT_WEBHOOK_URL="http://127.0.0.1:$port/hook/secret-token"

expect_rc 0 'webhook: a 2xx answer is accepted' "$webhook" critical sys-incidents 'compile "aborted" \ early'
python3 - "$work/bodies" <<'PY' && pass 'webhook: sends JSON with severity, topic and one readable line' || fail 'webhook: sends JSON with severity, topic and one readable line'
import json, sys
ctype, body = open(sys.argv[1]).read().splitlines()[-1].split("\t", 1)
d = json.loads(body)
line = '[critical] sys-incidents: compile "aborted" \\ early'
assert ctype == "application/json", ctype
assert d == {"severity": "critical", "topic": "sys-incidents", "text": line, "content": line}, d
PY
if grep -q 'secret-token' "$work/out"; then fail 'webhook: never prints the URL'; else pass 'webhook: never prints the URL'; fi
echo 200-truncated >"$work/code"
expect_rc 1 'webhook: a 200 whose reply is cut short is refused' "$webhook" high sys-incidents x
echo 302 >"$work/code"
expect_rc 1 'webhook: a redirect is refused, not counted as delivered' "$webhook" high sys-incidents x
echo 500 >"$work/code"
expect_rc 1 'webhook: a non-2xx answer is refused' "$webhook" high sys-incidents x
if grep -q 'secret-token' "$work/out"; then fail 'webhook: a refusal does not print the URL'; else pass 'webhook: a refusal does not print the URL'; fi
TEAMKB_ALERT_WEBHOOK_URL='' expect_rc 78 'webhook: no URL configured is reported' "$webhook" high sys-incidents x
expect_rc 64 'webhook: an unknown severity is a usage error' "$webhook" loud sys-incidents x

if [ "$failures" -eq 0 ]; then echo 'all cases passed'; else echo "$failures case(s) failed"; exit 1; fi
