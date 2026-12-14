#!/usr/bin/env bash
set -euo pipefail

# Use an empty directory for each check. Stale build output can conceal a
# missing file in an otherwise valid archive.
shopt -s nullglob
archives=(itc_ex-*.tar)
if (( ${#archives[@]} != 1 )); then
  echo "Expected only the verified itc_ex archive in the project root" >&2
  exit 1
fi
package=$(mktemp -d)
trap 'rm -rf "$package"' EXIT
tar -xOf "${archives[0]}" contents.tar.gz | tar -xz -C "$package"

case "$1" in
  compile)
    unset MIX_BUILD_PATH MIX_BUILD_ROOT MIX_DEPS_PATH
    PACKAGE_DIR="$package" just build-prod
    ;;
  scan) bash .github/scripts/tool.sh gitleaks dir --redact "$package" ;;
  *) exit 1 ;;
esac
