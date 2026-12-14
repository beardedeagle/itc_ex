# Decoding untrusted stamps

Two systems that each started with `ITC.seed/0` can give unrelated events
identical stamps. Before accepting a message, authenticate the sender and
make sure the authentication covers the stamp, the payload and the system
they belong to.

## Bound work at the receiver

Check the message size before you buffer the whole thing. Check the type
before calling the decoder. ETF requires a binary. The compact decoder
takes any bitstring, including a binary. Passing the wrong type or an
invalid option raises an exception.

You can set the same limits on both decoders.

| Option | Default | What counts |
| --- | --- | --- |
| `:max_bytes` | 65,536 | Encoded bytes, rounding a partial byte up. |
| `:max_nodes` | `:infinity` | Both trees, including implicit zero leaves. |
| `:max_depth` | `:infinity` | The deepest node in either tree. Each root is at depth zero. |
| `:max_counter` | `2^64 - 1` | The largest cumulative event count on any path. |

Take `{5, 0, 2}` for example. Both `5` and `2` are less than `6`, but the
count on the right is `5 + 2`. With `max_counter: 6`, the decoder rejects
the stamp.

```mermaid
flowchart TD
    accTitle: The counter limit applies to each complete path
    accDescr {
      Add each leaf to the base of five. The left count is five and the
      right count is seven, so a limit of six rejects the whole stamp.
    }
    B["Base 5"] -->|Left leaf +0| L["5 + 0 = 5"]
    B -->|Right leaf +2| R["5 + 2 = 7"]
    L --> F["Within limit 6"]
    R --> X["Exceeds limit 6<br/>Reject stamp"]
```

```elixir
iex> {:ok, snapshot} = ITC.new(0, {5, 0, 2})
iex> bytes = ITC.encode_compact(snapshot)
iex> limits = [max_bytes: 64, max_nodes: 4, max_depth: 1, max_counter: 6]
iex> ITC.decode_compact(bytes, limits)
{:error, :counter_too_large}
iex> ITC.decode_compact(bytes, Keyword.put(limits, :max_counter, 7))
{:ok, snapshot}
```

Before you use these limits in production, measure the stamps you actually
receive, including during busy periods and recovery. `ITC.new/2` and
`ITC.from_tuple/1` check the trees without applying any of these limits.

## Limit concurrent work

A few bytes can describe a much larger tree in memory. Limit both the
number of decodes running at once and the number waiting in the queue.

If you decode in a monitored worker, set `:max_heap_size` inside that
worker and handle its exit. The VM checks heap size during garbage
collection, so the worker can exceed the limit between collections.
Set a timeout, stop the worker if it expires and discard late results.

## Decide which stamps to accept

A peer can make up a history that passes every check. Make sure the
sender is allowed to update this data before you merge anything.

For an ordinary message, call `ITC.receive_event(local, message)` with
your own stamp first. It rejects messages that own an id. If decoding
or receiving fails, leave your local state alone. Don't retry the same
input with higher limits.

Keep recovery records private. Anyone who can restore an owning stamp
can write with its id. See [Ownership](ownership.md) for how to avoid
rolling back a stamp after a crash.
