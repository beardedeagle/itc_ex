#!/usr/bin/env bash
set -euo pipefail

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

if [[ ${GITHUB_EVENT_NAME:-} == pull_request && -z ${BASE_SHA:-} ]]; then
  echo 'Pull requests require a base commit for comparison.' >&2
  exit 1
fi

if [[ -n ${BASE_SHA:-} ]]; then
  if [[ ! $BASE_SHA =~ ^[0-9a-f]{40}$ ]] || [[ $(git rev-parse --verify "$BASE_SHA^{commit}") != "$BASE_SHA" ]]; then
    echo 'BASE_SHA must be the full SHA of an available commit.' >&2
    exit 1
  fi
  # Build only the library from the base. Both sides run the current harness.
  git archive "$BASE_SHA" -- lib | tar -x -C "$work"
  elixirc -o "$work/base" "$work/lib"
fi
elixirc -o "$work/candidate" lib

measure() {
  local variant=$1 round=$2 suite
  for suite in operations size_and_decode; do
    elixir -pa "$work/$variant" "bench/$suite.exs" --jsonl > "$work/$variant-$round-$suite.jsonl"
  done
}

if [[ -n ${BASE_SHA:-} ]]; then
  for round in 1 2 3; do
    if [[ $round == 2 ]]; then
      measure candidate "$round"
      measure base "$round"
    else
      measure base "$round"
      measure candidate "$round"
    fi
  done
else
  measure candidate 1
fi

commit=$(git rev-parse --verify HEAD)
changes=$(git status --porcelain -- lib bench)
case $(uname -s) in
  Darwin) cpu=$(sysctl -n machdep.cpu.brand_string) ;;
  Linux) cpu=$(awk -F ': ' '/^(model name|Hardware)[[:space:]]*:/ { print $2; exit }' /proc/cpuinfo) ;;
  *) cpu=$(uname -m) ;;
esac
elixir bench/summary.exs "$work" "$commit" "${changes:+dirty}" "${cpu:-$(uname -m)}"
if [[ -n ${GITHUB_STEP_SUMMARY:-} ]]; then
  cat _build/benchmarks/summary.md >> "$GITHUB_STEP_SUMMARY"
fi
