defmodule ITC.Bench.Report do
  @moduledoc """
  Formats benchmark results after the timed loop has finished.
  """

  @doc """
  Writes the label and result to standard output and returns `:ok`.

  With `--jsonl`, each line contains a label and an ordered array of values.
  """
  @spec write(String.t(), number() | tuple()) :: :ok
  def write(label, result) do
    if "--jsonl" in System.argv() do
      values = if is_tuple(result), do: Tuple.to_list(result), else: [result]
      IO.puts(:json.encode(%{label: label, values: values}))
    else
      IO.puts([label, ": ", inspect(result)])
    end
  end
end
