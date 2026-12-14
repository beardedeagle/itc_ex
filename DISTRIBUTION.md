# Verifying an itc_ex release

Before you unpack the Hex archive, verify the files attached to the
[GitHub release](https://github.com/beardedeagle/itc_ex/releases).
Publishing to Hex is a separate step.

## Release files

| File | Purpose |
| --- | --- |
| `itc_ex-X.Y.Z.tar` | The Hex package tested by CI |
| `itc_ex-X.Y.Z.tar.sigstore.json` | Sigstore signature bundle for that package |
| `sbom.cdx.json` | CycloneDX software inventory |
| `sbom.spdx.json` | SPDX software inventory with the package digest |
| `SHA256SUMS` | SHA-256 digests for the four files above |

GitHub records which workflow and commit produced all five files, including
`SHA256SUMS`. Both inventories cover the contents of the archive. We don't
ship the development or test dependencies.

## Verify from a trusted checkout

You'll need Just, an authenticated GitHub CLI and a local copy of the tag
you trust. Replace `v0.1.0` with the tag you're verifying.

```bash
set -euo pipefail
export TAG=v0.1.0
RELEASE_DIR=$(mktemp -d)
export RELEASE_DIR
gh release download "$TAG" --repo beardedeagle/itc_ex --dir "$RELEASE_DIR"
just verify-release
```

`just verify-release` checks that you downloaded all five files and that
their checksums match. It verifies that the release workflow produced
`SHA256SUMS` from the tagged commit and signed the package. It also checks
the package name and version inside the archive and both inventories.

If a check fails, don't unpack the archive. Double-check the tag and make
sure you've downloaded all the files. If they still don't match, please
[report it privately][security].

## Verify independently

If you'd prefer to verify the checksums and signature yourself, you can
use the GitHub CLI, Cosign and `shasum`. Run these commands from the same
checkout with `TAG` and `RELEASE_DIR` set as above.

```bash
set -euo pipefail
repo=beardedeagle/itc_ex
identity="https://github.com/$repo/.github/workflows/release.yml@refs/heads/main"
commit=$(git rev-parse --verify "refs/tags/$TAG^{commit}")
package="itc_ex-${TAG#v}.tar"

cd "$RELEASE_DIR"
gh attestation verify SHA256SUMS --repo "$repo" \
  --cert-identity "$identity" --source-ref refs/heads/main \
  --source-digest "$commit"

shasum -a 256 "$package" "$package.sigstore.json" \
  sbom.cdx.json sbom.spdx.json | cmp - SHA256SUMS

cosign verify-blob --bundle "$package.sigstore.json" \
  --certificate-identity "$identity" \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com \
  "$package"
```

If someone replaced both the archive and `SHA256SUMS`, the checksums could
still match. That's why we use `gh attestation verify` to check who produced
`SHA256SUMS` and which commit they built from before comparing the checksums.
Cosign checks the signature on the archive itself.

[security]: https://github.com/beardedeagle/itc_ex/security/policy
