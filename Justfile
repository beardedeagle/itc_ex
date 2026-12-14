set shell := ["bash", "-euo", "pipefail", "-c"]

default:
    @just --list

# Fetch dependencies and install the Git hooks for this checkout.
setup: deps
    test "$(lefthook version)" = "2.2.2"
    lefthook install

resolve-runtime:
    @bash .github/scripts/runtime.sh resolve

check-toolchain:
    test "$(just --version)" = "just 1.57.0"
    bash .github/scripts/runtime.sh check

deps: check-toolchain
    mix deps.get --check-locked

fmt:
    mix format

fmt-check:
    mix format --check-formatted

credo:
    mix credo --strict

build:
    mix compile --force --warnings-as-errors

dialyzer:
    mix dialyzer

test:
    mix test --warnings-as-errors {{ if env("ITC_COVERAGE", "") == "true" { "--cover" } else { "" } }}

coverage:
    ITC_COVERAGE=true just test

test-properties:
    mix test test/itc_property_test.exs --warnings-as-errors

test-interop: build
    mix run --no-compile scripts/check_etf.exs > _build/vectors.hex

compare-interop:
    bash .github/scripts/compare-etf.sh

docs:
    mix docs --warnings-as-errors

lint-md:
    npx --yes markdownlint-cli2@0.23.3 '*.md' 'bench/*.md' 'guides/**/*.md' '.github/**/*.md'

check-links: docs
    python3 .github/scripts/check-docs.py

check-diagrams: docs
    python3 .github/scripts/check-diagrams.py

docs-check: deps lint-md check-links check-diagrams

audit:
    mix hex.audit
    mix deps.unlock --check-unused
    mix run --no-start --no-compile scripts/check_deps.exs

package:
    mix hex.build

verify-package: package
    mix run --no-start --no-compile scripts/check_package.exs

build-prod:
    cd "${PACKAGE_DIR:-.}" && MIX_ENV=prod mix compile --force --warnings-as-errors

test-package: verify-package
    bash .github/scripts/package.sh compile

gitleaks: verify-package
    bash .github/scripts/security.sh gitleaks

osv:
    bash .github/scripts/security.sh osv

security: deps audit osv gitleaks

actionlint:
    #!/usr/bin/env bash
    set -euo pipefail
    bin=$(mktemp -d)
    trap 'rm -rf "$bin"' EXIT
    bash .github/scripts/tool.sh shellcheck --install-bin "$bin"
    PATH="$bin:$PATH" bash .github/scripts/tool.sh actionlint .github/workflows/*.yml

shellcheck:
    bash .github/scripts/tool.sh shellcheck .github/scripts/*.sh bench/*.sh

zizmor:
    bash .github/scripts/tool.sh zizmor --offline --no-progress .github/workflows .github/actions

check-action-pins:
    bash .github/scripts/check-action-pins.sh

workflow-security: check-action-pins actionlint shellcheck zizmor test-controls

test-controls: test-release
    bash .github/scripts/controls-test.sh

bench: check-toolchain
    bash bench/run.sh

bench-operations: build
    mix run --no-compile bench/operations.exs

bench-decode: build
    mix run --no-compile bench/size_and_decode.exs

test-bench:
    elixir bench/comparison_test.exs

release-check:
    bash .github/scripts/release.sh release-check

sbom:
    bash .github/scripts/release.sh sbom

release-sign:
    bash .github/scripts/release.sh release-sign

checksums:
    bash .github/scripts/release.sh checksums

verify-release:
    bash .github/scripts/release.sh verify-release

release-draft:
    bash .github/scripts/release.sh release-draft

test-release:
    bash .github/scripts/release-test.sh

pre-commit: deps fmt-check credo lint-md workflow-security

check: deps audit fmt-check build credo docs dialyzer

ci-elixir: check test test-interop test-package

quality: ci-elixir docs-check security workflow-security test-bench bench
