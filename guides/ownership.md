# Ownership

A stamp's id tells you where in `[0, 1)` you can record events. If two
writers own the same part of that interval, they can give different events
the same timestamp.

## Give each writer a share

After a fork, replace the parent with its children. To retire one writer,
stop it and join its final stamp into another writer's stamp.

```elixir
iex> {primary, worker} = ITC.fork(ITC.seed())
iex> worker = ITC.event(worker)
iex> {:ok, primary} = ITC.join(primary, worker)
iex> ITC.to_tuple(primary)
{1, {0, 0, 1}}
```

The primary owns the whole interval again and still has the worker's
event in its history. Keep only the stamp returned by `ITC.join/2`.

```mermaid
flowchart TD
    accTitle: The primary reclaims the worker's share
    accDescr {
      The primary owns the left half. The worker records an event on the
      right half. Joining restores full ownership and keeps that event.
    }
    S["Seed<br/>id 1"] -->|fork| P["Primary<br/>id {1, 0}"]
    S -->|fork| W["Worker<br/>id {0, 1}"]
    W -->|event| E["Worker<br/>event {0, 0, 1}"]
    P -->|join| J["Primary<br/>id 1<br/>event {0, 0, 1}"]
    E -->|join| J
```

If both writers need to keep working, `ITC.sync/2` joins the stamps and
forks the result. Replace both stamps together. Their ids can change.

## Send history without handing over an id

Call `ITC.peek/1` to take a snapshot or `ITC.send_event/1` if you also
want to record the send. In either case, send the first stamp and keep
the second.

```mermaid
sequenceDiagram
    accTitle: Send history while keeping ownership
    accDescr {
      The writer takes an anonymous snapshot and retains its stamp.
      The reader merges the snapshot and records a receive under its own id.
    }
    participant W as Writer
    participant R as Reader
    W->>W: peek
    Note over W: Keep id {1, 0}
    W->>R: Snapshot with id 0
    R->>R: receive_event
    Note over R: Keep id {0, 1}
```

```elixir
iex> {writer, reader} = ITC.fork(ITC.seed())
iex> ITC.receive_event(reader, writer)
{:error, :non_anonymous_message}
iex> {snapshot, writer} = ITC.peek(writer)
iex> {:ok, reader} = ITC.receive_event(reader, snapshot)
iex> ITC.relation(writer, reader)
:lt
```

If `ITC.join/2` returns `{:error, :overlapping_ids}`, stop the affected
writers and check the last handoff. Removing an id to get past the error
would still leave two writers using the same part of the interval.

## Recover after a crash

One way to keep two tasks from updating the same stamp is to have a
single process handle all writes for that id. Save the new stamp and the
change it describes together. For a send, you can put the message in an
outbox in the same transaction. A separate process can send it once the
transaction commits.

If you restore a checkpoint from before the send, your next event can
reuse the timestamp on a message you've already sent. If you restore the
parent after a fork, you'll own part of a child's interval. Both stamps
can pass validation.

Before reclaiming a writer's share, the participants have to agree that
the writer has retired. Fence it off so it can't resume writing. Check
that its saved stamp includes every event and ownership transfer other
participants could have seen. If the checkpoint is stale, leave the id
alone. Another writer can fork a new share for the replacement while
you recover the missing history.

```mermaid
flowchart TD
    accTitle: When a retired writer's share can be reclaimed
    accDescr {
      Reclaim only after agreement on retirement, fencing the old writer
      and recovering every visible event and ownership transfer.
      If any check fails, keep the share out of use.
    }
    A["Agreed on<br/>retirement?"] -->|Yes| B["Old writer<br/>fenced?"]
    B -->|Yes| C["All visible changes<br/>in durable stamp?"]
    C -->|Yes| D["Join the<br/>retired share"]
    A -->|No| E["Keep the share out of use"]
    B -->|No| E
    C -->|No| E
```
