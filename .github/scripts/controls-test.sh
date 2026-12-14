#!/usr/bin/env bash
# Check that CI rejects bad input without running a network scan or using credentials.
set -euo pipefail
scripts="$PWD/.github/scripts"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export ITC_TOOL_CACHE=${ITC_TOOL_CACHE:-$PWD/_build/tools}
cd "$work"

reject() {
  local reason=$1
  shift
  if "$@" > log 2>&1; then
    echo "Unexpectedly accepted $reason" >&2
    exit 1
  fi
}

mkdir -p .github/workflows .github/actions/setup
echo 'jobs: {verify: {steps: [{uses: "./.github/actions/setup"}]}}' > .github/workflows/test.yml
echo 'runs: {steps: [{uses: "owner/action@0123456789012345678901234567890123456789"}]}' > .github/actions/setup/action.yml
bash "$scripts/check-action-pins.sh"
echo 'runs: {steps: [{uses: "owner/action@v4"}]}' > .github/actions/setup/action.yml
reject 'mutable composite step' bash "$scripts/check-action-pins.sh"
echo 'runs: {steps: []}' > .github/actions/setup/action.yml
echo 'jobs: {verify: {uses: "owner/repo/.github/workflows/test.yml@main"}}' > .github/workflows/test.yml
reject 'mutable reusable workflow' bash "$scripts/check-action-pins.sh"

for i in {1..12}; do
  mkdir "etf-$i"
  printf '%s\n' {1..594} > "etf-$i/vectors.hex"
done
bash "$scripts/compare-etf.sh"
printf x >> etf-9/vectors.hex
reject 'different ETF bytes' bash "$scripts/compare-etf.sh"
mv etf-9 missing
reject 'missing runtime' bash "$scripts/compare-etf.sh"
mv missing etf-9
for file in etf-*/vectors.hex; do printf '1\n' > "$file"; done
reject 'truncated ETF corpus' bash "$scripts/compare-etf.sh"

mkdir doc
echo '<html lang="en"><main data-type="extras"><h1>Guide</h1></main></html>' > doc/test.html
python3 "$scripts/check-docs.py"
for invalid in '<a href="test.html#missing">Example</a>' '<img src="clock.png">' \
               '<h3>Skip</h3>' '<a href="test.html"></a>' '<table><tr><td>1</td></tr></table>'; do
  echo "<html lang=\"en\"><main data-type=\"extras\"><h1>Page</h1>$invalid</main></html>" > doc/page.html
  reject "$invalid" python3 "$scripts/check-docs.py"
done

mkdir -p deps/demo
cat > mix.exs <<'EOF'
defmodule Fixture.MixProject do
  use Mix.Project
  def project do
    [app: :fixture, version: "0.1.0", deps: [{:demo, "~> 1.0", only: :dev}]]
  end
end
EOF
echo '%{demo: {:hex, :demo, "1.0.0", "digest", [], [], "hexpm", "checksum"}}' > mix.lock

# Neither inventory can find demo by reading the outer Hex metadata alone.
mkdir dist
printf '%s\n' '{<<"name">>,<<"itc_ex">>}.' '{<<"version">>,<<"1.2.3">>}.' > metadata.config
COPYFILE_DISABLE=1 tar -czf contents.tar.gz mix.lock
COPYFILE_DISABLE=1 tar -cf dist/itc_ex-1.2.3.tar metadata.config contents.tar.gz
TAG=v1.2.3 RELEASE_DIR="$work/dist" just --justfile "$scripts/../../Justfile" sbom
jq -e 'any(.components[]?; .name == "demo" and .version == "1.0.0") or
  error("CycloneDX inventory missed demo in contents.tar.gz")' dist/sbom.cdx.json >/dev/null
jq -e 'any(.packages[]; .name == "demo" and .versionInfo == "1.0.0") or
  error("SPDX inventory missed demo in contents.tar.gz")' dist/sbom.spdx.json >/dev/null

echo '{<<"name">>,<<"demo">>}.
{<<"version">>,<<"1.0.0">>}.
{<<"licenses">>,[<<"MIT">>]}.' > deps/demo/hex_metadata.config
audit=(mix run --no-start --no-compile --no-deps-check "$scripts/../../scripts/check_deps.exs")
"${audit[@]}"
cp mix.exs original
sed 's/only: :dev/only: :prod/' original > mix.exs
reject 'production dependency' "${audit[@]}"
sed 's/only: :dev/only: :dev, path: "local"/' original > mix.exs
reject 'path overriding a locked Hex package' "${audit[@]}"
mv original mix.exs
mv deps/demo/hex_metadata.config original
sed 's/MIT/Unknown/' original > deps/demo/hex_metadata.config
reject 'unapproved license' "${audit[@]}"
mv original deps/demo/hex_metadata.config
sed 's/hexpm/other/' mix.lock > other.lock
mv other.lock mix.lock
reject 'unapproved registry' "${audit[@]}"
echo '%{}' > mix.lock
reject 'dependency without a lock entry' "${audit[@]}"

cp "$scripts/security.sh" .
cat > tool.sh <<'EOF'
[[ $1 == osv-scanner ]] || exit 1
cat report.json
exit "${SCANNER_STATUS:-0}"
EOF
printf '%s\n' '#!/usr/bin/env bash' 'echo demo@1.0.0' > mix
chmod +x mix
export PATH="$work:$PATH"
jq -n --arg path "$(pwd -P)/mix.lock" '
  {results: [{source: {path: $path, type: "lockfile"},
    packages: [{package: {name: "demo", version: "1.0.0", ecosystem: "Hex"}}]}]}
' > clean.json
cp clean.json report.json
bash security.sh osv
SCANNER_STATUS=1 reject 'scanner failure' bash security.sh osv
for filter in '.results = []' '.results[0].packages = []' '.results[0].source.path = "other"' \
              '.results[0].packages[0].package.version = "1.0.1"' \
              '.results[0].packages[0].vulnerabilities = false' \
              '.results[0].packages[0].vulnerabilities = [{id:"example"}]'; do
  jq "$filter" clean.json > report.json
  reject "$filter" bash security.sh osv
done
echo '{' > report.json
reject 'malformed scanner output' bash security.sh osv
echo 'Workflow control tests passed.'
