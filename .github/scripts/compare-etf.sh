#!/usr/bin/env bash
set -euo pipefail
shopt -s nullglob
vectors=(etf-*/vectors.hex)
if (( ${#vectors[@]} != 12 )) || [[ $(wc -l < "${vectors[0]}") -ne 594 ]]; then
  echo "Expected 594 ETF vectors from each of the 12 runtime pairs" >&2
  exit 1
fi
for file in "${vectors[@]:1}"; do
  cmp "${vectors[0]}" "$file"
done
