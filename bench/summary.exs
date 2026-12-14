Code.require_file("comparison.exs", __DIR__)

[work, commit, dirty, cpu] = System.argv()
output = "_build/benchmarks"
base = System.get_env("BASE_SHA", "")
rounds = if base == "", do: 1, else: 3
suites = ["operations", "size_and_decode"]

read_runs = fn variant ->
  for round <- 1..rounds do
    for suite <- suites,
        line <- File.stream!(Path.join(work, "#{variant}-#{round}-#{suite}.jsonl")) do
      :json.decode(line)
    end
  end
end

candidate = read_runs.("candidate")
baseline = if base == "", do: [], else: read_runs.("base")
results = ITC.Bench.Comparison.compare(candidate, baseline)

otp_file =
  Path.join([to_string(:code.root_dir()), "releases", System.otp_release(), "OTP_VERSION"])

metadata = %{
  commit: commit,
  dirty: dirty == "dirty",
  base: if(base != "", do: base, else: :null),
  runs: rounds,
  elixir: System.version(),
  otp: String.trim(File.read!(otp_file)),
  architecture: to_string(:erlang.system_info(:system_architecture)),
  os: :os.type() |> elem(1) |> Atom.to_string(),
  kernel: :os.version() |> Tuple.to_list() |> Enum.join("."),
  cpu: cpu,
  schedulers: :erlang.system_info(:schedulers_online)
}

rows =
  for result <- results do
    delta = if result.change_percent, do: "#{result.change_percent}%", else: "N/A"
    absolute = result.change_us || "N/A"

    "| #{result.workload} | #{result.base_median || "N/A"} | #{result.median} | #{absolute} | #{delta} |"
  end

source = if dirty == "dirty", do: "`#{commit}` with local changes", else: "`#{commit}`"

description =
  if base == "" do
    "One run of #{source}."
  else
    "Each time is the median of three runs. A positive change means #{source} took longer than `#{base}`."
  end

summary = """
## Benchmark timings

#{description}

| Workload | Base (microseconds) | Candidate (microseconds) | Change (microseconds) | Change (%) |
| --- | ---: | ---: | ---: | ---: |
#{Enum.join(rows, "\n")}
"""

File.mkdir_p!(output)

for suite <- suites do
  File.cp!(Path.join(work, "candidate-1-#{suite}.jsonl"), Path.join(output, "#{suite}.jsonl"))
end

timings =
  for result <- results do
    row = Map.new(result, fn {k, v} -> {k, v || :null} end)

    [:json.encode(row), "\n"]
  end

File.write!(Path.join(output, "metadata.json"), :json.encode(metadata))
File.write!(Path.join(output, "timings.jsonl"), timings)
File.write!(Path.join(output, "summary.md"), summary)
IO.puts(summary)
