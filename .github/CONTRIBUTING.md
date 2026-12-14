# Contributing to itc_ex

Please read the [ownership rules](../README.md#ownership-rules) and the
[Code of Conduct](CODE_OF_CONDUCT.md) before contributing. Report security
issues [privately](SECURITY.md). If you're having trouble accessing the
docs or using the tools, see [Accessibility](ACCESSIBILITY.md).

## Run the checks

You'll need a full Git checkout, mise, Just 1.57.0 and Lefthook 2.2.2.
Install Hex and Rebar for the runtime in `.tool-versions` if you haven't
already. The checks also use Bash, curl, tar, shasum, jq, Python 3, Node.js
24 with npm and Chrome or Chromium. Set `CHROME_BIN` if the browser isn't
on your `PATH` or in the usual macOS location.

If you need the versions of Just and Lefthook listed above, set `bin` to
the absolute path of an empty directory on your `PATH`. Run
`bash .github/scripts/tool.sh just --install-bin "$bin"` and
`bash .github/scripts/tool.sh lefthook --install-bin "$bin"`.
Make sure the shell you run Git from can find both commands.

From the project root, run the following commands.

```sh
mise install
mise exec -- just setup
mise exec -- just quality
```

`just setup` fetches the dependencies in `mix.lock` and installs Lefthook
in this checkout. If you only need the dependencies, run `just deps`.
The first time you run `just quality`, it downloads the tools for your
platform (macOS or Linux on arm64 or x86_64) and checks their SHA-256
digests against `.github/tools.lock`. The Justfile pins the version of
the Markdown linter that npm runs.

Keep the automation in the [Justfile](../Justfile) so Lefthook and GitHub
Actions run the same commands. With mise active, run `just --list` to see
the available recipes.

* `just pre-commit` checks formatting, Credo, Markdown and workflows.
  Use `just fmt` to apply formatting.
* `just ci-elixir` runs the build, dependency checks, Credo, formatting,
  ExDoc, Dialyzer, tests, ETF vectors and extracted package checks.
* `just quality` runs the same checks as the pre-push hook. It calls
  `just ci-elixir`, `just docs-check`, `just security`,
  `just workflow-security`, `just test-bench` and `just bench`.
  You'll need network access to check advisories and external links.

If a property fails, use the seed in the test output to reproduce it
with `mix test --seed 12345`. Run `just coverage` for a coverage report.

CI also checks the [runtime matrix](../README.md#testing), compares ETF
bytes across runtimes, scans for secrets and dependency advisories, and
compiles the extracted Hex package without development dependencies.

## Guide diagrams

Put each diagram in a fenced `mermaid` block next to the example it
explains. Include `accTitle` and `accDescr`. Someone reading the Markdown
without JavaScript should be able to follow the example without seeing
the diagram. Run `just check-diagrams` to render the guides in a headless
browser. Check both themes and try narrowing the window.

The first time you run `just docs` it downloads Mermaid and its license
to `_build/`. Each build checks their SHA-256 digests against `mix.exs`.
Once you have those files and the dependencies, you can build and read
the HTML docs offline.

## What to include in a change

* If you're fixing a bug, include the smallest example that reproduces it
  and a regression test.
* If you change a clock operation, link to its definition in the
  [ITC paper](https://gsd.di.uminho.pt/members/cbm/ps/itc2008.pdf).
  Keep `test/support/itc_spec.ex` independent of the library code.
* For wire format changes, check the exact bytes and test malformed input.
  Test values just below and at each limit. If more than one check can
  fail, explain any change to which error the caller gets first.
* For performance changes, include [before and after measurements][bench]
  on the same runtime and hardware. Include regressions as well as gains.
* Document public behavior in the module. Update the README and changelog
  if the change affects callers.

Keep each pull request focused. Explain why you made the change and how
you tested it. For a decoder fix, for example, include the bytes that
failed, the result you expected and the command to run the regression test.

[bench]: ../bench/README.md

## Submitting a pull request

Branch from `main` and use short commit subjects such as
`fix: reject malformed padding`. Include relevant changes under
[Unreleased](../CHANGELOG.md#unreleased). By submitting a contribution,
you agree to license it under the project's [Apache 2.0 license](../LICENSE).
