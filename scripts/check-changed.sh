#!/usr/bin/env bash
# check-changed: run this repo's CI checks before a push.
#
# Usage: scripts/check-changed.sh [--print] [--files <path>...]
#   --print   show what would run and why, run nothing
#   --files   decide for these paths instead of the git diff (implies --print)
#
# The checks take about half a minute together, so nothing is narrowed: a change
# that touches only the beads export runs nothing, anything else runs every
# check the workflows run. When the change cannot be worked out, they all run.
#
# A pass is recorded against the exact working tree, so a repeat is instant.
# CI still runs everything on every pull request.
set -euo pipefail

# Absolute path of this file, taken before any directory change.
SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"

# A git hook exports GIT_DIR, GIT_INDEX_FILE and other variables that bind every
# child git command to this repository. Tests that create their own repositories
# would then commit to and reconfigure this one. Drop them before anything runs.
# shellcheck disable=SC2046
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_PREFIX \
  GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
  $(git rev-parse --local-env-vars 2>/dev/null || true)

BASE_REF="${CHECK_CHANGED_BASE:-origin/main}"

# Paths no check reads.
IGNORE='^\.beads/'

say() { printf 'check-changed: %s\n' "$*"; }

# Lints tracked files and new files not yet added, the same set the pass
# record below is keyed on, so adding a file later cannot skip its first lint.
lint_shell() {
  local files=()
  mapfile -t files < <(git ls-files --cached --others --exclude-standard | sort -u | while read -r f; do
    [[ -f "$f" ]] && head -1 "$f" 2>/dev/null | grep -qE '^#!.*(bash|sh)\b' && echo "$f"
  done)
  ((${#files[@]} == 0)) || shellcheck --severity=warning "${files[@]}"
}

# Fails with a clear message instead of skipping when bats is not installed.
run_bats() {
  command -v bats >/dev/null 2>&1 || {
    echo "bats is not installed (apt-get install bats); CI runs this check, so it is not skipped here"
    return 127
  }
  bats "$@"
}

# name | command — the same commands the workflows run.
CHECKS=(
  'harness pins|./scripts/audit-harness verify'
  'claim-word lint self-test|bash scripts/test-lint-forbidden-words.sh'
  'claim-word lint on README|bash scripts/lint-forbidden-words.sh README.md'
  'system graph matches its doc|python3 scripts/render-system-graph.py --check'
  'shellcheck on shell scripts|lint_shell'
  'signal gathering on isolated histories|python3 scripts/test-gather-signals.py'
  'compile skill candidate pre-check|python3 scripts/test-teamkb-precheck.py'
  'compile-deploy ownership and rollback|bash scripts/test-teamkb-compile-lock.sh'
  'shellcheck on the deploy bats file|shellcheck scripts/test-compile-deploy.bats'
  'deploy branches and wrapper delegation|run_bats scripts/test-compile-deploy.bats'
  'plugin bundle staleness report|python3 scripts/test-gsb-bundle.py'
  'backup restore gate, alerts and install profiles|bash scripts/teamkb-backup-buzz-test.sh'
  'check-changed rules|bash scripts/test-check-changed.sh'
  'alert command contract|bash scripts/test-alert-cmd.sh'
  'qmd version drift check|bash scripts/test-qmd-drift-check.sh'
)

cd "$(git rev-parse --show-toplevel)"

mode=run
explicit=0
files=()
while (($#)); do
  case "$1" in
    --print) mode=print ;;
    --files)
      shift
      mode=print
      explicit=1
      files=("$@")
      break
      ;;
    -h | --help)
      sed -n '2,13p' "$SELF" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "check-changed: unknown argument: $1" >&2
      exit 2
      ;;
  esac
  shift
done

reason=''
base=''
if ((explicit == 0)); then
  # Each git command is checked: a failed listing must never read as "no change".
  # --no-renames lists both ends of a move, so moving a file into an ignored
  # directory still shows the path it left.
  if ! base="$(git merge-base "$BASE_REF" HEAD 2>/dev/null)"; then
    reason="cannot find a merge base with $BASE_REF"
  elif ! tracked="$(git diff --name-only --no-renames "$base" 2>/dev/null)" ||
    ! untracked="$(git ls-files --others --exclude-standard 2>/dev/null)"; then
    reason="git could not list the changed files"
  else
    mapfile -t files < <(printf '%s\n%s\n' "$tracked" "$untracked" | sed '/^$/d' | sort -u)
  fi
fi

considered=0
for f in "${files[@]}"; do
  [[ -n "$f" ]] || continue
  considered=$((considered + 1))
  if [[ "$f" =~ $IGNORE ]]; then
    continue
  fi
  reason="${reason:-$f is checked by CI}"
done

if [[ -n "$reason" ]]; then
  verdict=all
  detail="$reason"
else
  verdict=none
  detail="$considered changed path(s), all under .beads/"
fi

say "verdict: $verdict"
say "reason: $detail"
if [[ "$verdict" == all ]]; then
  for c in "${CHECKS[@]}"; do say "check: ${c%%|*}"; done
fi

[[ "$mode" == print ]] && exit 0

git_common="$(git rev-parse --git-common-dir)"
state_dir="$git_common/check-changed"
log_file="$git_common/check-changed.log"
branch="$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo detached)"

record() { # verdict exit detail
  printf '%s\t%s\t%s\t%s\t%s\n' "$(date -u +%FT%TZ)" "$branch" "$1" "$2" "$3" >>"$log_file" 2>/dev/null || true
}

if [[ "$verdict" == none ]]; then
  record none 0 "$detail"
  exit 0
fi

# Key the pass on the exact working tree (tracked, staged and untracked files),
# the base it was decided against and this script.
key=''
tmp_index="$(mktemp)"
if cp "$(git rev-parse --git-path index)" "$tmp_index" 2>/dev/null &&
  GIT_INDEX_FILE="$tmp_index" git add -A . >/dev/null 2>&1 &&
  tree="$(GIT_INDEX_FILE="$tmp_index" git write-tree 2>/dev/null)"; then
  key="$(printf '%s %s %s' "$tree" "$base" "$(git hash-object "$SELF")" | git hash-object --stdin)"
fi
rm -f "$tmp_index"

if [[ -n "$key" && -f "$state_dir/$key" ]]; then
  say "this exact tree already passed ($(cat "$state_dir/$key")); nothing to run"
  record cached 0 "$verdict: $detail"
  exit 0
fi

rc=0
for c in "${CHECKS[@]}"; do
  name="${c%%|*}"
  command="${c#*|}"
  # Each entry is a fixed command line from the list above.
  # shellcheck disable=SC2086
  if out="$($command 2>&1)"; then
    say "ok: $name"
  else
    rc=$?
    printf '%s\n' "$out"
    say "FAILED: $name (exit $rc)"
    break
  fi
done
record "$verdict" "$rc" "$detail"
((rc == 0)) || exit "$rc"
if [[ -n "$key" ]]; then
  mkdir -p "$state_dir"
  date -u +%FT%TZ >"$state_dir/$key"
fi
say "passed"
