# Worked examples

## A reply that depends on a request

The client and server each keep their own id. The server receives a
request, updates its state and sends a reply.

```elixir
iex> {client, server} = ITC.fork(ITC.seed())
iex> {request, client} = ITC.send_event(client)
iex> {:ok, server} = ITC.receive_event(server, request)
iex> server = ITC.event(server)
iex> {reply, server} = ITC.send_event(server)
iex> {:ok, client} = ITC.receive_event(client, reply)
iex> ITC.relation(request, reply)
:lt
iex> ITC.relation(server, client)
:lt
```

The first `:lt` tells you the server saw the request before it replied.
The second tells you the client has since recorded an event the server
hasn't seen. In this case, the client received the reply.

```mermaid
sequenceDiagram
    accTitle: The reply depends on the request
    accDescr {
      The server receives the request, updates its state and replies.
      The client records the receive before the server hears back.
    }
    participant C as Client
    participant S as Server
    C->>S: Request
    S->>S: receive_event
    S->>S: Local update
    S->>C: Reply
    C->>C: receive_event
    Note over C: History includes receipt
```

## A repeated delivery

If an acknowledgement gets lost, the sender may retry. Calling
`ITC.receive_event/2` twice records two receives, even for the same message.

```elixir
iex> {sender, receiver} = ITC.fork(ITC.seed())
iex> {message, _sender} = ITC.send_event(sender)
iex> {:ok, receiver} = ITC.receive_event(receiver, message)
iex> {first_receipt, receiver} = ITC.peek(receiver)
iex> {:ok, receiver} = ITC.receive_event(receiver, message)
iex> ITC.relation(first_receipt, receiver)
:lt
```

If you only want to apply the change once, give the message an id. Save
that id, the change and the updated stamp together before you acknowledge
the message. On a retry you can return the previous result.

## Reconcile two writers that will stay active

When the editors reconnect, keep both copies of the document until you've
resolved any concurrent edits. Use `ITC.sync/2` if you control both writers
and can replace their stamps together.

```elixir
iex> {left, right} = ITC.fork(ITC.seed())
iex> left = ITC.event(left)
iex> right = ITC.event(right)
iex> ITC.relation(left, right)
:concurrent
iex> {:ok, {left, right}} = ITC.sync(left, right)
iex> ITC.relation(left, right)
:eq
iex> ITC.relation(ITC.event(left), ITC.event(right))
:concurrent
```

After `ITC.sync/2` both editors have the same history, but their shares
can change. Their next independent edits are concurrent again. If each
editor needs to keep its id, [exchange messages](getting_started.md).

```mermaid
sequenceDiagram
    accTitle: Two active editors synchronize and diverge again
    accDescr {
      The first two edits are concurrent. Sync gives both editors equal
      histories and disjoint ids. Their next edits are concurrent again.
    }
    participant L as Left
    participant R as Right
    par Left edits
        L->>L: event
    and Right edits
        R->>R: event
    end
    Note over L,R: Concurrent histories
    Note over L,R: sync gives equal histories<br/>and separate ids
    par Left edits again
        L->>L: event
    and Right edits again
        R->>R: event
    end
    Note over L,R: Concurrent histories
```
