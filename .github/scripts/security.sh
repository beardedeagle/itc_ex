#!/usr/bin/env bash
set -euo pipefail
scripts=$(cd "$(dirname "$0")" && pwd)

case "$1" in
  gitleaks)
    if [[ $(git rev-parse --is-shallow-repository) != false ]]; then
      echo "Secret scanning requires a full checkout." >&2
      exit 1
    fi
    bash "$scripts/tool.sh" gitleaks git --redact --log-opts=--all .
    bash "$scripts/package.sh" scan
    ;;
  osv)
    work=$(mktemp -d)
    trap 'rm -rf "$work"' EXIT
    lock="$(pwd -P)/mix.lock"
    : > "$work/osv.toml"
    bash "$scripts/tool.sh" osv-scanner scan source --config "$work/osv.toml" \
      --format json --all-packages --lockfile="$lock" > "$work/report.json" || {
        cat "$work/report.json" >&2
        exit 1
      }
    # OSV can exit successfully without finding a manifest. Make sure it
    # checked every package in mix.lock and reported no vulnerabilities.
    mix run --no-start --no-compile -e '
      for {_, {:hex, name, version, _, _, _, "hexpm", _}} <- Mix.Dep.Lock.read(),
        do: IO.puts("#{name}@#{version}")
    ' > "$work/expected"
    jq -es --rawfile expected "$work/expected" --arg path "$lock" '
      length == 1 and (.[0].results |
        type == "array" and length == 1 and .[0].source.type == "lockfile" and
        .[0].source.path == $path and
        (.[0].packages | type == "array" and length > 0 and
          all(.[]; .package.ecosystem == "Hex" and
            ((has("vulnerabilities") | not) or .vulnerabilities == []) and
            ((has("groups") | not) or .groups == [])) and
          (map(.package.name + "@" + .package.version) | sort) ==
            ($expected | split("\n") | map(select(length > 0)) | sort)))
    ' "$work/report.json" >/dev/null || {
      echo "OSV report is incomplete or contains findings" >&2
      exit 1
    }
    echo "OSV checked every locked dependency."
    ;;
  *) exit 1 ;;
esac
