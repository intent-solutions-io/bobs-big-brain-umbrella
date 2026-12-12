#!/usr/bin/env bash
#
# test-check-changed.sh — self-test for scripts/check-changed.sh.
#
# Covers the decision rules (through --files, so nothing runs) and proves that
# a run started from a git hook does not hand git's repository binding to the
# checks it starts.
#
# Usage:  scripts/test-check-changed.sh
# Exit 0 when every case behaves, 1 otherwise.
set -euo pipefail

# This test may itself be started from a hook; keep its fixture independent.
# shellcheck disable=SC2046
unset $(git rev-parse --local-env-vars 2>/dev/null || true)

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$ROOT/scripts/check-changed.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

failures=0
pass() { printf 'ok   %s\n' "$1"; }
fail() {
  printf 'FAIL %s\n' "$1"
  failures=$((failures + 1))
}

# verdict_for <path...> — the verdict the script prints for these paths.
verdict_for() {
  (cd "$ROOT" && bash "$SCRIPT" --files "$@") | sed -n 's/^check-changed: verdict: //p'
}

expect_verdict() { # name expected path...
  local name="$1" expected="$2" got
  shift 2
  got="$(verdict_for "$@")"
  if [[ "$got" == "$expected" ]]; then pass "$name"; else fail "$name (got '$got', want '$expected')"; fi
}

expect_verdict 'beads export alone runs nothing' none .beads/issues.jsonl .beads/interactions.jsonl
expect_verdict 'README change runs every check' all README.md
expect_verdict 'doc under 000-docs runs every check' all 000-docs/005-AT-ARCH-grounded-system-map-and-backup-scope.md
expect_verdict 'workflow change runs every check' all .github/workflows/docs-honesty.yml
expect_verdict 'script change runs every check' all bin/gsb
expect_verdict 'beads export beside a real change runs every check' all .beads/issues.jsonl system-graph.yml

if (cd "$ROOT" && bash "$SCRIPT" --bogus >/dev/null 2>&1); then
  fail 'unknown argument is refused'
else
  pass 'unknown argument is refused'
fi

# Every check the script names is a command a workflow runs.
missing=0
while IFS= read -r command; do
  [[ "$command" == lint_shell ]] && continue
  if ! grep -rqF -- "$command" "$ROOT/.github/workflows"; then
    printf '     no workflow runs: %s\n' "$command"
    missing=1
  fi
done < <(sed -n "s/^  '[^|]*|\(.*\)'$/\1/p" "$SCRIPT")
if ((missing == 0)); then pass 'each check is a command a workflow runs'; else fail 'each check is a command a workflow runs'; fi

# Hook variables must not reach the checks. The fixture replaces every check
# with a stand-in that records the git variables it was started with.
fixture="$TMP/repo"
mkdir -p "$fixture/scripts"
cp "$SCRIPT" "$fixture/scripts/check-changed.sh"
seen="$TMP/seen-env"
binding='GIT_DIR|GIT_WORK_TREE|GIT_INDEX_FILE|GIT_COMMON_DIR|GIT_PREFIX|GIT_OBJECT_DIRECTORY'
: >"$seen"
for stub in audit-harness test-lint-forbidden-words.sh lint-forbidden-words.sh \
  test-teamkb-compile-lock.sh test-check-changed.sh; do
  printf '#!/usr/bin/env bash\nenv | grep -E "^(%s)=" >>"%s" || true\n' "$binding" "$seen" >"$fixture/scripts/$stub"
  chmod +x "$fixture/scripts/$stub"
done
printf 'import os\nopen(%s, "a").write("".join(k + "\\n" for k in os.environ if k in %s.split("|")))\n' \
  "'$seen'" "'$binding'" >"$fixture/scripts/render-system-graph.py"
(
  cd "$fixture"
  git init -q
  git -c user.name=fixture -c user.email=fixture@example.invalid add .
  git -c user.name=fixture -c user.email=fixture@example.invalid commit -q -m fixture
  echo change >changed.txt
)
if out="$(cd "$fixture" && GIT_DIR="$fixture/.git" GIT_WORK_TREE="$fixture" \
  GIT_INDEX_FILE="$fixture/.git/index" GIT_PREFIX='' CHECK_CHANGED_BASE=HEAD \
  bash scripts/check-changed.sh 2>&1)" && grep -q 'check-changed: passed' <<<"$out"; then
  if [[ -s "$seen" ]]; then
    fail "hook variables reached the checks: $(sort -u "$seen" | tr '\n' ' ')"
  else
    pass 'hook variables do not reach the checks'
  fi
else
  printf '%s\n' "$out"
  fail 'fixture run did not pass'
fi

if ((failures > 0)); then
  printf '%d case(s) failed\n' "$failures"
  exit 1
fi
echo 'all cases passed'
