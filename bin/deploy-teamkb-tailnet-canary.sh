#!/usr/bin/env bash
# Deploy the published team-mode plugin and the tailnet canary to a separate tailnet node.
# Failure alerts go through the intent-os alert floor, which delivers to Discord using the
# host's /etc/intentsolutions/alert-discord-webhook (readable via group alert-notify).
set -euo pipefail
umask 077

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REMOTE_HOST="${TEAMKB_CANARY_HOST:-${1:-intentsolutions}}"
PLUGIN_VERSION="${TEAMKB_CANARY_PLUGIN_VERSION:-1.3.0}"
SECRETS_SRC="${TEAMKB_CANARY_SECRETS_SRC:-$HOME/.config/intentsolutions/secrets.prod.sops.yaml}"
INTENT_OS_DIR="${INTENT_OS_DIR:-$HOME/000-projects/intent-os}"
ALERT_FLOOR_SRC="${AF_NOTIFY_ALERT_FLOOR_SRC:-$INTENT_OS_DIR/ops/alert-floor/alert-floor.sh}"

for required in \
  "$REPO_DIR/bin/teamkb-tailnet-probe.mjs" \
  "$REPO_DIR/bin/teamkb-tailnet-canary.sh" \
  "$REPO_DIR/systemd/user/teamkb-tailnet-canary.service" \
  "$REPO_DIR/systemd/user/teamkb-tailnet-canary.timer" \
  "$SECRETS_SRC" "$ALERT_FLOOR_SRC"; do
  [ -r "$required" ] || { printf 'deploy-teamkb-tailnet-canary: missing %s\n' "$required" >&2; exit 1; }
done

remote_stage="$(ssh -o BatchMode=yes "$REMOTE_HOST" 'mktemp -d /tmp/bbb-tailnet-canary.XXXXXX')"
case "$remote_stage" in
  /tmp/bbb-tailnet-canary.*) ;;
  *) printf 'deploy-teamkb-tailnet-canary: unsafe remote staging path: %s\n' "$remote_stage" >&2; exit 1 ;;
esac

cleanup() {
  ssh -o BatchMode=yes "$REMOTE_HOST" "find '$remote_stage' -mindepth 1 -delete && rmdir '$remote_stage'" >/dev/null 2>&1 || true
}
trap cleanup EXIT

rsync -a \
  "$REPO_DIR/bin/teamkb-tailnet-probe.mjs" \
  "$REPO_DIR/bin/teamkb-tailnet-canary.sh" \
  "$REPO_DIR/systemd/user/teamkb-tailnet-canary.service" \
  "$REPO_DIR/systemd/user/teamkb-tailnet-canary.timer" \
  "$SECRETS_SRC" \
  "$ALERT_FLOOR_SRC" \
  "$REMOTE_HOST:$remote_stage/"

ssh -o BatchMode=yes "$REMOTE_HOST" bash -s -- "$remote_stage" "$PLUGIN_VERSION" <<'REMOTE'
set -euo pipefail
umask 077
stage="$1"
version="$2"
release="$HOME/.local/opt/bbb-tailnet-canary/releases/governed-second-brain-$version"
current="$HOME/.local/opt/bbb-tailnet-canary/current"

mkdir -p "$HOME/.local/lib/bbb-canary" "$HOME/.local/opt/bbb-tailnet-canary/releases" \
  "$HOME/.config/systemd/user" "$HOME/.config/intentsolutions" "$HOME/bin/lib" "$HOME/bin"

if [ ! -r "$release/node_modules/governed-second-brain/plugin-runtime/governed-brain.cjs" ]; then
  mkdir -p "$release"
  npm install --prefix "$release" --omit=dev --ignore-scripts --no-audit --no-fund \
    "governed-second-brain@$version"
fi

ln -sfn "$release" "$current.next"
mv -Tf "$current.next" "$current"
install -m 0755 "$stage/teamkb-tailnet-probe.mjs" "$HOME/.local/lib/bbb-canary/teamkb-tailnet-probe.mjs"
install -m 0755 "$stage/teamkb-tailnet-canary.sh" "$HOME/.local/lib/bbb-canary/teamkb-tailnet-canary.sh"
install -m 0644 "$stage/teamkb-tailnet-canary.service" "$HOME/.config/systemd/user/teamkb-tailnet-canary.service"
install -m 0644 "$stage/teamkb-tailnet-canary.timer" "$HOME/.config/systemd/user/teamkb-tailnet-canary.timer"
install -m 0600 "$stage/secrets.prod.sops.yaml" "$HOME/.config/intentsolutions/secrets.prod.sops.yaml"
install -m 0755 "$stage/alert-floor.sh" "$HOME/bin/lib/alert-floor.sh"

# Fail the deploy now, not at the first failed canary, if alerts could not be delivered.
test -r /etc/intentsolutions/alert-discord-webhook \
  || { echo "canary alerts need read access to /etc/intentsolutions/alert-discord-webhook (group alert-notify)" >&2; exit 1; }

systemctl --user daemon-reload
systemctl --user enable teamkb-tailnet-canary.timer >/dev/null
REMOTE

printf 'Deployed Bob\047s Big Brain tailnet canary to %s (plugin %s).\n' "$REMOTE_HOST" "$PLUGIN_VERSION"

# On-deploy proof: one fresh run of the newly installed canary, in one remote
# step so its exit status is the verdict. A run already in progress (the timer)
# would absorb a start request and report the OLD files' result, so wait for it
# to finish first, then require a receipt that did not exist before the start.
if ! proof="$(ssh -o BatchMode=yes "$REMOTE_HOST" bash -s <<'PROOF'
set -euo pipefail
unit=teamkb-tailnet-canary.service
latest="$HOME/.local/state/teamkb-tailnet-canary/latest.json"
for _ in $(seq 1 60); do
  systemctl --user is-active --quiet "$unit" || break
  sleep 5
done
if systemctl --user is-active --quiet "$unit"; then
  echo "a previous canary run is still active after 300s" >&2
  exit 1
fi
before="$(readlink "$latest" 2>/dev/null || true)"
systemctl --user start "$unit"
after="$(readlink "$latest" 2>/dev/null || true)"
if [ -z "$after" ] || [ "$after" = "$before" ]; then
  echo "the canary did not write a new receipt" >&2
  exit 1
fi
# The tier the service itself runs: its own TEAMKB_CANARY_TIER, else the
# wrapper's default. A service-level rollback to b is then still accepted.
expected="$(systemctl --user show -p Environment --value "$unit" | tr ' ' '\n' \
  | sed -n 's/^TEAMKB_CANARY_TIER=//p' | tail -1)"
jq -ce '. as $r | select($r.ok == true and $r.tier == $ARGS.named.tier)
  | {ok, tier, at, receipt: $ARGS.named.receipt}' --arg receipt "$after" --arg tier "${expected:-c}" "$latest"
PROOF
)"; then
  printf 'On-deploy proof FAILED; see: ssh %s journalctl --user -u teamkb-tailnet-canary.service -n 40\n' "$REMOTE_HOST" >&2
  exit 1
fi
printf 'On-deploy proof passed: %s\n' "$proof"
