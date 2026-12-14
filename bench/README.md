# Measuring itc_ex

From the project root, run `just bench` with the runtime in `.tool-versions`.
This runs both suites and saves a report. To compare your changes with
your local `main` branch, set `BASE_SHA` when you run the benchmarks.

```sh
BASE_SHA="$(git rev-parse main)" just bench
```

Use the full SHA of a commit you have locally. `just bench` compiles each
version of `lib/` in its own temporary directory. It runs the scripts from
your checkout against both builds, so you can compare against a commit
that predates the benchmarks.

If you only need one suite, run `just deps` followed by
`just bench-operations` or `just bench-decode`.

## What the scripts measure

* `operations.exs` times the first event on a seed, then measures `fill`,
  `grow`, `event` and `join` at three tree depths. Each case warms up with
  100 calls, then reports the fastest of seven batches of 1,000 calls in
  microseconds per operation. Each loop keeps only the last result.
* `size_and_decode.exs` compares the size of the two encodings and tracks
  how the trees grow as you fork and join the same two participants. For
  oversized ETF counters it reports the fastest of seven rejections. For
  compact stamps it puts a large counter at the root or at a leaf, then
  reports the fastest of five decodes with a limit high enough to accept
  the stamp. It times one rejection with the default limit.

## Comparing results

On a pull request, CI compares the proposed merge with the base commit.
It runs each suite three times per build, starting a fresh VM each time
and alternating which build goes first. The table shows the median time
in microseconds. A positive change means the operation took longer. If
the base time rounds to zero, there's no percentage to compare.

Pushes to `main`, scheduled runs, manual runs and release checks measure
the checked-out version once. A plain `just bench` does the same locally.

Hardware and scheduling affect the fastest sample. You can't use it to
predict sustained throughput or tail latency. CI fails if an operation
returns the wrong result. It records the timings without setting a time
limit on individual operations.

## Reading the report

Open `_build/benchmarks/summary.md` or download the `benchmarks` artifact
from the Performance workflow. The same directory contains the raw results.

* `metadata.json` records the commit, local source changes, base SHA,
  run count, runtime versions, OS, CPU, architecture and scheduler count.
* `timings.jsonl` contains all timing samples, medians and changes.
  Missing comparisons and undefined percentages use JSON `null`.
* `operations.jsonl` and `size_and_decode.jsonl` contain the first
  candidate run, including size measurements and node counts.

After `just build` you can also get the raw results from either script.

```sh
mix run --no-compile bench/operations.exs --jsonl
mix run --no-compile bench/size_and_decode.exs --jsonl
```

Each line contains a `label` and a `values` array in the order named by the
label. For example, `{"label":"event nodes","values":[63]}` sets the node
count for the operation rows that follow.
