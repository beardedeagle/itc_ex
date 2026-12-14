#!/usr/bin/env bash
# Cache the original downloads and verify their checksums before each use.
set -euo pipefail
tool=${1:?expected a tool name}
shift
os=$(uname -s | tr '[:upper:]' '[:lower:]')
arch=$(uname -m)
if [[ $arch == aarch64 ]]; then arch=arm64; fi

lock=$(dirname "$0")/../tools.lock
entry=$(awk -v t="$tool" -v o="$os" -v a="$arch" '
  $1 == t && $2 == o && $3 == a {print $4, $5; found++}
  END {if (found != 1) exit 1}
' "$lock") || { echo "No unique pin for $tool on $os/$arch" >&2; exit 1; }
read -r hash asset <<< "$entry"
[[ $hash =~ ^[a-f0-9]{64}$ && $asset == */releases/download/* ]]

cache=${ITC_TOOL_CACHE:-_build/tools}
mkdir -p "$cache"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
archive=$cache/$hash
if [[ ! -f $archive ]]; then
  curl --proto '=https' --proto-redir '=https' -fsSL --retry 3 \
    "https://github.com/$asset" -o "$work/download"
  archive=$work/download
fi

if command -v sha256sum >/dev/null; then
  digest=$(sha256sum < "$archive")
else
  digest=$(shasum -a 256 < "$archive")
fi
if [[ ${digest%% *} != "$hash" ]]; then
  echo "Checksum mismatch for $tool on $os/$arch" >&2
  exit 1
fi
if [[ $archive == "$work/download" ]]; then
  mv "$archive" "$cache/$hash"
  archive=$cache/$hash
fi

case "$asset" in
  */shellcheck-*.tar.gz) tar -xOzf "$archive" shellcheck-v0.12.0/shellcheck > "$work/$tool" ;;
  *.tar.gz) tar -xOzf "$archive" "$tool" > "$work/$tool" ;;
  *) cp "$archive" "$work/$tool" ;;
esac
chmod 755 "$work/$tool"
if [[ ${1:-} == --install-bin ]]; then
  install -m 755 "$work/$tool" "${2:?expected a destination directory}/$tool"
else
  "$work/$tool" "$@"
fi
