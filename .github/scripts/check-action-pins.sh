#!/usr/bin/env bash
set -euo pipefail
shopt -s nullglob
files=(.github/workflows/*.{yml,yaml})
(( ${#files[@]} > 0 ))
if [[ -d .github/actions ]]; then
  while IFS= read -r -d '' action; do
    files+=("$action")
  done < <(find .github/actions -type f \( -name action.yml -o -name action.yaml \) -print0)
fi

# Parse YAML so quoting or inline steps cannot hide a mutable reference.
bash "$(dirname "$0")/tool.sh" yq -o=json '.' "${files[@]}" |
  jq -es --argjson count "${#files[@]}" '
    length == $count and all(.[]; type == "object") and
    ([.. | objects | select(has("uses")) | .uses] |
      all(type == "string" and
        (startswith("./") or test("^[^@[:space:]]+@[0-9a-f]{40}$"))))
  ' >/dev/null || {
    echo "Expected valid YAML and full commit SHAs for external actions" >&2
    exit 1
  }
