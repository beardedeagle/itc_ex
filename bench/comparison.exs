defmodule ITC.Bench.Comparison do
  @moduledoc """
  Compares runs of the operations and wire-format benchmarks by workload.
  """

  @doc """
  Returns the samples and the change in median time for each workload.
  Results follow the order of the candidate run.

  Pass the decoded JSON rows from both scripts for each run. Pass an empty
  list for `base` if you only ran the candidate. A zero baseline gives no
  percentage change.

  Raises `ArgumentError` for invalid samples or mismatched workloads.
  """
  @spec compare([[map()]], [[map()]]) :: [map()]
  def compare(candidate, base) do
    count = length(candidate)

    unless count in [1, 3] and length(base) in [0, count] do
      raise ArgumentError, "expected one or three matched runs"
    end

    runs = Enum.map(candidate ++ base, &measurements/1)
    keys = names(hd(runs))

    unless keys != [] and Enum.all?(runs, &(names(&1) == keys)) do
      raise ArgumentError, "benchmark workloads differ between runs"
    end

    Enum.zip_with(runs, fn [{workload, _} | _] = samples ->
      {current, baseline} = samples |> Enum.map(&elem(&1, 1)) |> Enum.split(count)
      value = median(current)
      prior = median(baseline)

      %{
        workload: workload,
        candidate: current,
        base: baseline,
        median: value,
        base_median: prior,
        change_us: if(prior, do: difference(value - prior)),
        change_percent: if(prior && prior > 0, do: Float.round((value - prior) / prior * 100, 2))
      }
    end)
  end

  defp names(run), do: Enum.map(run, &elem(&1, 0))

  defp difference(us) when is_float(us), do: Float.round(us, 3)
  defp difference(us), do: us

  defp median([]), do: nil
  defp median([one]), do: one
  defp median(three), do: Enum.at(Enum.sort(three), 1)

  defp measurements(rows) do
    {groups, _} = Enum.map_reduce(rows, "", &measure/2)
    List.flatten(groups)
  end

  defp measure(%{"label" => "event nodes", "values" => [n]}, _) do
    {[], " (#{n} nodes)"}
  end

  defp measure(%{"label" => "operation," <> _, "values" => [op, time]}, nodes) do
    {[sample(op <> nodes, time)], nodes}
  end

  defp measure(%{"label" => "default ETF rejection:" <> _, "values" => [d, bits, _, time]}, nodes) do
    {[sample("ETF reject (depth #{d}, #{bits} bits)", time)], nodes}
  end

  defp measure(%{"label" => "compact:" <> _, "values" => [shape, d, bits, _, ok, error]}, nodes) do
    name = "compact #{shape} (depth #{d}, #{bits} bits)"
    {[sample(name <> " accept", ok), sample(name <> " reject", error)], nodes}
  end

  defp measure(%{"label" => "sample encoding size:" <> _}, nodes), do: {[], nodes}
  defp measure(%{"label" => "churn:" <> _}, nodes), do: {[], nodes}
  defp measure(_, _), do: raise(ArgumentError, "unknown benchmark row")

  defp sample(name, time) when is_number(time) and time >= 0, do: {name, time}
  defp sample(name, _), do: raise(ArgumentError, "invalid timing for #{name}")
end
