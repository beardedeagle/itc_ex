# Getting started

Suppose an editor and a reviewer both work on a document offline. When
they reconnect, how do you know if the reviewer saw the editor's latest
change? You can compare their stamps without assigning either worker a
permanent id.

## Run the examples

From your `itc_ex` checkout, run `just deps` and then `iex -S mix`.
Each example starts from scratch. In your application, call `ITC.seed/0`
once and use `ITC.fork/1` to give each worker its own stamp.

```elixir
iex> {editor, reviewer} = ITC.fork(ITC.seed())
iex> editor = ITC.event(editor)
iex> reviewer = ITC.event(reviewer)
iex> ITC.relation(editor, reviewer)
:concurrent
```

`:concurrent` tells you each worker edited the document before seeing
the other's change. It's up to your application to merge the edits or
ask someone to resolve them.

## Deliver an update

This time the editor sends the change to the reviewer. `ITC.send_event/1`
returns two stamps. Send the first with the change and keep the second
for the editor's next update.

```elixir
iex> {editor, reviewer} = ITC.fork(ITC.seed())
iex> {message, editor} = ITC.send_event(editor)
iex> ITC.anonymous?(message)
true
iex> {:ok, reviewer} = ITC.receive_event(reviewer, message)
iex> ITC.relation(editor, reviewer)
:lt
```

The result is `:lt` because the reviewer has seen the send and recorded
the receive. Both workers still have their own ids and can keep editing.

```mermaid
sequenceDiagram
    accTitle: Two ways to edit after a fork
    accDescr {
      Independent edits are concurrent. When the reviewer receives the
      editor's message first, the receive event follows the send.
    }
    participant E as Editor
    participant R as Reviewer
    alt Independent edits
        par Editor writes
            E->>E: event
        and Reviewer writes
            R->>R: event
        end
        Note over E,R: Concurrent edits
    else Deliver an update
        E->>R: Anonymous snapshot
        R->>R: receive_event
        Note over E,R: Send precedes receive
    end
```

Read [Ownership](ownership.md) before saving stamps or sending them to
other workers. [Causality](causality.md) explains each comparison result.
