Code.require_file("report.exs", __DIR__)
alias ITC.Bench.Report

# Keep just the last result so earlier trees can be garbage collected.
measure = fn name, fun ->
  Enum.each(1..100, fn _ -> fun.() end)

  samples =
    for _ <- 1..7 do
      :erlang.garbage_collect()
      {us, _last} = :timer.tc(fn -> Enum.reduce(1..1_000, nil, fn _, _ -> fun.() end) end)
      us / 1_000
    end

  Report.write("operation, minimum microseconds/op", {name, Enum.min(samples)})
end

measure.(:seed_event, fn -> ITC.event(ITC.seed()) end)

for depth <- [4, 8, 10] do
  {id, event} =
    Enum.reduce(List.duplicate(:branch, depth), {{1, 0}, {0, 1, 0}}, fn _, {id, event} ->
      {{id, id}, {0, event, event}}
    end)

  {:ok, stamp} = ITC.new(id, event)
  ^event = ITC.Event.fill(id, event)
  Report.write("event nodes", ITC.Event.node_count(event))
  measure.(:fill, fn -> ITC.Event.fill(id, event) end)
  measure.(:grow, fn -> ITC.Event.grow(id, event) end)
  measure.(:event, fn -> ITC.event(stamp) end)
  measure.(:join_zero, fn -> ITC.Event.join(event, 0) end)
  measure.(:join_same, fn -> ITC.Event.join(event, event) end)
end
