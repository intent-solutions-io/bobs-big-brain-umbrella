#!/usr/bin/env bash
# Shellcheck every shell script in the repository: tracked files and new files
# not yet added, so a file added later cannot skip its first lint. Run by the
# affectest full suite (.affectest.json); the shellcheck workflow lints the
# tracked set in CI.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
files=()
while IFS= read -r f; do
  [[ -f "$f" ]] && head -1 "$f" 2>/dev/null | grep -qE '^#!.*(bash|sh)\b' && files+=("$f")
done < <(git ls-files --cached --others --exclude-standard | sort -u)
((${#files[@]} == 0)) || shellcheck --severity=warning "${files[@]}"
