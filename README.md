# ITC

`itc_ex` implements Interval Tree Clocks for Elixir. If two replicas update
the same record, you can tell whether one had already seen the other's
change or whether they made their changes independently.

As with version vectors, you keep a clock on each replica. With ITC you
can add a replica by splitting an existing clock (`fork/1`) and retire it
by joining the two clocks (`join/2`). You don't have to assign each replica
a globally unique id. Joining can shrink a clock, but even if you reclaim
every id, repeated forks and joins can still grow the trees.

The implementation follows Almeida, Baquero & Fonte,
*Interval Tree Clocks: A Logical Clock for Dynamic Systems*, OPODIS 2008
(LNCS 5401, [doi:10.1007/978-3-540-92221-6_18](https://doi.org/10.1007/978-3-540-92221-6_18),
[PDF](https://gsd.di.uminho.pt/members/cbm/ps/itc2008.pdf)).

```elixir
{a, b} = ITC.fork(ITC.seed())

{msg, a} = ITC.send_event(a)          # record a send, get an id-less copy to ship
{:ok, b} = ITC.receive_event(b, msg)  # merge it and record the receive

ITC.relation(a, b)                    #=> :lt
ITC.join(a, b)                        #=> {:ok, #ITC<1 | 1>}
```

## Installation

To install `itc_ex` from Hex, add it to your dependencies in `mix.exs`.

```elixir
defp deps do
  [
    {:itc_ex, "~> 0.1.0"}
  ]
end
```

Then run `mix deps.get` from your project's root directory.

The module is `ITC`. The OTP application is `:itc_ex` because the Erlang
ITC packages on Hex already use `:itc`.

The oldest [tested combination](#testing) is Elixir 1.17.3 with Erlang/OTP 25.
Check which [OTP versions](https://elixir.hexdocs.pm/1.20.5/compatibility-and-deprecations.html#between-elixir-and-erlang-otp)
your version of Elixir supports.

## Guides

If you're new to ITC, start with
[Understanding interval tree clocks](guides/interval_tree_clocks.md).
It follows two people editing a shared note offline.

* [Getting started](guides/getting_started.md) and
  [worked examples](guides/examples.md)
* [Ownership](guides/ownership.md) and [causality](guides/causality.md)
* [Wire formats](guides/wire_formats.md) and
  [interoperability](guides/interoperability.md)
* [Decoder limits](guides/security.md) and [performance](guides/performance.md)

## API

| Function | Purpose |
| --- | --- |
| `seed/0` | The root stamp. Create exactly one per system. |
| `fork/1` | Split a stamp into two with disjoint ids. Discard the parent. |
| `event/1` | Record a local event. Raises on anonymous stamps. |
| `join/2`, `join!/2` | Merge ids and histories. Returns `{:error, :overlapping_ids}` (or raises) when both stamps own the same region. |
| `peek/1` | Copy the history without giving away the id. |
| `send_event/1`, `receive_event/2`, `sync/2` | Record a send or receive, or synchronize two clocks. Only anonymous messages can be received. |
| `leq?/2`, `relation/2`, `concurrent?/2` | Compare histories. `relation/2` returns `:eq`, `:lt`, `:gt` or `:concurrent`. |
| `encode/1`, `decode/2` | Encode and decode Erlang's External Term Format (ETF). |
| `encode_compact/2`, `decode_compact/2` | Encode and decode stamps in the compact wire format. |
| `new/2`, `from_tuple/1`, `to_tuple/1` | Build a stamp from its id and event trees or convert it back to a tuple. |
| `anonymous?/1` | Returns `true` if the stamp owns no part of the interval. |
| `valid?/1`, `node_count/1` | Validate a stamp or count the nodes in its trees. |

`ITC.Id` and `ITC.Event` expose the tree operations from the paper (`split`,
`sum`, `norm`, `fill`, `grow`, `join`, `leq?`) for anyone building on them.

## Stamps are opaque

Use the functions above to create stamps. Building a struct by hand bypasses
the checks that both trees are in the normal form the algorithms expect.
Stamp operations raise `ArgumentError` if either tree is invalid or out of
normal form. You can pass any term to `valid?/1`.

`new/2` and `from_tuple/1` check the shape and normal form of both trees.
They don't limit tree size or counter values. For data you receive from a
peer, use a decoder with explicit limits. If you're saving a stamp to disk,
store the bytes from `encode/1` and use `decode/2` to read them back. Set
the limits high enough to read the stamps you've saved.

## Ownership rules

If two processes record events with copies of the same id, they can give
different events the same timestamp. At that point you can get the wrong
answer from a comparison without ever seeing an error.

* Call `seed/0` once for the entire system.
* When you fork a stamp, discard the parent and keep the two children.
* Have one process at a time update each owning stamp.
* After a successful `join/2` or `join!/2`, replace both owning stamps with
  the result. After a successful `sync/2`, use the two stamps it returns.
* On restart, resume from the last durable stamp or get a new fork from
  a live participant. Don't call `seed/0` again.

Suppose you send a message, crash and restart from a checkpoint you took
before the send. Your next event can reuse the timestamp on that message.
Anyone who received it now appears to have seen your new event as well.
Restoring the parent after you've handed out a fork has a similar problem.
You'd own part of the id you just gave away.

Save the stamp along with the changes, acknowledgements and ownership
transfers other participants can see. If you can't save them together,
recover all of those updates before you use the id again.

Before reclaiming a crashed participant's id, use consensus to agree that
it's dead and fence it off so it can't resume writing. Only then can you
join its last durable stamp, and only if it includes every visible update.
Fencing can't recover missing history or take back ids the participant
already handed out. If `join/2` reports an overlap, check whether a former
owner is still using an id you've reclaimed.

For messages, use `peek/1` or `send_event/1`. You can keep and redeliver
these anonymous copies. `receive_event/2` keeps the receiver's id and
returns `{:error, :non_anonymous_message}` if the message owns an id.
Both send and receive raise `ArgumentError` if the local stamp is anonymous.

## Wire formats

| Property | `encode/1` | `encode_compact/2` |
| --- | --- | --- |
| Format | `{1, id, event}` as External Term Format | The id and event tree packed into bits, with zeros to fill the last byte |
| Size | Depends on the trees and counters | Also depends on the trees and counters, often smaller |
| Stable across OTP releases | CI compares the bytes across supported runtimes | Independent of OTP's ETF encoder |
| Interoperable with | BEAM nodes running this library | Other implementations of the compact format, including Bondy's Erlang implementation |

In the [compact format](guides/wire_formats.md#compact-format), a seed
takes seven bits. By default, `encode_compact/2` adds a zero to finish
the byte. Use `encode_compact(stamp, pad: false)` if the receiver expects
the unpadded bits. `decode_compact/2` accepts either form.

The tests include 20 examples from Bondy's Erlang `bondy_itc:encode/1` at
commit `b3748a19ee15f7dd61740ceea109efa1d69aa9a9`. See
`test/fixtures/compact_vectors.exs` for their source. On OTP 29 we also
exchanged 256 combinations of stamps with Bondy's implementation in both
directions. These checks don't cover the paper authors' Erlang code.

If you use ETF, check the bytes on both OTP versions before a rolling
upgrade. `decode/2` expects the uncompressed tuple and integer encodings
that `:erlang.term_to_binary/2` writes. If the tags differ, `decode/2`
can return `{:error, :non_canonical}` for the same stamp.

Check the type of incoming data if your transport doesn't guarantee it.
`decode/2` expects a binary and `decode_compact/2` accepts any bitstring,
including a binary. Passing another type is a programming error.

A stamp you can encode may still exceed the limits you've set on the
receiving end.

1. Both decoders check `:max_bytes` (64 KiB by default) before parsing.
2. `decode/2` reads only ETF tuples and integers and rejects trailing bytes.
   It never creates atoms. It rejects compressed terms up front because
   they can expand to roughly 8,000 times their size before validation.
3. `decode_compact/2` counts prefix bits before building each integer.
   That keeps the cost of reading a long prefix linear. It rejects partial
   padding, extra bytes and nonzero padding.
4. Both decoders require normalized trees and a canonical encoding. Within
   each binary format, equal stamps have identical bytes.
5. Both reject cumulative counters above `:max_counter` (default `2^64 - 1`).
   Otherwise, one large counter from a peer could end up in every subsequent
   stamp.

You can also set `:max_nodes` and `:max_depth`. Both default to `:infinity`.
The node count includes both trees and any implicit zero leaves. A node's
base doesn't count as a separate node. Each tree starts at depth zero.
Exceeding either limit returns `{:error, :too_many_nodes}` or
`{:error, :too_deep}`. Both decoders check these limits and the cumulative
counters as they read, before building deeper trees or oversized integers.

A byte limit alone won't tell you how much heap or stack space you'll need.
In one local test, the process used about 8 MB immediately after decoding a
64 KiB compact stamp with a deeply nested id. Peak usage could have been
higher. Consider how many stamps you'll decode at once when you set the
limits.

If you need to limit memory per process, decode in a monitored worker.
Inside the worker, call `Process.flag(:max_heap_size, %{size: words,
kill: true, error_logger: false})`. Handle its exit, set a timeout and
limit the number of workers. The VM checks the heap size during garbage
collection, so the process can exceed the limit between collections.
If you allow unbounded counters, avoid logging whole stamps. Printing one
can take far more space than the encoded stamp.

Encoding takes linear time, as does decoding with bounded counters. With
a finite `:max_counter` the decoder stops at the first value over the limit.
If you set a very large limit, adding up offsets can still cost as much as
the tree depth times the integer width. `max_counter: :infinity` skips the
counter check. Run `just bench-decode` to measure repeated forks and joins
between two participants, compact decoding with large finite limits and
rejection of oversized ETF counters.

A peer can lie about its history or ownership and still send a valid stamp.
Authenticate messages in transit. Your application has to decide who can
write, persist the updates and keep former owners from writing again.

## Testing

From a development checkout, follow the [setup instructions][contributing].
The first command installs Git hooks. The second runs the pre-push checks.

```sh
mise exec -- just setup
mise exec -- just quality
```

Run `just test` for the unit tests, doctests, guide examples and StreamData
properties. Run `just --list` to see the individual checks.

* `test/support/itc_spec.ex` implements the paper's definitions directly.
  It finds the minimum recursively, builds the lifted trees and compares
  the number of expansions before comparing depths, as the paper does
  with its large constant N. We compare `event`, `join`, `fork`, `peek`,
  `leq` and the compact encoder against this implementation on randomly
  generated trees in normal form.
* We check every intermediate stamp in the example from section 5.1 against
  the values worked out by hand.
* As replicas fork, record events, join, sync and exchange messages, we keep
  a separate set of event ids for each replica. After every operation we
  compare `leq?/2` with set inclusion for replicas and saved messages. We
  delay, repeat and reorder deliveries, even after the sender retires. We
  also check that the live ids cover [0, 1) exactly once and that every
  stamp is normalized, agrees with the spec and survives both wire formats.
* We divide the interval into cells and check each cell's ownership and
  counter. Normalization has to preserve both and produce normal form.
  We check `split` and `sum` against set operations. In each cell,
  `Event.join` must keep the larger count and `leq?` must agree with `<=`.
  `event/1` must advance at least one owned cell and leave every unowned
  cell alone.
* We try compressed ETF, non-canonical encodings, oversized counters, long
  integer prefixes, truncated data, bad padding, random bitstrings and
  arbitrary ETF bodies.

`.tool-versions` pins the development toolchain. CI runs the following
combinations of Elixir and Erlang/OTP.

| Elixir | Erlang/OTP |
| --- | --- |
| 1.17.3 | 25, 26, 27 |
| 1.18.6 | 25, 26, 27 |
| 1.19.7 | 26, 27, 28 |
| 1.20.5 | 27, 28, 29 |

Each runtime encodes and decodes the same ETF examples. CI compares the
resulting bytes across all 12 jobs, checks package contents and compiles
the extracted package without development dependencies. CI reports coverage
on the pinned runtime. There's no minimum percentage required to pass.

See the [benchmark guide][bench] for measurement details and
[distribution guide](DISTRIBUTION.md) for package verification.

## Contributing

Read the [contributing guide][contributing] and [Code of Conduct][conduct].
Report [accessibility barriers][accessibility] or follow the
[security policy][security] to report a vulnerability privately.

[bench]: https://github.com/beardedeagle/itc_ex/blob/main/bench/README.md
[contributing]: https://github.com/beardedeagle/itc_ex/blob/main/.github/CONTRIBUTING.md
[conduct]: https://github.com/beardedeagle/itc_ex/blob/main/.github/CODE_OF_CONDUCT.md
[accessibility]: https://github.com/beardedeagle/itc_ex/blob/main/.github/ACCESSIBILITY.md
[security]: https://github.com/beardedeagle/itc_ex/security/policy

## License

Copyright 2026 beardedeagle. Licensed under
[Apache-2.0](https://github.com/beardedeagle/itc_ex/blob/main/LICENSE).
