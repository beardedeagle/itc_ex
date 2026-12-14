# Wire formats

If you're storing or sending several stamps together, include the format
and length of each one. Both decoders expect exactly one stamp per call.

## External Term Format

`ITC.encode/1` encodes `{1, id, event}` using Erlang's uncompressed External
Term Format (ETF). The `1` is the wire version. You can save the resulting
binary in the same database transaction as the data it describes.

```elixir
iex> stamp = ITC.event(ITC.seed())
iex> bytes = ITC.encode(stamp)
iex> {:ok, recovered} = ITC.decode(bytes)
iex> recovered == stamp
true
```

Before you start writing with a stamp you've restored, make sure nobody
else can use it. See
[Recover after a crash](ownership.md#recover-after-a-crash).

Use `ITC.encode/1` even if both ends run on the BEAM. `ITC.decode/2` expects
a binary and checks the version, the tuple and integer tags, the shape of
the trees and their normal form. It rejects compressed terms and trailing
bytes.

## Compact format

Use the compact format when you need to keep messages small.
`ITC.encode_compact/2` packs the id and event tree into a single bitstring.
The id comes first. If the stamp ends partway through a byte, the encoder
fills the rest of that byte with zeros.

```elixir
iex> seed = ITC.seed()
iex> bits = ITC.encode_compact(seed, pad: false)
iex> {bit_size(bits), ITC.encode_compact(seed)}
{7, <<48>>}
iex> ITC.decode_compact(bits) == ITC.decode_compact(<<48>>)
true
iex> ITC.decode_compact(<<49>>)
{:error, :malformed}
```

The seed takes seven bits, `0011000`. If the receiver expects the exact
bits, use `pad: false`. If you need whole bytes, send the padded binary.
The eighth bit must be zero. Don't strip trailing zeros to recover the
length. The last three zeros in `0011000` are part of the stamp.

```mermaid
flowchart LR
    accTitle: Seven bits of seed data and one bit of padding
    accDescr {
      The id is 001 and the event is 1000. The exact stamp ends at bit 7.
      A final zero completes the byte 00110000, decimal 48.
    }
    I["Bits 1 to 3<br/>Id 001"] --- E["Bits 4 to 7<br/>Event 1000"]
    E -.- P["Bit 8<br/>Padding 0"]
```

If you're writing your own encoder, [page 13 of the ITC paper][encoding]
shows how to encode each node.

[encoding]: https://gsd.di.uminho.pt/members/cbm/ps/itc2008.pdf#page=13

A stamp you can encode locally may exceed the receiver's [decoder
limits](security.md). Check those limits in both formats when
[testing a peer](interoperability.md).
