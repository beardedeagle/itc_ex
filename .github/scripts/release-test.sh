#!/usr/bin/env bash
# Test the release checks locally without changing Git refs or contacting GitHub.
set -euo pipefail

script="$PWD/.github/scripts/release.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
mkdir -p bin .github/scripts dist
export PATH="$work/bin:$PATH" RELEASE_DIR=dist TAG=v1.2.3
export GITHUB_ACTIONS=true GITHUB_EVENT_NAME=workflow_dispatch
export GITHUB_REF=refs/heads/main GITHUB_SHA=0123456789012345678901234567890123456789
export GITHUB_WORKFLOW_REF=beardedeagle/itc_ex/.github/workflows/release.yml@refs/heads/main
unset GH_TOKEN GITHUB_TOKEN

cat > bin/git <<'EOF'
#!/usr/bin/env bash
case $* in
  "rev-parse --verify HEAD"|"rev-parse --verify refs/tags/v1.2.3^{commit}"|"rev-parse --verify refs/tags/v1.2.3-rc1^{commit}")
    echo 0123456789012345678901234567890123456789 ;;
  *) exit 1 ;;
esac
EOF
cat > bin/gh <<'EOF'
#!/usr/bin/env bash
case $1 in
  api) cat environment.json ;;
  attestation) exit "${ATTESTATION_STATUS:-0}" ;;
  *) exit 1 ;;
esac
EOF
chmod +x bin/git bin/gh
cat > .github/scripts/tool.sh <<'EOF'
[[ $1 == cosign && $2 == verify-blob ]] || exit 1
exit "${SIGNATURE_STATUS:-0}"
EOF

reject() {
  if bash "$script" "$1" > log 2>&1; then
    echo "Unexpectedly accepted: $2" >&2
    exit 1
  fi
}

reject release-check 'missing environment'
echo '{"protection_rules":[{"type":"required_reviewers","reviewers":[]}]}' > environment.json
reject release-check 'empty reviewer policy'
echo '{"protection_rules":[{"type":"required_reviewers","reviewers":[{"type":"User"}]}]}' > environment.json
reject release-check 'missing reviewer identity'
echo '{"protection_rules":[{"type":"required_reviewers","reviewers":[{"type":"User","reviewer":{"id":1}}]}]}' > environment.json
bash "$script" release-check
TAG='v1.2.3^{}' reject release-check 'malformed tag'
TAG=v1.2.3-rc1 reject release-check 'existing prerelease tag'
TAG=v9.9.9 reject release-check 'absent tag'
GITHUB_SHA=deadbeef reject release-check 'wrong commit'
GITHUB_REF=refs/heads/feature reject release-check 'wrong branch'
GITHUB_EVENT_NAME=push reject release-check 'automatic trigger'

archive=itc_ex-1.2.3.tar
make_archive() {
  local digest
  printf '%s\n' '{<<"name">>,<<"itc_ex">>}.' "{<<\"version\">>,<<\"$1\">>}." > metadata.config
  COPYFILE_DISABLE=1 tar -cf "dist/$archive" metadata.config
  digest=$(shasum -a 256 "dist/$archive")
  printf '{"packages":[{"name":"itc_ex","versionInfo":"1.2.3","checksums":[{"algorithm":"SHA256","checksumValue":"%s"}]}]}\n' \
    "${digest%% *}" > dist/sbom.spdx.json
}

make_archive 1.2.3
echo 'bundle' > "dist/$archive.sigstore.json"
echo '{"metadata":{"component":{"name":"itc_ex","version":"1.2.3"}}}' > dist/sbom.cdx.json
bash "$script" checksums
bash "$script" verify-release
ATTESTATION_STATUS=1 reject verify-release 'untrusted provenance'
SIGNATURE_STATUS=1 reject verify-release 'invalid signature'
mv dist/SHA256SUMS original
ln -s ../original dist/SHA256SUMS
reject checksums 'symlink at manifest path'
reject verify-release 'manifest symlink'
sed '1d' dist/SHA256SUMS > incomplete
mv incomplete dist/SHA256SUMS
reject verify-release 'package omitted from manifest'
bash "$script" checksums
echo changed >> "dist/$archive"
reject verify-release 'altered package'
bash "$script" checksums
reject verify-release 'inventory digest differs from package'
make_archive 1.2.4
bash "$script" checksums
reject verify-release 'renamed package with inconsistent internal version'
echo 'Release policy tests passed.'
