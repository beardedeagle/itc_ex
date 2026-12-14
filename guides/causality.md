# Causality

`ITC.relation/2` compares the events each participant has seen. That
includes both local events and those it learned about from other stamps.

| Result for `ITC.relation(a, b)` | What the two histories tell you |
| --- | --- |
| `:eq` | Both contain the same events. |
| `:lt` | `b` has seen everything `a` has seen and more. |
| `:gt` | `a` has seen everything `b` has seen and more. |
| `:concurrent` | Each has seen an event the other hasn't. |

## Track a change through a fork

Right after a fork, `ITC.relation(a, b)` returns `:eq` even though
`a == b` is `false`. Both children inherit the same history, but each
owns a different half of the interval.

The pairs below show the left and right counts. When `a` writes, only
the left count goes up. When `b` writes, only the right count goes up.

```mermaid
flowchart TD
    accTitle: Equal histories become concurrent
    accDescr {
      Both children inherit the first event. After separate writes the
      counts for a are two and one. For b they are one and two.
      Neither history contains the other.
    }
    H["Shared event"] -->|fork| A["a<br/>Counts (1, 1)"]
    H -->|fork| B["b<br/>Counts (1, 1)"]
    A -->|event| L["a<br/>Counts (2, 1)"]
    B -->|event| R["b<br/>Counts (1, 2)"]
```

```elixir
iex> {a, b} = ITC.fork(ITC.event(ITC.seed()))
iex> {ITC.relation(a, b), a == b}
{:eq, false}
iex> a = ITC.event(a)
iex> b = ITC.event(b)
iex> {ITC.leq?(a, b), ITC.leq?(b, a), ITC.concurrent?(a, b)}
{false, false, true}
```

Use `ITC.leq?(snapshot, replica)` to check whether the replica has seen
everything in the snapshot. It returns `true` for both `:lt` and `:eq`.

## Recognize an older update

Suppose two messages from the same sender arrive out of order. The second
message already has both sends in its history.

```elixir
iex> {sender, receiver} = ITC.fork(ITC.seed())
iex> {earlier, sender} = ITC.send_event(sender)
iex> {later, _sender} = ITC.send_event(sender)
iex> {:ok, receiver} = ITC.receive_event(receiver, later)
iex> ITC.leq?(earlier, receiver)
true
```

You get `true` even though the first message hasn't arrived. If each
message contains the entire document, you might be able to discard the
older copy. If each contains an edit, you may still need both.

```mermaid
sequenceDiagram
    accTitle: A later snapshot arrives first
    accDescr {
      The receiver learns about both sends when it receives the later
      snapshot. The transport still holds the earlier payload.
    }
    participant S as Sender
    participant T as Transport
    participant R as Receiver
    S->>T: Earlier snapshot
    Note over T: Delay delivery
    S->>T: Later snapshot
    T->>R: Deliver later snapshot
    R->>R: receive_event
    Note over R: Both sends<br/>in history
    Note over T: Earlier payload still waiting
```

Don't pass `ITC.leq?/2` to `Enum.sort/2`. For concurrent stamps it returns
`false` in both directions. If you need a consistent display order, put
each change after the changes it depends on. When several changes are
ready, use a consistent rule to decide which to show first.
