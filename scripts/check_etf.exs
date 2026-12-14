import Bitwise

# Check values on both sides of each ETF integer tag change, including the
# switch from one byte to four bytes for the length of a bignum.
counters = [
  0,
  1,
  255,
  256,
  (1 <<< 31) - 1,
  1 <<< 31,
  (1 <<< 64) - 1,
  1 <<< 64,
  (1 <<< 2040) - 1,
  1 <<< 2040,
  1 <<< 2048
]

ids = [0, 1, {0, 1}, {1, 0}, {{1, 0}, 1}, {{1, 0}, {0, 1}}]

for id <- ids,
    n <- counters,
    event <- [
      n,
      {n, 1, 0},
      {n, 0, 1},
      {0, 0, n + 1},
      {0, n + 1, 0},
      {0, {n, 0, 1}, 0},
      {0, 0, {n, 1, 0}},
      {n, {0, 0, 1}, 1},
      {n, {0, 1, 0}, {0, 0, 1}}
    ] do
  {:ok, stamp} = ITC.new(id, event)
  bytes = :erlang.term_to_binary({1, id, event}, [:deterministic])
  ^bytes = ITC.encode(stamp)
  {:ok, ^stamp} = ITC.decode(bytes, max_counter: :infinity)
  IO.puts(Base.encode16(bytes))
end
