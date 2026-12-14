# Measuring clock growth

Even with just two writers, the size of a stamp can change every time
you fork or join. It depends on how you split up the ids, which events
each writer has seen and how large the counters get.

## Measure the same stamp three ways

`ITC.node_count/1` counts the nodes in both trees. Check the size of each
encoding as well. A larger counter can take more bytes without adding a
single node.

```elixir
iex> {a, b} = ITC.fork(ITC.seed())
iex> a = ITC.event(a)
iex> b = ITC.event(b)
iex> sizes = fn stamp ->
...>   {ITC.node_count(stamp), byte_size(ITC.encode(stamp)),
...>    byte_size(ITC.encode_compact(stamp))}
...> end
iex> sizes.(a)
{6, 19, 2}
iex> {:ok, combined} = ITC.join(a, b)
iex> sizes.(combined)
{2, 9, 1}
```

Each writer recorded one event. Joining the stamps gives us the whole
interval again and both halves have the same count. One integer now
describes the entire history. If the counts differed, we'd still need
a branch.

```mermaid
flowchart TD
    accTitle: Equal counts collapse after a join
    accDescr {
      Each writer has an id tree and an event tree with three nodes each.
      Joining gives both halves a count of one. A single id and a single
      event counter now represent the stamp in two nodes.
    }
    A["a, 6 nodes<br/>id {1, 0}<br/>event {0, 1, 0}"] --> J
    B["b, 6 nodes<br/>id {0, 1}<br/>event {0, 0, 1}"] --> J
    J["Join<br/>Both halves at 1"] --> C["2 nodes<br/>id 1, event 1"]
```

Try repeatedly forking one writer and joining its child with the other
writer. The id tree can get deeper even if you reclaim every id. If your
node count keeps climbing, check how you're handing out ids before
assuming you've lost one.

## Compare representative workloads

Run `just bench` from your checkout. One suite times recording and joining
events at different tree depths. The other measures repeated ownership
transfers, how long it takes to reject oversized ETF counters and how long
it takes to decode compact stamps with a large counter at the root or a
leaf.

In your application, measure encoded sizes, node counts and latency across
a range of requests, including the ones you reject. Use the same decoder
limits, queue length and number of concurrent requests you expect in
production. A very large finite counter limit can make the arithmetic
expensive on deep trees.

When comparing builds, use the same hardware and runtime. Alternate which
build goes first and repeat the measurements in fresh VMs. Include the
actual times alongside the percentages. The fastest run of a short batch
won't tell you how long your slowest requests take under load.
