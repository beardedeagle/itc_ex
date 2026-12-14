#!/usr/bin/env bash
set -euo pipefail

fail() {
  echo "release: $*" >&2
  exit 1
}

[[ ${TAG:-} =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail 'Set TAG to a stable vX.Y.Z tag'
version=${TAG#v}
package="itc_ex-$version.tar"
bundle="$package.sigstore.json"
assets=("$package" "$bundle" sbom.cdx.json sbom.spdx.json)
repo=beardedeagle/itc_ex
workflow="$repo/.github/workflows/release.yml@refs/heads/main"
tool="$PWD/.github/scripts/tool.sh"

check_tag() {
  local head tagged
  head=$(git rev-parse --verify HEAD)
  tagged=$(git rev-parse --verify "refs/tags/$TAG^{commit}")
  [[ $head == "$tagged" && $head == "${GITHUB_SHA:-$head}" ]] || fail 'Tag does not match the checked-out commit'
  [[ ${GITHUB_REF:-$(git symbolic-ref HEAD)} == refs/heads/main ]] || fail 'Release from main only'
}

check_dispatch() {
  [[ ${GITHUB_ACTIONS:-} == true && ${GITHUB_EVENT_NAME:-} == workflow_dispatch &&
     ${GITHUB_WORKFLOW_REF:-} == "$workflow" && -n ${GITHUB_SHA:-} ]] || fail 'Use the manual release workflow on main'

  # Referencing a missing GitHub environment would create it without protections.
  gh api "repos/$repo/environments/release-signing" |
    jq -e 'any(.protection_rules[];
      .type == "required_reviewers" and (.reviewers | type == "array") and
      any(.reviewers[]; (.type == "User" or .type == "Team") and
        (.reviewer.id | type == "number" and . > 0)))
    ' >/dev/null || fail 'The release-signing environment needs a required reviewer'
}

check_package() {
  local metadata
  [[ -f $package && -s $package && ! -L $package ]] || fail "Expected $package"
  metadata=$(tar -xOf "$package" metadata.config)
  grep -Fxq '{<<"name">>,<<"itc_ex">>}.' <<< "$metadata" || fail 'Unexpected Hex package'
  grep -Fxq "{<<\"version\">>,<<\"$version\">>}." <<< "$metadata" || fail 'Package version does not match tag'
}

check_inventories() {
  local digest
  digest=$(shasum -a 256 "$package")
  jq -e --arg v "$version" '.metadata.component | .name == "itc_ex" and .version == $v' sbom.cdx.json >/dev/null
  jq -e --arg v "$version" --arg sha "${digest%% *}" '
    any(.packages[]; .name == "itc_ex" and .versionInfo == $v and
      any(.checksums[]; .algorithm == "SHA256" and .checksumValue == $sha))
  ' sbom.spdx.json >/dev/null
}

checksums() {
  local file
  for file in "${assets[@]}"; do
    [[ -f $file && -s $file && ! -L $file ]] || fail "Expected regular file $file"
  done
  shasum -a 256 "${assets[@]}"
}

verify_signature() {
  bash "$tool" cosign verify-blob --bundle "$bundle" \
    --certificate-identity "https://github.com/$workflow" \
    --certificate-oidc-issuer https://token.actions.githubusercontent.com "$package"
}

case ${1:-} in
  release-check)
    check_tag
    if [[ ${GITHUB_ACTIONS:-} == true ]]; then check_dispatch; fi
    exit 0
    ;;
  release-sign|release-draft)
    check_tag
    check_dispatch
    ;;
  sbom|checksums|verify-release) ;;
  *) fail 'Unknown release operation' ;;
esac

if [[ $1 == verify-release || $1 == release-draft ]]; then
  commit=$(git rev-parse --verify "refs/tags/$TAG^{commit}")
fi
cd -- "${RELEASE_DIR:-.}"
case $1 in
  sbom)
    check_package
    # Hex stores the shipped files one archive deeper, in contents.tar.gz.
    SYFT_CHECK_FOR_APP_UPDATE=false SYFT_PACKAGE_NESTED_ARCHIVE_MAX_DEPTH=1 \
      bash "$tool" syft scan "file:$package" \
      --source-name itc_ex --source-version "$version" \
      -o cyclonedx-json=sbom.cdx.json -o spdx-json=sbom.spdx.json
    check_inventories
    ;;
  release-sign)
    check_package
    check_inventories
    bash "$tool" cosign sign-blob --yes --bundle "$bundle" "$package"
    verify_signature
    ;;
  checksums)
    manifest=$(checksums)
    [[ ! -L SHA256SUMS ]] || fail 'Refusing to overwrite a symlink'
    printf '%s\n' "$manifest" > SHA256SUMS
    ;;
  verify-release|release-draft)
    # Build the list in the expected order. Letting the downloaded manifest
    # choose the paths could skip a file or read one outside the release.
    [[ -f SHA256SUMS && ! -L SHA256SUMS ]] || fail 'Expected a regular SHA256SUMS file'
    checksums | cmp - SHA256SUMS
    gh attestation verify SHA256SUMS --repo "$repo" --source-digest "$commit" \
      --source-ref refs/heads/main --cert-identity "https://github.com/$workflow"
    verify_signature
    check_package
    check_inventories
    if [[ $1 == release-draft ]]; then
      gh release create "$TAG" --repo "$repo" --draft --verify-tag --title "$TAG" \
        --generate-notes "${assets[@]}" SHA256SUMS
    fi
    ;;
esac
