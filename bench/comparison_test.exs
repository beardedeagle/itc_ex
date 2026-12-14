ExUnit.start()
Code.require_file("comparison.exs", __DIR__)

defmodule ITC.Bench.ComparisonTest do
  use ExUnit.Case, async: true

  alias ITC.Bench.Comparison

  defp run(nodes, time) do
    [
      %{"label" => "event nodes", "values" => [nodes]},
      %{"label" => "operation, minimum microseconds/op", "values" => ["grow", time]}
    ]
  end

  test "reports both gains and losses by node count, using the median across runs" do
    current = for time <- [8, 500, 7], do: run(63, time) ++ run(1023, 15)
    base = List.duplicate(run(63, 10) ++ run(1023, 12), 3)

    assert [
             %{workload: "grow (63 nodes)", median: 8, change_us: -2, change_percent: -20.0},
             %{workload: "grow (1023 nodes)", median: 15, change_us: 3, change_percent: 25.0}
           ] = Comparison.compare(current, base)
  end

  test "retains sub-resolution baseline samples without dividing by zero" do
    row = fn time ->
      %{"label" => "compact: shape", "values" => ["large_leaf", 4, 8, 3, 2, time]}
    end

    assert [%{change_percent: delta}, %{base: [0], median: 1, change_percent: nil}] =
             Comparison.compare([[row.(1)]], [[row.(0)]])

    assert delta == 0
  end

  test "rejects unlike trees, missing rows and invalid timings" do
    for other <- [run(3, 1), [], run(2, -1)] do
      assert_raise ArgumentError, fn -> Comparison.compare([run(2, 1)], [other]) end
    end
  end
end
