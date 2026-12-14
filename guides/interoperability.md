# Interoperability

Before you exchange stamps with another implementation, agree on the
format, how to tell where a stamp ends and which messages can transfer
ownership. Test both directions with known trees and bytes. If your
encoder and decoder make the same mistake, a round trip through your
own code can still pass.

## Compare compact stamps bit for bit

Use `pad: false` to compare the bits your encoder produces with the bits
from another implementation. This nine-bit stamp comes from Bondy's
Erlang implementation. It owns the right half of the interval and has a
count of 3 across both halves.

```elixir
iex> bits = <<77, 1::size(1)>>
iex> {:ok, stamp} = ITC.decode_compact(bits)
iex> ITC.to_tuple(stamp)
{{0, 1}, 3}
iex> ITC.encode_compact(stamp, pad: false) == bits
true
iex> ITC.encode_compact(stamp)
<<77, 128>>
```

If you send whole bytes, the ninth bit goes in the high bit of the second
byte. If the receiver needs the unpadded bitstring, send the original bit
length as well.

```mermaid
flowchart TD
    accTitle: Nine meaningful bits in a two-byte message
    accDescr {
      The first byte is 77. Bit nine is a one. Seven zeros after it
      complete the second byte, giving 128.
    }
    X["Exact bits<br/>01001101 1"] --> A["Byte 1<br/>01001101 = 77"]
    X --> B["Bit 9 is 1"]
    B --> C["Byte 2<br/>10000000 = 128"]
    P["Padding<br/>0000000"] -.-> C
```

You'll find 20 examples along with the source revision and digest in
`test/fixtures/compact_vectors.exs`. They include asymmetric ids, nested
histories and counters larger than 64 bits. When you test those last
examples, set a finite counter limit large enough for the fixture.

## Check ETF before a rolling upgrade

For each pair of runtimes you'll have in production, encode the same
trees on both and compare the bytes. Have each runtime decode the other's
output with the limits your service uses. Check that the sender uses an
anonymous stamp for ordinary messages.

```elixir
iex> {message, _sender} = ITC.send_event(ITC.seed())
iex> bytes = :erlang.term_to_binary({1, 0, 1}, [:deterministic])
iex> ITC.encode(message) == bytes
true
iex> ITC.decode(bytes)
{:ok, message}
```

On each runtime, `scripts/check_etf.exs` compares `ITC.encode/1` with
Erlang's ETF encoder and checks that `ITC.decode/2` accepts the bytes
Erlang wrote. CI compares the files across runtimes. In your own tests,
include stamps you've saved in previous deployments, unusual tree shapes
and counters close to your limits.

If the bytes differ, a peer may reject the same tree as `:non_canonical`.
Keep the old reader available until you've tested a migration. Don't
restore a checkpoint with a live writer's id in production just to see
if you can still read it.
