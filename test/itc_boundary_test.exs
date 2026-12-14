defmodule ITC.BoundaryTest do
  use ExUnit.Case, async: true

  alias ITC.{Event, Id}

  test "invalid inputs retain stamp diagnostics and left-to-right error precedence" do
    message = "expected a stamp with normalized id and event trees"
    {anonymous, owner} = ITC.peek(ITC.seed())

    for bad <- [%ITC{id: {0, 0}, event: 1}, %ITC{id: 1, event: {0, 0, 0}}, %{__struct__: ITC}] do
      assert_raise ArgumentError, message, fn -> ITC.fork(bad) end
      assert_raise ArgumentError, message, fn -> ITC.receive_event(bad, anonymous) end

      for operation <- [&ITC.join/2, &ITC.leq?/2, &ITC.relation/2] do
        assert_raise ArgumentError, message, fn -> operation.(owner, bad) end
        assert_raise ArgumentError, message, fn -> operation.(bad, :other) end
        assert_raise ArgumentError, "expected an ITC stamp", fn -> operation.(:other, bad) end
      end
    end
  end

  test "scalar halves catch up before growing and reject non-normal counters" do
    for {id, ahead, behind, grown} <- [
          {{1, 0}, {4, 2, 0}, {4, 0, 2}, {4, 3, 0}},
          {{0, 1}, {4, 0, 2}, {4, 2, 0}, {4, 0, 3}}
        ] do
      assert {id, Event.record(id, 4)} == ITC.Spec.event({id, 4})
      assert ITC.to_tuple(ITC.event(%ITC{id: id, event: ahead})) == {id, grown}
      assert ITC.to_tuple(ITC.event(%ITC{id: id, event: behind})) == {id, 6}

      for bad <- [{4, 0, 0}, {4, -1, 0}, {4, 0, 1.0}, {-1, 1, 0}] do
        assert_raise ArgumentError, fn -> ITC.event(%ITC{id: id, event: bad}) end
      end
    end
  end

  test "forced growth preserves expansion costs and right-hand ties" do
    cost = 3 * (Bitwise.bsl(1, 32) + 1)
    assert Event.grow({0, {{1, 0}, {0, 1}}}, 4) == {{4, 0, {0, 0, {0, 0, 1}}}, cost}
    assert Event.grow({0, {1, {0, 1}}}, {4, 0, {0, 2, 0}}) == {{4, 0, {0, 3, 0}}, 2}
  end

  test "forced paths propagate a fill through nonzero siblings before considering growth" do
    for {id, event, invalid} <- [
          {{{1, 0}, 0}, {5, {0, 0, 3}, 3}, {5, {0, 0, 3}, {0, -1, 0}}},
          {{0, {0, 1}}, {5, 3, {0, 3, 0}}, {5, {0, 0, -1}, {0, 3, 0}}}
        ] do
      assert Event.record(id, event) == 8
      assert_raise ArgumentError, ~r/unchanged by fill/, fn -> Event.grow(id, event) end

      for operation <- [&Event.record/2, &Event.grow/2] do
        assert_raise ArgumentError, ~r/invalid event tree/, fn -> operation.(id, invalid) end
      end
    end
  end

  test "growth prefers an existing deeper leaf over a shallower expansion" do
    shallow = {1, 0}
    deep = {0, {0, 1}}
    history = {0, 0, {0, 0, 2}}
    grown = {0, 0, {0, 0, 3}}

    assert Event.grow({deep, shallow}, {4, history, 0}) == {{4, grown, 0}, 3}
    assert Event.grow({shallow, deep}, {4, 0, history}) == {{4, 0, grown}, 3}
    assert Event.grow({deep, deep}, {4, history, history}) == {{4, history, grown}, 3}
  end

  test "nested growth keeps the cheapest path when other branches tie or need expansion" do
    pair = {{1, 0}, {0, 1}}
    id = {{pair, pair}, {pair, pair}}
    history = {0, {0, 3, 0}, {0, 0, 2}}
    grown = {0, {0, 3, 0}, {0, 0, 3}}

    for {left, right, expected} <- [
          {{0, history, 0}, {0, 0, history}, {5, {0, history, 0}, {0, 0, grown}}},
          {{0, history, history}, 0, {5, {0, history, grown}, 0}}
        ] do
      event = {5, left, right}
      assert Event.grow(id, event) == {expected, 4}
      assert Event.record(id, event) == expected
    end
  end

  test "a branch that cannot beat the growth cost still fills and validates both halves" do
    pair = {{1, 0}, {0, 1}}
    id = {pair, pair}
    right = {0, {0, 1, 0}, {0, 0, 1}}
    left = {0, {0, 0, 2}, {0, 0, 3}}

    assert Event.record(id, {0, left, right}) == {0, {0, 2, {0, 0, 3}}, right}

    for bad <- [{0, {0, 0, 0}, 0}, {0, 0, {0, -1, 0}}] do
      assert_raise ArgumentError, fn -> Event.record(id, {0, bad, right}) end
      assert_raise ArgumentError, fn -> Event.grow(id, {0, bad, right}) end
    end
  end

  test "a fill in either partial owner supersedes growth and still checks its sibling" do
    id = {{1, 0}, {0, 1}}

    for {tree, filled} <- [
          {{4, {0, 0, 2}, {0, 0, 3}}, {4, 2, {0, 0, 3}}},
          {{4, {0, 2, 0}, {0, 3, 0}}, {4, {0, 2, 0}, 3}},
          {{4, {0, 0, 2}, {0, 3, 0}}, {6, 0, 1}}
        ] do
      assert Event.record(id, tree) == filled
      assert_raise ArgumentError, ~r/unchanged by fill/, fn -> Event.grow(id, tree) end
    end

    for bad <- [{4, {0, 0, 2}, {0, -1, 0}}, {4, {0, 0, 0}, {0, 3, 0}}],
        operation <- [&Event.record/2, &Event.grow/2] do
      assert_raise ArgumentError, ~r/invalid event tree/, fn -> operation.(id, bad) end
    end
  end

  test "invalid histories take precedence over an empty growth id" do
    for operation <- [&Event.grow/2, &Event.record/2] do
      assert_raise ArgumentError, ~r/invalid event tree/, fn -> operation.(0, {0, 0, 0}) end
    end
  end

  test "matching zero halves cannot hide invalid bases or collapsed descendants" do
    for bad <- [{0, 0, {0, 0, 0}}, {0, {-1, 1, 0}, 0}, {0, 0, {1.0, 0, 1}}] do
      assert_raise ArgumentError, fn -> Event.leq?(bad, bad) end
      assert_raise ArgumentError, fn -> Event.relation(bad, bad) end
    end
  end

  test "zero siblings require a positive counter or a normalized subtree" do
    for child <- [0, -1, 1.0, :bad, {0}, {0, 0, 0}, {0, 0, 1, 2}] do
      refute Event.normal?({1, 0, child})
      refute Event.normal?({1, child, 0})
    end

    for child <- [0, 1.0, 2, {0}, {1, 1}, {0, 1, 0}] do
      refute Id.normal?({child, 0})
      refute Id.normal?({0, child})
    end

    assert Event.normal?({1, {0, 0, 2}, 0})
    assert Id.normal?({0, {1, 0}})
  end

  test "a zero minimum never substitutes for checking the subtree below it" do
    for sibling <- [3, {0, 1, 0}, {2, 0, 1}],
        bad <- [{0, 0, 0}, {0, 1, 2}, {0, 0, -1}, {0, {0, 0, 1.0}, 0}] do
      refute Event.normal?({1, bad, sibling})
      refute Event.normal?({1, sibling, bad})
    end

    assert Event.normal?({1, {0, 1, 0}, {2, 0, 1}})
    assert Event.normal?({1, {2, 0, 1}, {0, 1, 0}})
  end

  test "joining through matching zero halves preserves a concurrent merge at the tip" do
    for wrap <- [fn t -> {3, 0, t} end, fn t -> {3, t, 0} end] do
      a = wrap.({0, 0, 2})
      b = wrap.({0, 2, 0})
      assert Event.join(a, b) == wrap.(2)
      assert Event.join(b, a) == wrap.(2)
      assert Event.relation(a, b) == :concurrent
      assert_raise ArgumentError, fn -> Event.join(a, wrap.({0, 0, 0})) end
    end
  end

  test "concurrent joins collapse equal peaks and lift the common minimum once" do
    for base <- [0, 7, Bitwise.bsl(1, 256)] do
      left = {base, 5, 0}
      right = {base, 0, 5}
      assert Event.join(left, right) == base + 5
      assert Event.join(left, {base, 0, 3}) == {base + 3, 2, 0}

      nested = {base, 0, {3, 0, 4}}
      assert Event.join(nested, left) == {base + 3, 2, {0, 0, 4}}
      assert Event.join(left, nested) == ITC.Spec.join_ev(left, nested)
    end
  end

  test "receiving an anonymous history aligns distinct bases before recording the event" do
    for base <- [3, Bitwise.bsl(1, 256)] do
      {:ok, local} = ITC.new({1, 0}, {base, 4, 0})
      {:ok, message} = ITC.new(0, {base + 2, 0, 1})
      assert ITC.relation(local, message) == :concurrent
      assert ITC.join(local, message) == ITC.new({1, 0}, {base + 3, 1, 0})
      assert ITC.receive_event(local, message) == ITC.new({1, 0}, {base + 3, 2, 0})

      assert_raise ArgumentError, fn ->
        ITC.receive_event(local, %{message | event: {1, 0, -1}})
      end
    end
  end

  test "a decisive left half cannot hide invalid children on the right" do
    for left <- [{0, 0, 1}, {0, 2, 0}],
        invalid <- [{0, -1, 0}, {0, 0, 0}, {0, 0, 1.0}, {0, 1, 2}, {0, :bad, 0}] do
      a = {4, left, invalid}
      b = {4, {0, 1, 0}, {0, 0, 1}}

      for operation <- [&Event.leq?/2, &Event.relation/2, &Event.join/2] do
        assert_raise ArgumentError, fn -> operation.(a, b) end
        assert_raise ArgumentError, fn -> operation.(b, a) end
      end
    end
  end

  test "causal comparison checks a common half even when only the other half changed" do
    for pair <- [fn a, b -> {7, a, b} end, fn a, b -> {7, b, a} end] do
      common = {0, {1, 0, 1}, {0, 2, 0}}
      a = pair.(common, {3, 0, 1})
      b = pair.(common, {3, 0, 2})
      c = pair.(common, {3, 1, 0})

      assert Event.leq?(a, b)
      refute Event.leq?(b, a)
      assert Event.relation(a, b) == :lt
      assert Event.relation(b, a) == :gt
      assert Event.relation(a, c) == :concurrent

      for bad <- [{0, 0, {1, 0, 0}}, {0, {1, 0, 1.0}, 0}, {1, 0, 1}] do
        x = pair.(bad, {3, 0, 1})
        y = pair.(bad, {3, 0, 2})
        assert_raise ArgumentError, fn -> Event.leq?(x, y) end
        assert_raise ArgumentError, fn -> Event.relation(x, y) end
      end
    end
  end

  test "opposite child minima imply concurrency only after both histories validate" do
    for n <- [0, Bitwise.bsl(1, 512)], high <- [2, {2, 0, 3}] do
      a = {n, high, {0, 0, 4}}
      b = {n, {0, 4, 0}, high}

      for {x, y} <- [{a, b}, {b, a}] do
        refute ITC.Spec.leq(x, y)
        refute Event.leq?(x, y)
        assert Event.relation(x, y) == :concurrent
      end

      for bad <- [{n, high, {0, 0, -1}}, {n, {2, 1, 1}, 0}, {n, high, 1}] do
        for operation <- [&Event.leq?/2, &Event.relation/2] do
          assert_raise ArgumentError, fn -> operation.(bad, b) end
          assert_raise ArgumentError, fn -> operation.(b, bad) end
        end
      end
    end
  end

  test "compact numbers match Appendix A across prefix width transitions" do
    for width <- [3, 4, 8, 32, 60, 64, 256, 1_024], delta <- [-1, 0, 1] do
      n = Bitwise.bsl(1, width) - 4 + delta
      {:ok, stamp} = ITC.new({1, 0}, {n, 0, n + 1})
      bits = ITC.Spec.encode(ITC.to_tuple(stamp))
      assert ITC.encode_compact(stamp, pad: false) == bits
      assert ITC.decode_compact(bits, max_counter: 2 * n + 1) == {:ok, stamp}
    end
  end

  test "mixed-width compact bases charge the cumulative path without consuming siblings" do
    bases = [3, 4, 11, 12, 27, 28, 59, 60, 123, 124, 251, 252, 507, 508]

    tree =
      Enum.reduce(bases, 1, fn n, child ->
        if rem(n, 2) == 0, do: {n, 0, child}, else: {n, child, 0}
      end)

    limit = Enum.sum(bases) + 1
    tuple = {1, {0, {0, tree, 0}, limit - 1}}
    bits = ITC.Spec.encode(tuple)
    assert ITC.decode_compact(bits, max_counter: limit) == ITC.from_tuple(tuple)
    assert ITC.decode_compact(bits, max_counter: limit - 1) == {:error, :counter_too_large}

    for k <- 1..7 do
      prefix = <<1::3, 0b01100::5, 1::1, -1::size(k)>>
      min = Bitwise.bsl(1, k + 2) - 4
      assert ITC.decode_compact(prefix, max_counter: min) == {:error, :malformed}
      assert ITC.decode_compact(prefix, max_counter: min - 1) == {:error, :counter_too_large}
    end
  end

  test "compact prefixes respect the exact limit even when the payload is missing" do
    for k <- [7, 8, 9, 15, 16, 31, 32, 33, 63, 64, 65, 72, 104, 254, 255, 256, 511, 1_024] do
      limit = Bitwise.bsl(1, k + 2) - 4
      prefix = <<1::3, 1::1, -1::size(k)>>
      assert ITC.decode_compact(prefix, max_counter: limit) == {:error, :malformed}
      assert ITC.decode_compact(prefix, max_counter: limit - 1) == {:error, :counter_too_large}

      exact = <<prefix::bitstring, 0::1, 0::size(k + 2)>>
      assert ITC.decode_compact(exact, max_counter: limit) == ITC.new(1, limit)
      assert ITC.decode_compact(exact, max_counter: limit - 1) == {:error, :counter_too_large}
    end
  end

  test "compact id halves charge both children and preserve earlier errors" do
    tuple = {{{1, 0}, {0, 1}}, 1}
    bits = ITC.Spec.encode(tuple)
    assert ITC.decode_compact(bits, max_nodes: 8, max_depth: 2) == ITC.from_tuple(tuple)
    assert ITC.decode_compact(bits, max_nodes: 7) == {:error, :too_many_nodes}
    assert ITC.decode_compact(bits, max_depth: 1) == {:error, :too_deep}

    for side <- [1, 2] do
      short = <<side::2, 0::2>>
      assert ITC.decode_compact(short, max_nodes: 2) == {:error, :too_many_nodes}
      assert ITC.decode_compact(short, max_nodes: 3) == {:error, :malformed}
      assert ITC.decode_compact(short, max_nodes: 1, max_depth: 0) == {:error, :too_deep}
      invalid = <<3::2, 1::2, 0::3, side::2, 1::3, 9::4>>
      assert ITC.decode_compact(invalid) == {:error, :invalid_id}
    end
  end

  test "compact scalar roots charge both nodes before the counter and padding" do
    for id <- [0, 1], n <- [1, 3, 4, 251, 252, 507, 508, Bitwise.bsl(1, 256)] do
      bits = ITC.Spec.encode({id, n})
      trailing = <<bits::bitstring, 1::1>>
      opts = [max_nodes: 2, max_depth: 0, max_counter: n]

      assert ITC.decode_compact(bits, opts) == ITC.new(id, n)
      assert ITC.decode_compact(trailing, opts) == {:error, :malformed}

      assert ITC.decode_compact(trailing, max_nodes: 1, max_counter: 0) ==
               {:error, :too_many_nodes}

      assert ITC.decode_compact(trailing, max_nodes: 2, max_counter: n - 1) ==
               {:error, :counter_too_large}
    end
  end

  test "compact scalar events respect the id's node usage and validation status" do
    for n <- [0, 3, 4, 12, 28, 60, 124, 252, 507, 508] do
      tuple = {{1, 0}, n}
      bits = ITC.Spec.encode(tuple)
      assert ITC.decode_compact(bits, max_nodes: 4, max_counter: n) == ITC.from_tuple(tuple)

      assert ITC.decode_compact(bits, max_nodes: 3, max_counter: 0) ==
               {:error, :too_many_nodes}

      invalid = ITC.Spec.encode({{1, 1}, n})
      assert ITC.decode_compact(invalid) == {:error, :invalid_id}
      assert ITC.decode_compact(<<invalid::bitstring, 1::1>>) == {:error, :malformed}

      if n > 0 do
        assert ITC.decode_compact(invalid, max_counter: n - 1) == {:error, :counter_too_large}
      end
    end
  end

  test "short compact leaves charge the node and cumulative counter in wire order" do
    for n <- [3, 4, 11, 12, 27, 28] do
      tuple = {0, {2, 0, n}}
      bits = ITC.Spec.encode(tuple)
      assert ITC.decode_compact(bits, max_counter: n + 2) == ITC.from_tuple(tuple)
      assert ITC.decode_compact(bits, max_counter: n + 1) == {:error, :counter_too_large}

      assert ITC.decode_compact(bits, max_nodes: 3, max_counter: n + 1) ==
               {:error, :too_many_nodes}
    end
  end

  test "compact left leaves inherit the base without spending their sibling's allowance" do
    for n <- [3, 4, 11, 12, 27, 28, 59, 60, 123, 124, 251, 252, 507, 508] do
      tuple = {1, {7, 0, {0, n, {0, 0, n}}}}
      bits = ITC.Spec.encode(tuple)
      assert ITC.decode_compact(bits, max_counter: n + 7) == ITC.from_tuple(tuple)
      assert ITC.decode_compact(bits, max_counter: n + 6) == {:error, :counter_too_large}

      assert ITC.decode_compact(bits, max_nodes: 4, max_counter: n + 6) ==
               {:error, :too_many_nodes}
    end
  end

  test "compact sibling chains check every peak in wire order" do
    for depth <- 19..24, peak <- 1..3 do
      tree =
        Enum.reduce(depth..1//-1, {0, 0, 1}, fn i, child ->
          {0, if(i == peak, do: 3, else: 1), child}
        end)

      bits = ITC.Spec.encode({0, tree})
      assert ITC.decode_compact(bits, max_counter: 3) == ITC.new(0, tree)
      assert ITC.decode_compact(bits, max_counter: 2) == {:error, :counter_too_large}
      assert ITC.decode_compact(bits, max_counter: 2, max_depth: peak - 1) == {:error, :too_deep}

      assert ITC.decode_compact(bits, max_counter: 2, max_nodes: 2 * peak) ==
               {:error, :too_many_nodes}
    end
  end

  test "compact decoding checks every padding bit across byte alignments" do
    for n <- [1, 4, 12, 28], event <- [n, {0, n, 0}] do
      {:ok, stamp} = ITC.new(1, event)
      exact = ITC.encode_compact(stamp, pad: false)
      padded = ITC.encode_compact(stamp)
      width = bit_size(padded) - bit_size(exact)

      assert ITC.decode_compact(exact) == {:ok, stamp}
      assert ITC.decode_compact(padded) == {:ok, stamp}
      assert ITC.decode_compact(padded <> <<0>>) == {:error, :malformed}

      for bit <- 0..(width - 1)//1 do
        bad = <<exact::bitstring, Bitwise.bsl(1, bit)::size(width)>>
        assert ITC.decode_compact(bad) == {:error, :malformed}
      end
    end
  end

  test "an overflowing small left leaf takes precedence over a missing right child" do
    etf = <<131, 104, 3, 97, 1, 97, 1, 104, 3, 97, 2, 97, 3>>
    assert ITC.decode(etf, max_counter: 4) == {:error, :counter_too_large}
    assert ITC.decode(etf, max_counter: 5) == {:error, :malformed}
    compact = <<1::3, 2::3, 2::2, 3::2>>
    assert ITC.decode_compact(compact, max_counter: 2) == {:error, :counter_too_large}
    assert ITC.decode_compact(compact, max_counter: 3) == {:error, :malformed}
  end

  test "ETF scalar id pairs preserve invalid siblings and explicit tree budgets" do
    for id <- [{{1, 1}, {0, 1}}, {{0, 1}, {0, 0}}, {{2, 0}, {1, 0}}] do
      bytes = :erlang.term_to_binary({1, id, 0})
      assert ITC.decode(bytes) == {:error, :invalid_id}
      assert ITC.decode(bytes, max_depth: 1) == {:error, :too_deep}
      assert ITC.decode(bytes, max_nodes: 7) == {:error, :too_many_nodes}
    end
  end

  test "ETF checks the left subtree before its sibling and restores the parent's allowance" do
    for base <- [0, 255, Bitwise.bsl(1, 512)] do
      {:ok, stamp} = ITC.new(0, {base, {2, {3, 0, 2}, {0, 0, 5}}, 0})
      bytes = ITC.encode(stamp)
      assert ITC.decode(bytes, max_counter: base + 7) == {:ok, stamp}

      truncated = binary_part(bytes, 0, byte_size(bytes) - 10)
      assert ITC.decode(truncated, max_counter: base + 6) == {:error, :counter_too_large}
      assert ITC.decode(truncated, max_counter: base + 7) == {:error, :malformed}
    end
  end

  test "ETF only checks for trailing bytes after the final counter and its limits" do
    for n <- [1, 256, Bitwise.bsl(1, 512)] do
      for left <- [0, {0, 0, 1}, {0, 0, {0, 0, 1}}] do
        {:ok, stamp} = ITC.new(0, {0, left, {1, 0, n}})
        bytes = ITC.encode(stamp)
        trailing = bytes <> <<97, 0>>
        short = ITC.node_count(stamp) - 1

        assert ITC.decode(bytes, max_counter: n + 1) == {:ok, stamp}
        assert ITC.decode(trailing, max_counter: n + 1) == {:error, :malformed}
        assert ITC.decode(trailing, max_counter: n) == {:error, :counter_too_large}
        assert ITC.decode(trailing, max_nodes: short, max_counter: n) == {:error, :too_many_nodes}
        assert ITC.decode(trailing, max_depth: 1) == {:error, :too_deep}
      end
    end
  end

  test "ETF right branches preserve variable bases, counter limits and pending siblings" do
    for depth <- [2, 3, 8, 9], leaf <- [1, 256, Bitwise.bsl(1, 512)] do
      branch = Enum.reduce(1..depth, leaf, fn base, child -> {base, 0, child} end)
      limit = leaf + div(depth * (depth + 1), 2)

      for event <- [branch, {0, branch, {0, 0, 1}}] do
        {:ok, stamp} = ITC.new(0, event)
        bytes = ITC.encode(stamp)
        assert ITC.decode(bytes, max_counter: limit) == {:ok, stamp}
        assert ITC.decode(bytes, max_counter: :infinity) == {:ok, stamp}
        assert ITC.decode(bytes <> <<0>>, max_counter: limit) == {:error, :malformed}
        assert ITC.decode(bytes <> <<0>>, max_counter: limit - 1) == {:error, :counter_too_large}
      end
    end
  end

  test "bounded ETF chains stop at the first limit, even with a missing final leaf" do
    for depth <- [7, 8, 127, 128] do
      tree = Enum.reduce(1..depth, 1, fn _, right -> {1, 0, right} end)
      {:ok, stamp} = ITC.new({0, 1}, tree)
      bytes = ITC.encode(stamp)
      nodes = ITC.node_count(stamp)
      opts = [max_nodes: nodes, max_depth: depth]
      short = binary_part(bytes, 0, byte_size(bytes) - 1)

      assert ITC.decode(bytes, opts) == {:ok, stamp}
      assert ITC.decode(short, opts) == {:error, :malformed}
      assert ITC.decode(short, max_nodes: nodes - 1) == {:error, :too_many_nodes}
      assert ITC.decode(short, max_depth: depth - 1) == {:error, :too_deep}

      assert ITC.decode(short, max_counter: depth - 1, max_depth: depth - 1) ==
               {:error, :counter_too_large}
    end
  end

  test "bounded ETF paths charge pending siblings in wire order after changing direction" do
    for tip <- [1, 256, Bitwise.bsl(1, 512)] do
      tree =
        Enum.reduce(1..17, tip, fn n, child ->
          if rem(n, 3) == 0, do: {n, 0, child}, else: {n, child, 0}
        end)

      {:ok, stamp} = ITC.new({1, 0}, tree)
      bytes = ITC.encode(stamp)
      nodes = ITC.node_count(stamp)
      limit = Event.max_of(tree)
      opts = [max_nodes: nodes, max_depth: 17, max_counter: limit]
      short = binary_part(bytes, 0, byte_size(bytes) - 2)

      assert ITC.decode(bytes, opts) == {:ok, stamp}
      assert ITC.decode(bytes <> <<0>>, opts) == {:error, :malformed}
      assert ITC.decode(short, opts) == {:error, :malformed}

      assert ITC.decode(short, max_nodes: nodes - 1, max_counter: limit) ==
               {:error, :too_many_nodes}

      assert ITC.decode(short, max_depth: 16, max_counter: limit - 1) == {:error, :too_deep}

      assert ITC.decode(short, max_nodes: nodes - 1, max_counter: limit - 1) ==
               {:error, :counter_too_large}
    end
  end

  test "bounded ETF leaf pairs inherit their base and spend both child nodes" do
    for n <- [3, 255, 256, 2_147_483_647], {l, r} <- [{0, 255}, {255, 0}] do
      tree = {7, {n, l, r}, {0, 0, 1}}
      bytes = :erlang.term_to_binary({1, 0, tree})
      peak = 7 + n + 255

      assert ITC.decode(bytes, max_nodes: 8, max_depth: 2, max_counter: peak) == ITC.new(0, tree)
      assert ITC.decode(bytes, max_nodes: 7) == {:error, :too_many_nodes}

      assert ITC.decode(bytes, max_depth: 2, max_counter: peak - 1) ==
               {:error, :counter_too_large}

      assert ITC.decode(bytes, max_depth: 1, max_counter: 7 + n) == {:error, :too_deep}
      assert ITC.decode(bytes, max_depth: 1, max_counter: 6 + n) == {:error, :counter_too_large}

      reason = if l == 0, do: :too_many_nodes, else: :counter_too_large
      assert ITC.decode(bytes, max_nodes: 4, max_counter: peak - 1) == {:error, reason}
    end

    for tree <- [{3, 0, 0}, {3, 1, 2}] do
      bytes = :erlang.term_to_binary({1, 0, tree})
      assert ITC.decode(bytes, max_nodes: 4, max_depth: 1) == {:error, :invalid_event}
    end
  end

  test "bounded ETF paths retain the prefix's depth and counters when turning left" do
    for depth <- [6, 7, 32, 33], tip <- [1, 256] do
      left = Enum.reduce(1..depth, tip, fn _, child -> {3, child, 0} end)
      tree = {1, 0, {2, 0, left}}
      bytes = :erlang.term_to_binary({1, 0, tree})
      nodes = 2 * depth + 6
      limit = 3 + 3 * depth + tip
      opts = [max_nodes: nodes, max_depth: depth + 2, max_counter: limit]
      short = binary_part(bytes, 0, byte_size(bytes) - 1)

      assert ITC.decode(bytes, opts) == ITC.new(0, tree)
      assert ITC.decode(short, opts) == {:error, :malformed}
      assert ITC.decode(short, max_nodes: nodes - 1) == {:error, :too_many_nodes}
      assert ITC.decode(bytes, max_depth: depth + 1) == {:error, :too_deep}
      assert ITC.decode(bytes, max_depth: 2, max_counter: 6) == {:error, :too_deep}
      assert ITC.decode(bytes, max_nodes: 6, max_counter: 6) == {:error, :too_many_nodes}
      assert ITC.decode(bytes, max_nodes: 7, max_counter: 6) == {:error, :counter_too_large}
    end
  end

  test "bounded ETF left chains after a right prefix reject bad endings on a small heap" do
    prefix = :binary.copy(<<104, 3, 97, 1, 97, 0>>, 2)
    bases = :binary.copy(<<104, 3, 97, 1>>, 8_000)
    siblings = :binary.copy(<<97, 0>>, 8_000)
    bytes = <<131, 104, 3, 97, 1, 97, 0, prefix::binary, bases::binary, 97, 1, siblings::binary>>
    opts = [max_nodes: 16_006, max_depth: 8_002, max_counter: 8_003]

    assert_malformed_on_small_heap(bytes <> <<0>>, opts)
    assert_malformed_on_small_heap(binary_part(bytes, 0, byte_size(bytes) - 1), opts)
  end

  test "alternating ETF paths after a right prefix keep the outer sibling's limits" do
    {n, left, 0} = path = Enum.reduce(1..8, 1, fn _, child -> {1, {1, 0, child}, 0} end)
    tree = {1, 0, {2, 0, path}}
    bytes = :erlang.term_to_binary({1, 0, tree})

    assert ITC.decode(bytes, max_nodes: 38, max_depth: 18, max_counter: 20) == ITC.new(0, tree)
    assert ITC.decode(bytes, max_nodes: 37) == {:error, :too_many_nodes}
    assert ITC.decode(bytes, max_depth: 17) == {:error, :too_deep}
    assert ITC.decode(bytes, max_nodes: 38, max_counter: 19) == {:error, :counter_too_large}

    branch = {1, 0, {2, 0, {n, left, {0, 25, 0}}}}
    bytes = :erlang.term_to_binary({1, 0, branch})
    assert ITC.decode(bytes, max_nodes: 40, max_counter: 29) == ITC.new(0, branch)
    assert ITC.decode(bytes, max_nodes: 40, max_counter: 28) == {:error, :counter_too_large}
  end

  test "bounded ETF alternating paths after a right prefix reject bad endings on a small heap" do
    prefix = :binary.copy(<<104, 3, 97, 1, 97, 0>>, 2)
    pairs = :binary.copy(<<104, 3, 97, 1, 104, 3, 97, 1, 97, 0>>, 4_000)
    siblings = :binary.copy(<<97, 0>>, 4_000)
    bytes = <<131, 104, 3, 97, 1, 97, 0, prefix::binary, pairs::binary, 97, 1, siblings::binary>>
    opts = [max_nodes: 16_006, max_depth: 8_002, max_counter: 8_003]

    assert_malformed_on_small_heap(bytes <> <<0>>, opts)
    assert_malformed_on_small_heap(binary_part(bytes, 0, byte_size(bytes) - 1), opts)
  end

  test "bounded ETF paths validate the tip and restore each pending sibling's allowance" do
    wrap = fn tip ->
      Enum.reduce(1..8, tip, fn _, t -> {0, {1, 0, t}, 0} end)
    end

    opts = [max_depth: 17, max_nodes: 36, max_counter: 10]
    event = {1, wrap.(0), 8}
    assert ITC.decode(:erlang.term_to_binary({1, 0, event}), opts) == {:error, :invalid_event}

    valid = {1, wrap.(1), 10}
    bytes = :erlang.term_to_binary({1, 0, valid})
    assert ITC.decode(bytes, opts) == {:error, :counter_too_large}
    assert ITC.decode(bytes, max_depth: 17, max_counter: 11) == ITC.new(0, valid)
  end

  test "bounded ETF paths reject bad endings within a small process heap" do
    pairs = :binary.copy(<<104, 3, 97, 1, 104, 3, 97, 1, 97, 0>>, 4_000)
    siblings = :binary.copy(<<97, 0>>, 4_000)
    bytes = <<131, 104, 3, 97, 1, 97, 0, pairs::binary, 97, 1, siblings::binary>>
    opts = [max_nodes: 16_002, max_depth: 8_000, max_counter: 8_001]

    assert_malformed_on_small_heap(bytes <> <<0>>, opts)
    assert_malformed_on_small_heap(binary_part(bytes, 0, byte_size(bytes) - 1), opts)
  end

  test "ETF paths changing direction preserve the tip and check pending siblings" do
    for depth <- [32, 33], tip <- [1, 256] do
      tree =
        Enum.reduce(1..depth, tip, fn n, child ->
          if rem(n, 2) == 0, do: {1, child, 0}, else: {1, 0, child}
        end)

      {:ok, stamp} = ITC.new(0, tree)
      bytes = ITC.encode(stamp)
      assert ITC.decode(bytes) == {:ok, stamp}
      assert ITC.decode(bytes, max_counter: depth + tip) == {:ok, stamp}

      assert ITC.decode(bytes <> <<0>>, max_counter: depth + tip - 1) ==
               {:error, :counter_too_large}

      pending = binary_part(bytes, 0, byte_size(bytes) - 2)
      assert ITC.decode(pending) == {:error, :malformed}
      assert ITC.decode(pending <> <<98, 0::32>>) == {:error, :non_canonical}

      assert ITC.decode(pending <> <<98, 1_024::32>>, max_counter: depth + tip) ==
               {:error, :counter_too_large}
    end
  end

  test "ETF right branches check counters before a missing child and reject collapsed pairs" do
    branches = :binary.copy(<<104, 3, 97, 0, 97, 0>>, 6)

    prefix =
      <<131, 104, 3, 97, 1, 97, 0, branches::binary, 104, 3, 97, 2, 97, 0, 104, 3, 97, 3, 97, 0>>

    assert ITC.decode(prefix, max_counter: 4) == {:error, :counter_too_large}
    assert ITC.decode(prefix, max_counter: 5) == {:error, :malformed}
    assert ITC.decode(prefix <> <<97, 0>>) == {:error, :invalid_event}
    assert ITC.decode(prefix <> <<98, 1::32>>) == {:error, :non_canonical}
    assert ITC.decode(prefix <> <<97, 0, 0>>) == {:error, :malformed}
  end

  test "ETF left branches restore each sibling's allowance before checking the suffix" do
    tree = Enum.reduce(1..12, 1, fn n, left -> {n, left, 0} end)
    limit = Event.max_of(tree)

    for right <- [0, {0, 0, limit}, {0, limit, 0}] do
      {:ok, stamp} = ITC.new(0, {5, {0, tree, 0}, right})
      bytes = ITC.encode(stamp)
      assert ITC.decode(bytes, max_counter: limit + 5) == {:ok, stamp}
      assert ITC.decode(bytes, max_counter: :infinity) == {:ok, stamp}
      assert ITC.decode(bytes <> <<0>>, max_counter: limit + 4) == {:error, :counter_too_large}
      assert ITC.decode(bytes <> <<0>>, max_counter: limit + 5) == {:error, :malformed}
    end

    bytes = :erlang.term_to_binary({1, 0, {5, {0, tree, 0}, limit + 1}})
    assert ITC.decode(bytes <> <<0>>, max_counter: limit + 5) == {:error, :counter_too_large}
  end

  test "ETF left chains reject bad endings without building the pending branches" do
    bases = :binary.copy(<<104, 3, 97, 1>>, 8_000)
    zeros = :binary.copy(<<97, 0>>, 8_000)
    prefix = <<131, 104, 3, 97, 1, 97, 0, bases::binary, 97>>
    tree = prefix <> <<1>> <> zeros

    assert ITC.decode(prefix <> <<0>> <> zeros) == {:error, :invalid_event}
    assert ITC.decode(tree <> <<0>>, max_counter: 8_000) == {:error, :counter_too_large}

    for bytes <- [binary_part(tree, 0, byte_size(tree) - 1), tree <> <<97, 0>>] do
      assert_malformed_on_small_heap(bytes, [])
    end
  end

  test "mixed ETF branches reject impossible lengths without bypassing wider tags or limits" do
    left = Enum.reduce(1..1_500, 1, fn _, t -> {1, 0, t} end)
    right = Enum.reduce(1..1_500, 1, fn _, t -> {1, t, 0} end)
    {:ok, stamp} = ITC.new(0, {0, {0, left, 0}, {0, 0, right}})
    bytes = ITC.encode(stamp)

    for bad <- [binary_part(bytes, 0, byte_size(bytes) - 1), bytes <> <<97, 1>>] do
      assert_malformed_on_small_heap(bad, [])
      assert ITC.decode(bad, max_counter: 1_500) == {:error, :counter_too_large}
      assert ITC.decode(bad, max_depth: 100) == {:error, :too_deep}
      assert ITC.decode(bad, max_nodes: 100) == {:error, :too_many_nodes}
    end

    for n <- [256, Bitwise.bsl(1, 45)] do
      {:ok, wide} = ITC.new(0, {0, {0, left, 0}, n})
      assert ITC.decode(ITC.encode(wide)) == {:ok, wide}
    end
  end

  test "ETF signed bases enforce canonical tags and cumulative limits" do
    encode = fn n -> <<131, 104, 3, 97, 1, 97, 0, 104, 3, 98, n::signed-32, 97, 0, 97, 1>> end

    assert ITC.decode(encode.(-1)) == {:error, :invalid_event}
    assert ITC.decode(encode.(255)) == {:error, :non_canonical}

    for n <- [256, 2_147_483_647] do
      bytes = encode.(n)
      assert ITC.decode(bytes, max_counter: n + 1) == ITC.new(0, {n, 0, 1})
      assert ITC.decode(bytes <> <<0>>, max_counter: n) == {:error, :counter_too_large}
      assert ITC.decode(bytes <> <<0>>, max_counter: n + 1) == {:error, :malformed}
    end
  end

  test "ETF left leaves share the parent's counter limit without spending it" do
    for peak <- 1..8 do
      tree = Enum.reduce(1..8, 0, fn i, r -> {0, if(i == peak, do: 9, else: 1), r} end)
      {:ok, stamp} = ITC.new(0, {3, 0, tree})
      bytes = ITC.encode(stamp)
      assert ITC.decode(bytes, max_counter: 12) == {:ok, stamp}
      assert ITC.decode(bytes <> <<0>>, max_counter: 11) == {:error, :counter_too_large}
    end
  end

  test "ETF rejects a deep right chain with trailing bytes within a small process heap" do
    for {base, left, leaf} <- [{1, 0, 1}, {0, 1, 0}] do
      branches = :binary.copy(<<104, 3, 97, base, 97, left>>, 8_000)
      bytes = <<131, 104, 3, 97, 1, 97, 0, branches::binary, 97, leaf, 0>>

      {pid, ref} =
        spawn_monitor(fn ->
          Process.flag(:max_heap_size, %{size: 20_000, kill: true, error_logger: false})
          exit(ITC.decode(bytes))
        end)

      assert_receive {:DOWN, ^ref, :process, ^pid, {:error, :malformed}}, 5_000
    end
  end

  test "ETF rejects an incomplete sibling before retaining the preceding deep tree" do
    chain = :binary.copy(<<104, 3, 97, 1, 97, 0>>, 8_000)
    left = <<131, 104, 3, 97, 1, 97, 0, 104, 3, 97, 2, chain::binary, 97, 1>>
    short = left <> <<104, 3, 97, 0, 97, 0, 97>>

    assert ITC.decode(short, max_counter: 8_002) == {:error, :counter_too_large}

    for bytes <- [short, short <> <<1, 0>>] do
      assert_malformed_on_small_heap(bytes, max_counter: 8_003)
    end
  end

  test "node counting and compact encoding reject invalid descendants" do
    for stamp <- [
          %ITC{id: {1, {0, 0}}, event: 0},
          %ITC{id: {0, 2}, event: 0},
          %ITC{id: 1, event: {0, {1, 0, 0}, 0}},
          %ITC{id: 1, event: {0, {1, 0, 2}, {2, 0, 1}}},
          %ITC{id: 1, event: {0, 0, {1.0, 0, 1}}}
        ] do
      assert_raise ArgumentError, fn -> ITC.node_count(stamp) end
      assert_raise ArgumentError, fn -> ITC.encode_compact(stamp) end
    end
  end

  test "wire errors keep precedence over invalid trees and noncanonical tags" do
    # An unnormalized id and event, followed by optional trailing data.
    etf = :erlang.term_to_binary({1, {1, 1}, {0, 0, 0}})
    compact = <<3::2, 1::3, 1::3, 0::3, 8::4, 0::1>>

    for {decode, data} <- [{&ITC.decode/2, etf}, {&ITC.decode_compact/2, compact}] do
      assert decode.(data, []) == {:error, :invalid_id}
      assert decode.(data <> <<0>>, []) == {:error, :malformed}
      assert decode.(data, max_nodes: 3) == {:error, :too_many_nodes}
    end

    # A general tag for two scalar zeros is both non-canonical and unnormalized.
    assert ITC.decode_compact(<<1::3, 2::3, 8::4, 8::4>>) == {:error, :invalid_event}

    assert ITC.decode(<<131, 104, 3, 97, 1, 98, 1::32, 98, -1::32>>) ==
             {:error, :invalid_event}
  end

  test "splitting long one-sided runs preserves ownership through turns" do
    left = fn id -> {id, 0} end
    right = fn id -> {0, id} end

    for {inner, outer} <- [{left, right}, {right, left}] do
      path = fn tip ->
        turn = Enum.reduce(1..63, tip, fn _, id -> inner.(id) end)
        Enum.reduce(1..64, turn, fn _, id -> outer.(id) end)
      end

      id = path.(1)
      {a, b} = Id.split(id)
      assert a == path.({1, 0})
      assert b == path.({0, 1})
      assert Id.sum(a, b) == {:ok, id}

      for invalid <- [{0, 0}, {1, 1}, 2] do
        assert_raise ArgumentError, fn -> Id.split(path.(invalid)) end
      end
    end
  end

  test "complementary halves still require a valid disjoint sum on the other side" do
    for pair <- [fn a, b -> {a, b} end, fn a, b -> {b, a} end] do
      a = pair.({1, 0}, 1)
      b = pair.({0, 1}, 0)
      assert Id.sum(a, b) == {:ok, 1}
      assert Id.sum(b, a) == {:ok, 1}
      assert Id.sum(a, pair.({0, {0, 1}}, 0)) == {:ok, pair.({1, {0, 1}}, 1)}
      assert Id.sum(a, pair.({1, 0}, 0)) == {:error, :overlapping_ids}

      for bad <- [{0, 0}, {1, 1}, {0, {1, 1}}, {:bad}] do
        assert_raise ArgumentError, fn -> Id.sum(a, pair.(bad, 0)) end
        assert_raise ArgumentError, fn -> Id.sum(pair.(bad, 0), a) end
      end
    end
  end

  test "overlap and split still check ownership in unvisited branches" do
    malformed = {1, {0, {1, 1}}}
    assert_raise ArgumentError, fn -> Id.split(malformed) end
    assert_raise ArgumentError, fn -> Id.sum(malformed, {1, 0}) end
    assert_raise ArgumentError, fn -> Id.sum({1, 0}, malformed) end
    assert_raise ArgumentError, fn -> Id.sum({0, 1}, {0, 0}) end
  end

  test "full ownership collapses a normalized history but rejects invalid scalar halves" do
    wide = Bitwise.bsl(1, 512)

    for tree <- [{wide, 0, {3, 4, 0}}, {wide, {3, 0, 4}, 0}] do
      assert Event.max_of(tree) == wide + 7
      assert Event.fill(1, tree) == wide + 7
    end

    for bad <- [0, -1, 1.0, :bad, {1, 0, 0}], tree <- [{2, 0, bad}, {2, bad, 0}] do
      assert_raise ArgumentError, fn -> Event.fill(1, tree) end
    end
  end

  test "fill checks both collapsed and untouched histories" do
    for invalid <- [{0, 0, 0}, {0, 1, 2}, {0, 0, -1}, {0, 0, :bad}],
        id <- [0, 1, {0, 1}, {1, 0}] do
      history = {0, invalid, 1}
      assert_raise ArgumentError, fn -> Event.fill(id, history) end
      assert_raise ArgumentError, fn -> Event.grow(id, history) end
    end
  end

  test "invalid stamps take precedence over early comparison and ownership results" do
    owner = ITC.seed()
    bad_history = %ITC{id: 1, event: {0, 1, {0, 0, 0}}}
    bad_owner = %ITC{id: {0, {1, 1}}, event: 0}

    for bad <- [bad_history, bad_owner], {a, b} <- [{bad, owner}, {owner, bad}] do
      assert_raise ArgumentError, fn -> ITC.leq?(a, b) end
      assert_raise ArgumentError, fn -> ITC.relation(a, b) end
      assert_raise ArgumentError, fn -> ITC.join(a, b) end
      assert_raise ArgumentError, fn -> ITC.sync(a, b) end
      assert_raise ArgumentError, fn -> ITC.receive_event(a, b) end
    end

    {message, _} = ITC.peek(owner)
    assert_raise ArgumentError, fn -> ITC.receive_event(bad_owner, message) end
    assert_raise ArgumentError, fn -> ITC.receive_event(owner, %{bad_history | id: 0}) end
  end

  test "stamp operations reject invalid history instead of reporting false progress" do
    for stamp <- [
          %ITC{id: {0, 1}, event: {0, 0, {0, 1, 1}}},
          %ITC{id: {1, 1}, event: 0},
          %ITC{id: 1, event: -1}
        ],
        operation <- [
          &ITC.event/1,
          &ITC.fork/1,
          &ITC.peek/1,
          &ITC.encode/1,
          &ITC.encode_compact/1,
          &ITC.node_count/1,
          &ITC.to_tuple/1,
          &ITC.join(&1, ITC.seed()),
          &ITC.leq?(&1, ITC.seed()),
          &ITC.relation(&1, &1)
        ] do
      assert_raise ArgumentError, fn -> operation.(stamp) end
    end
  end

  test "tree operations reject malformed values instead of returning success" do
    for operation <- [
          fn -> Id.norm(:foo) end,
          fn -> Id.normalize({1, 2}) end,
          fn -> Id.split({1, 1}) end,
          fn -> Id.sum(2, 0) end,
          fn -> Id.node_count("junk") end,
          fn -> Event.norm(-3) end,
          fn -> Event.normalize({-1, 0, 1}) end,
          fn -> Event.node_count("junk") end,
          fn -> Event.min_of({1, 2, 3}) end,
          fn -> Event.max_of({0, -1, 0}) end,
          fn -> Event.lift({0, :bad, 0}, 1) end,
          fn -> Event.join(0, {0, 1, 1}) end,
          fn -> Event.leq?(0, {0, 1, 1}) end,
          fn -> Event.relation(0, {0, 1, 1}) end,
          fn -> Event.fill(0, {0, 1, 1}) end
        ] do
      assert_raise ArgumentError, operation
    end
  end

  test "normalization and arithmetic retain their valid raw-tree and offset behavior" do
    assert Id.norm(0) == 0
    assert Id.norm(1) == 1
    assert Id.normalize({{1, 1}, {0, 0}}) == {1, 0}
    assert Event.normalize({1, {0, 2, 2}, {3, 0, 0}}) == {3, 0, 1}
    assert Event.min_of(0) == 0
    assert Event.min_of({3, 0, 2}) == 3
    assert Event.max_of({2, 3, 4}) == 6
    assert Event.fill(1, 5) == 5
    assert Event.lift({2, 0, 1}, -3) == {-1, 0, 1}
    assert Event.sink(2, 3) == -1
    assert Event.lift({2, 0, 1}, 0) == {2, 0, 1}
  end

  test "normalization propagates a collapsed child through unchanged siblings" do
    assert Id.normalize({{1, 0}, {{0, 0}, 0}}) == {{1, 0}, 0}
    assert Id.normalize({{{1, 1}, 1}, 1}) == 1
    assert Event.normalize({4, {0, 2, 2}, {3, 0, 1}}) == {6, 0, {1, 0, 1}}
    assert Event.normalize({4, 0, {0, 0, 0}}) == 4
    assert_raise ArgumentError, fn -> Id.normalize({{1, 0}, {nil, 0}}) end
    assert_raise ArgumentError, fn -> Event.normalize({0, {0, 1, 0}, {0, 0, nil}}) end
  end

  test "signed shifts preserve raw subtrees and check both halves even for a zero offset" do
    raw = {2, {1, 4, 4}, {3, 0, 0}}
    assert Event.lift(raw, -5) == {-3, {1, 4, 4}, {3, 0, 0}}
    assert Event.sink(raw, -5) == {7, {1, 4, 4}, {3, 0, 0}}

    for shift <- [&Event.lift/2, &Event.sink/2],
        bad <- [{0, {1, 0, -1}, 0}, {0, 0, {1, 1.0, 0}}, {0, {0, 0, 0}, {0, 1}}] do
      assert_raise ArgumentError, fn -> shift.(bad, 0) end
    end
  end

  test "grow enforces ownership and the fill precondition" do
    for {id, event} <- [{0, 5}, {1, {0, 1, 0}}, {{1, 0}, {0, {0, 1, 0}, 0}}] do
      assert_raise ArgumentError, fn -> Event.grow(id, event) end
    end

    assert Event.grow(1, 5) == {6, 0}
    assert Event.grow({{1, 0}, 1}, {0, {0, 1, 0}, 0}) == {{0, {0, 1, 0}, 1}, 1}
  end

  test "sync reports overlapping ownership" do
    assert ITC.sync(ITC.seed(), ITC.seed()) == {:error, :overlapping_ids}
  end

  test "compact encoding and decoding match pinned external Erlang vectors" do
    {vectors, []} = Code.eval_file(Path.join(__DIR__, "fixtures/compact_vectors.exs"))

    for {tuple, bits} <- vectors do
      {:ok, stamp} = ITC.from_tuple(tuple)
      assert ITC.encode_compact(stamp, pad: false) == bits
      assert ITC.decode_compact(bits, max_counter: :infinity) == {:ok, stamp}
    end
  end

  test "unchanged fill shares history instead of retaining a fresh tree per call" do
    {id, event} =
      Enum.reduce(1..11, {{1, 0}, {0, 1, 0}}, fn _, {id, event} ->
        {{id, id}, {0, event, event}}
      end)

    {pid, ref} =
      spawn_monitor(fn ->
        Process.flag(:max_heap_size, %{size: 1_000_000, kill: true, error_logger: false})
        copies = for _ <- 1..200, do: Event.fill(id, event)
        true = Enum.all?(copies, &(&1 == event))
        exit({:result, length(copies)})
      end)

    assert_receive {:DOWN, ^ref, :process, ^pid, {:result, 200}}, 5_000
  end

  @tag timeout: 10_000
  test "comparison and join handle a single change at the end of a deep history" do
    # Rechecking the whole subtree at each level makes this case quadratic.
    {id, event} =
      Enum.reduce(1..60_000, {1, 1}, fn _, {i, e} -> {{0, i}, {0, 0, e}} end)

    {:ok, owner} = ITC.new(id, event)
    {earlier, _} = ITC.peek(owner)
    {later, _} = ITC.send_event(owner)
    assert ITC.relation(earlier, later) == :lt
    assert {:ok, ^later} = ITC.join(earlier, later)
    assert {:ok, ^later} = ITC.join(later, earlier)
  end

  test "dominance at a wide base includes equality and still checks both histories" do
    n = Bitwise.bsl(1, 65_536)
    upper = {n, {0, 0, 1}, 0}
    lower = {2, 0, {0, n - 2, 0}}
    crossing = {2, 0, {0, n - 1, 0}}

    assert Event.relation(lower, upper) == :lt
    assert Event.relation(upper, lower) == :gt
    assert Event.leq?(lower, upper)
    refute Event.leq?(upper, lower)
    assert Event.join(lower, upper) == upper
    assert Event.join(upper, lower) == upper
    assert Event.relation(crossing, upper) == :concurrent
    assert Event.join(crossing, upper) == {n, {0, 0, 1}, {0, 1, 0}}

    for invalid <- [{n, 0, {0, 0, 0}}, {0, {1, 2, 3}, 0}],
        operation <- [&Event.join/2, &Event.relation/2, &Event.leq?/2] do
      assert_raise ArgumentError, fn -> operation.(invalid, lower) end
      assert_raise ArgumentError, fn -> operation.(lower, invalid) end
    end
  end

  test "dominated join shares existing subtrees instead of rebuilding them per call" do
    {dominant, dominated} =
      Enum.reduce(1..11, {{0, 2, 0}, {0, 1, 0}}, fn _, {hi, lo} ->
        {{0, hi, hi}, {0, lo, lo}}
      end)

    for winner <- [dominant, Event.lift(dominated, 1)],
        {a, b} <- [{winner, dominated}, {dominated, winner}] do
      {pid, ref} =
        spawn_monitor(fn ->
          Process.flag(:max_heap_size, %{size: 1_000_000, kill: true, error_logger: false})
          copies = for _ <- 1..200, do: Event.join(a, b)
          true = Enum.all?(copies, &(&1 == winner))
          exit({:result, length(copies)})
        end)

      assert_receive {:DOWN, ^ref, :process, ^pid, {:result, 200}}, 5_000
    end
  end

  test "constructors remain unbounded while decoders apply explicit resource limits" do
    counter = Bitwise.bsl(1, 100_000)
    assert {:ok, stamp} = ITC.from_tuple({1, counter})
    assert ITC.valid?(stamp)

    for {encode, decode} <- codecs() do
      bytes = encode.(stamp)
      assert decode.(bytes, []) == {:error, :counter_too_large}
      assert decode.(bytes, max_counter: :infinity) == {:ok, stamp}
    end
  end

  test "unbounded decoding avoids retaining a wide counter at each ancestor" do
    # Each pending right sibling would keep the parent's cumulative offset alive.
    branch = Enum.reduce(1..2_000, 1, fn _, e -> {1, e, {0, 0, 1}} end)
    {:ok, stamp} = ITC.new(0, {Bitwise.bsl(1, 48_000), branch, 0})

    for {encode, decode} <- codecs() do
      bytes = encode.(stamp)

      {pid, ref} =
        spawn_monitor(fn ->
          Process.flag(:max_heap_size, %{size: 1_000_000, kill: true, error_logger: false})
          {:ok, ^stamp} = decode.(bytes, max_counter: :infinity)
        end)

      assert_receive {:DOWN, ^ref, :process, ^pid, :normal}, 5_000
    end
  end

  test "wide finite limits bound deep paths without spending a sibling's allowance" do
    base = Bitwise.bsl(1, 48_000)
    depth = 2_000
    left = Enum.reduce(1..depth, 1, fn _, e -> {1, e, {0, 0, 1}} end)
    right = Enum.reduce(1..depth, 1, fn _, e -> {1, {0, 0, 1}, e} end)
    limit = base + depth + 2

    for branch <- [left, right], {encode, decode} <- codecs() do
      # Only the final sibling exceeds the smaller limit.
      {:ok, stamp} = ITC.new(0, {base, branch, {0, 0, depth + 2}})
      bytes = encode.(stamp)

      {pid, ref} =
        spawn_monitor(fn ->
          Process.flag(:max_heap_size, %{size: 1_000_000, kill: true, error_logger: false})
          {:ok, ^stamp} = decode.(bytes, max_counter: limit)
          {:error, :counter_too_large} = decode.(bytes, max_counter: limit - 1)
        end)

      assert_receive {:DOWN, ^ref, :process, ^pid, reason}, 5_000
      assert reason == :normal
    end
  end

  test "limits wider than the input preserve structural checks and malformed endings" do
    tree = Enum.reduce(1..64, 1, fn _, t -> {1, t, 0} end)
    {:ok, stamp} = ITC.new(0, tree)

    for {encode, decode} <- codecs() do
      bytes = encode.(stamp)
      opts = [max_counter: Bitwise.bsl(1, 64_000)]
      assert decode.(bytes, opts) == {:ok, stamp}
      assert decode.(bytes <> <<0>>, opts) == {:error, :malformed}
      assert decode.(bytes, [max_nodes: 129] ++ opts) == {:error, :too_many_nodes}
      assert decode.(bytes, [max_depth: 63] ++ opts) == {:error, :too_deep}
    end
  end

  test "a wide cumulative overflow takes precedence over the next child budget" do
    base = Bitwise.bsl(1, 48_000)
    {:ok, stamp} = ITC.new(0, {base, {0, 0, 1}, {2, {0, 0, 1}, 1}})

    for {encode, decode} <- codecs() do
      bytes = encode.(stamp)
      # Six nodes allow the right branch's base but neither of its children.
      assert decode.(bytes, max_nodes: 6, max_counter: base + 1) == {:error, :counter_too_large}
      assert decode.(bytes, max_nodes: 6, max_counter: base + 2) == {:error, :too_many_nodes}
    end

    # The compact decoder counts the implicit zero child before reading the base.
    {:ok, implicit} = ITC.new(0, {base, {0, 0, 1}, {2, 0, 1}})
    opts = [max_nodes: 6, max_counter: base + 1]
    assert ITC.decode_compact(ITC.encode_compact(implicit), opts) == {:error, :too_many_nodes}
    assert ITC.decode(ITC.encode(implicit), opts) == {:error, :counter_too_large}
  end

  test "standalone ETF counters enforce both the significant width and the exact limit" do
    for width <- [248, 256, 2_032, 2_040, 48_000] do
      first = Bitwise.bsl(1, width)
      {:ok, stamp} = ITC.new(0, first + 1)
      bytes = ITC.encode(stamp)
      assert ITC.decode(bytes, max_counter: first - 1) == {:error, :counter_too_large}
      assert ITC.decode(bytes, max_counter: first) == {:error, :counter_too_large}
      assert ITC.decode(bytes, max_counter: first + 1) == {:ok, stamp}
    end

    padded = <<131, 104, 3, 97, 1, 97, 0, 110, 40, 0, 1, 0::size(39 * 8)>>
    assert ITC.decode(padded, max_counter: 1) == {:error, :non_canonical}
    assert ITC.decode(padded, max_counter: 0) == {:error, :counter_too_large}
  end

  test "finite limits accept exact totals and reject overflow across long borrows" do
    for width <- [255, 256, 257, 512, 2_048, 48_000], {encode, decode} <- codecs() do
      limit = Bitwise.bsl(1, width)
      {:ok, stamp} = ITC.new(0, {1, {0, 0, limit - 1}, limit - 2})
      bytes = encode.(stamp)
      assert decode.(bytes, max_counter: limit) == {:ok, stamp}
      assert decode.(bytes, max_counter: limit - 1) == {:error, :counter_too_large}

      {:ok, excess} = ITC.new(0, {1, 0, limit})
      assert decode.(encode.(excess), max_counter: limit) == {:error, :counter_too_large}
    end
  end

  test "small branch deductions preserve exact limits for wide descendants and siblings" do
    digit = Bitwise.bsl(1, 256)
    limit = digit * digit

    for {encode, decode} <- codecs(), second <- [1, digit - 1, digit, limit - digit] do
      remaining = limit - (digit - 1) - second
      left = {digit - 1, 0, {second, 0, remaining}}
      {:ok, stamp} = ITC.new(0, {0, left, {0, 0, limit}})
      assert decode.(encode.(stamp), max_counter: limit) == {:ok, stamp}

      {:ok, excess} = ITC.new(0, {digit - 1, 0, {second, 0, remaining + 1}})
      assert decode.(encode.(excess), max_counter: limit) == {:error, :counter_too_large}
    end
  end

  test "small branches do not repeat a long borrow for every sibling" do
    tree = Enum.reduce(1..512, 0, fn _, tail -> {0, {1, 0, {0, 0, 1}}, tail} end)
    {:ok, stamp} = ITC.new(0, tree)

    for {encode, decode} <- codecs() do
      bytes = encode.(stamp)

      [short, long] =
        for width <- [1_024, 64_000] do
          limit = Bitwise.bsl(1, width)
          {:reductions, before} = Process.info(self(), :reductions)
          {:ok, ^stamp} = decode.(bytes, max_counter: limit)
          {:reductions, total} = Process.info(self(), :reductions)
          total - before
        end

      assert long < 4 * short
    end
  end

  test "small leaves do not repeat a long borrow for every sibling" do
    spine = Enum.reduce(1..4_000, 0, fn _, tail -> {0, 1, tail} end)
    {:ok, stamp} = ITC.new(0, spine)

    for {encode, decode} <- codecs() do
      bytes = encode.(stamp)

      # Compare work on the same tree without depending on wall-clock timing.
      [short, long] =
        for width <- [1_024, 64_000] do
          limit = Bitwise.bsl(1, width)
          {:reductions, before} = Process.info(self(), :reductions)
          {:ok, ^stamp} = decode.(bytes, max_counter: limit)
          {:reductions, total} = Process.info(self(), :reductions)
          total - before
        end

      assert long < 4 * short
    end
  end

  test "leaves respect the exact remaining allowance after a wide base" do
    limit = Bitwise.bsl(1, 1_024)
    high = Bitwise.bsl(1, 512)

    for {encode, decode} <- codecs(), remaining <- [1, high - 1, high, high + 1, 2 * high] do
      base = limit - remaining
      smaller = remaining - 1
      {:ok, exact} = ITC.new(0, {base, {0, 0, remaining}, smaller})
      {:ok, excess} = ITC.new(0, {base, 0, remaining + 1})
      assert decode.(encode.(exact), max_counter: limit) == {:ok, exact}
      assert decode.(encode.(excess), max_counter: limit) == {:error, :counter_too_large}
    end
  end

  test "a leaf exceeding an exhausted allowance fails before its sibling is read" do
    limit = Bitwise.bsl(1, 1_024)
    {:ok, stamp} = ITC.new(0, {limit, 1, {0, 1, 0}})

    for {encode, decode} <- codecs() do
      assert decode.(encode.(stamp), max_counter: limit, max_nodes: 3) ==
               {:error, :counter_too_large}
    end
  end

  test "invalid ETF bases cannot change the following sibling's counter" do
    for base <- [3, Bitwise.bsl(1, 48_000)] do
      bytes = :erlang.term_to_binary({1, 0, {base, {-1, 0, 1}, 1}})
      assert ITC.decode(bytes, max_counter: base + 1) == {:error, :invalid_event}
    end
  end

  test "decoder node budgets count explicit and implicit leaves across both trees" do
    for {id, id_nodes} <- [{0, 1}, {1, 1}, {{0, 1}, 3}, {{1, 0}, 3}, {{{0, 1}, {1, 0}}, 7}],
        {event, event_nodes} <- [
          {0, 1},
          {{0, 0, 1}, 3},
          {{0, 1, 0}, 3},
          {{0, {0, 1, 0}, {0, 0, 1}}, 7},
          {{2, 0, 3}, 3},
          {{2, 3, 0}, 3},
          {{2, {0, 1, 0}, {0, 0, 1}}, 7}
        ],
        {encode, decode} <- codecs() do
      {:ok, stamp} = ITC.new(id, event)
      bytes = encode.(stamp)
      nodes = id_nodes + event_nodes
      assert decode.(bytes, max_nodes: nodes) == {:ok, stamp}
      assert decode.(bytes, max_nodes: nodes - 1) == {:error, :too_many_nodes}
      assert decode.(bytes, max_nodes: :infinity, max_depth: :infinity) == {:ok, stamp}
    end
  end

  test "large node allowances preserve depth, counter and truncation errors" do
    huge = Bitwise.bsl(1, 64_000)
    id = Enum.reduce(1..128, 1, fn _, child -> {0, child} end)
    event = Enum.reduce(1..128, 1, fn _, child -> {256, 0, child} end)
    {:ok, stamp} = ITC.new(id, event)

    for {encode, decode} <- codecs() do
      bytes = encode.(stamp)
      assert decode.(bytes, max_nodes: huge, max_depth: 128) == {:ok, stamp}
      assert decode.(bytes, max_nodes: huge, max_depth: 127) == {:error, :too_deep}
      assert decode.(bytes, max_nodes: huge, max_counter: 32_768) == {:error, :counter_too_large}
      assert decode.(<<>>, max_nodes: huge) == {:error, :malformed}
      short = binary_part(bytes, 0, byte_size(bytes) - 1)
      assert decode.(short, max_nodes: huge) == {:error, :malformed}
    end

    assert ITC.decode_compact(<<1::2>>, max_nodes: huge) == {:error, :malformed}
    assert ITC.decode_compact(<<1::2>>, max_nodes: 2) == {:error, :too_many_nodes}
  end

  test "decoder depth budgets use root depth zero for each tree" do
    for {encode, decode} <- codecs() do
      {:ok, stamp} = ITC.new({0, {0, {0, 1}}}, {2, 0, 3})
      bytes = encode.(stamp)
      assert decode.(bytes, max_depth: 3) == {:ok, stamp}
      assert decode.(bytes, max_depth: 2) == {:error, :too_deep}
      assert decode.(encode.(ITC.seed()), max_depth: 0, max_nodes: 2) == {:ok, ITC.seed()}
      assert decode.(encode.(ITC.seed()), max_nodes: 0) == {:error, :too_many_nodes}

      assert_raise ArgumentError,
                   ~r/^:max_depth must be a non-negative integer or :infinity, got: -1$/,
                   fn -> decode.(bytes, max_depth: -1) end

      assert_raise ArgumentError,
                   ~r/^:max_nodes must be a non-negative integer or :infinity, got: 1\.0$/,
                   fn -> decode.(bytes, max_nodes: 1.0) end
    end
  end

  test "both decoders validate structural limits in the same order before parsing" do
    for {encode, decode} <- codecs() do
      {:ok, stamp} = ITC.new({0, 1}, 0)
      bytes = encode.(stamp)

      for opts <- [[max_nodes: 4, max_depth: 1], [max_depth: 1, max_nodes: 4]] do
        assert decode.(bytes, opts) == {:ok, stamp}
        assert decode.(bytes, Keyword.put(opts, :max_depth, 0)) == {:error, :too_deep}
        assert decode.(bytes, Keyword.put(opts, :max_nodes, 3)) == {:error, :too_many_nodes}
        assert_raise ArgumentError, fn -> decode.(bytes, opts ++ [max_nodes: 4]) end
      end

      assert_raise ArgumentError, ~r/^:max_nodes /, fn ->
        decode.(<<>>, max_depth: -1, max_nodes: -1)
      end

      assert_raise ArgumentError, fn -> decode.(bytes, max_depth: 1, max_depth: 1) end
      assert_raise ArgumentError, fn -> decode.(bytes, max_nodes: 4, depth: 1) end
    end
  end

  test "ETF checks branch, base and children in wire order under competing limits" do
    for base <- [255, 256, 2_147_483_647] do
      {:ok, stamp} = ITC.new(0, {base, 0, 1})
      bytes = ITC.encode(stamp)
      assert ITC.decode(bytes, max_nodes: 4, max_depth: 1, max_counter: base + 1) == {:ok, stamp}
      assert ITC.decode(bytes, max_nodes: 1, max_counter: 0) == {:error, :too_many_nodes}

      assert ITC.decode(bytes, max_nodes: 2, max_counter: base - 1) ==
               {:error, :counter_too_large}

      assert ITC.decode(bytes, max_nodes: 2, max_depth: 0) == {:error, :too_deep}
      assert ITC.decode(bytes, max_nodes: 3, max_counter: base) == {:error, :too_many_nodes}
      assert ITC.decode(bytes, max_nodes: 4, max_counter: base) == {:error, :counter_too_large}
    end

    noncanonical = <<131, 104, 3, 97, 1, 97, 0, 104, 3, 98, 255::32, 97, 0, 97, 1>>
    assert ITC.decode(noncanonical, max_nodes: 4) == {:error, :non_canonical}
  end

  test "ETF budgets include the depth above a nested chain and its pending sibling" do
    left = Enum.reduce(1..32, 1, fn _, child -> {1, 0, child} end)
    {:ok, stamp} = ITC.new({1, 0}, {0, left, {0, 0, 34}})
    bytes = ITC.encode(stamp)
    nodes = ITC.node_count(stamp)

    assert ITC.decode(bytes, max_nodes: nodes, max_depth: 33, max_counter: 34) == {:ok, stamp}
    assert ITC.decode(bytes, max_nodes: nodes, max_depth: 32) == {:error, :too_deep}
    assert ITC.decode(bytes, max_nodes: nodes - 1, max_counter: 33) == {:error, :too_many_nodes}
    assert ITC.decode(bytes, max_nodes: nodes, max_counter: 33) == {:error, :counter_too_large}
  end

  test "compact limits check a short left leaf before the right subtree" do
    {:ok, stamp} = ITC.new(0, {0, 3, {0, 0, 1}})
    bits = ITC.encode_compact(stamp, pad: false)

    assert ITC.decode_compact(bits, max_depth: 0, max_counter: 2) == {:error, :too_deep}
    assert ITC.decode_compact(bits, max_nodes: 2, max_counter: 2) == {:error, :too_many_nodes}
    assert ITC.decode_compact(bits, max_nodes: 3, max_counter: 2) == {:error, :counter_too_large}
    assert ITC.decode_compact(bits, max_nodes: 3, max_counter: 3) == {:error, :too_many_nodes}
    assert ITC.decode_compact(bits, max_nodes: 6, max_depth: 2, max_counter: 3) == {:ok, stamp}
  end

  test "compact chains preserve alternating sides, implicit nodes and final padding" do
    for bases <- [[0], [1, 2, 3]] do
      tree =
        Enum.reduce(1..67, {0, 0, 256}, fn i, child ->
          n = Enum.at(bases, rem(i, length(bases)))
          if rem(i, 2) == 0, do: {n, 0, child}, else: {n, child, 0}
        end)

      {:ok, stamp} = ITC.new(0, tree)
      nodes = ITC.node_count(stamp)
      max = Event.max_of(tree)
      opts = [max_depth: 68, max_nodes: nodes, max_counter: max]

      for pad <- [true, false] do
        bits = ITC.encode_compact(stamp, pad: pad)
        trailing = <<bits::bitstring, 0::8>>
        assert ITC.decode_compact(bits, opts) == {:ok, stamp}
        assert ITC.decode_compact(trailing, opts) == {:error, :malformed}
        assert ITC.decode_compact(trailing, max_counter: max - 1) == {:error, :counter_too_large}
        assert ITC.decode_compact(trailing, max_nodes: nodes - 1) == {:error, :too_many_nodes}
        assert ITC.decode_compact(trailing, max_depth: 67) == {:error, :too_deep}
      end
    end
  end

  test "compact sibling chains keep independent limits and validate the final branch" do
    tree = Enum.reduce(1..32, {0, 0, 2}, fn i, child -> {0, rem(i, 3) + 1, child} end)
    bits = ITC.Spec.encode({0, tree})
    opts = [max_nodes: 68, max_depth: 33, max_counter: 3]

    assert ITC.decode_compact(bits, opts) == ITC.new(0, tree)
    assert ITC.decode_compact(bits, max_counter: 2) == {:error, :counter_too_large}
    assert ITC.decode_compact(bits, max_depth: 32) == {:error, :too_deep}
    assert ITC.decode_compact(bits, max_nodes: 67) == {:error, :too_many_nodes}
    assert ITC.decode_compact(bits, max_depth: 32, max_nodes: 65) == {:error, :too_many_nodes}
    assert ITC.decode_compact(bits, max_depth: 32, max_nodes: 66) == {:error, :too_deep}

    chain = for _ <- 1..32, into: <<>>, do: <<2::3, 2::2, 3::2>>
    prefix = <<0::3, chain::bitstring>>
    assert ITC.decode_compact(prefix) == {:error, :malformed}
    assert ITC.decode_compact(<<prefix::bitstring, 2::2, 0::2>>) == {:error, :non_canonical}
    assert ITC.decode_compact(<<prefix::bitstring, 2::2, 1::2>>) == {:error, :invalid_event}
  end

  test "compact trailing data is rejected before retaining a long chain" do
    for branch <- [<<0::3>>, <<2::3, 2::2, 1::2>>, <<0b0110::4, 1::1, 2::2, 1::2>>] do
      chain = for _ <- 1..8_000, into: <<>>, do: branch
      bits = <<1::3, chain::bitstring, 9::4, 0::8>>

      {pid, ref} =
        spawn_monitor(fn ->
          Process.flag(:max_heap_size, %{size: 20_000, kill: true, error_logger: false})
          exit(ITC.decode_compact(bits))
        end)

      assert_receive {:DOWN, ^ref, :process, ^pid, {:error, :malformed}}, 5_000
    end
  end

  test "an explicit zero base in a compact chain cannot hide a later limit error" do
    for zero <- 1..6 do
      chain =
        for i <- 1..24, into: <<>> do
          n = if i == zero, do: 0, else: 1
          <<0b01100::5, 2::2, n::2>>
        end

      bits = <<1::3, chain::bitstring, 9::4>>

      assert ITC.decode_compact(bits, max_counter: 24) == {:error, :non_canonical}
      assert ITC.decode_compact(bits, max_counter: 23) == {:error, :counter_too_large}
      assert ITC.decode_compact(bits, max_nodes: 49) == {:error, :too_many_nodes}
    end
  end

  test "compact chains stop at a partial node allowance before reading the next base" do
    tree = Enum.reduce(1..32, 1, fn _, t -> {2, 0, t} end)
    bits = ITC.Spec.encode({0, tree})

    for depth <- [0, 1, 2, 3, 4, 5, 6, 7, 31] do
      nodes = 1 + 2 * depth
      counter = 2 * depth

      assert ITC.decode_compact(bits, max_nodes: nodes + 1, max_counter: counter) ==
               {:error, :too_many_nodes}

      assert ITC.decode_compact(bits, max_depth: depth, max_nodes: nodes + 1) ==
               {:error, :too_deep}

      assert ITC.decode_compact(bits, max_nodes: nodes + 2, max_counter: counter) ==
               {:error, :counter_too_large}
    end
  end

  test "compact budgets reject before constructing a deep tree" do
    bits = <<:binary.copy(<<0b01010101>>, 25_000)::binary, 0b001::3, 0b1000::4>>

    for {opts, reason} <- [{[max_depth: 64], :too_deep}, {[max_nodes: 64], :too_many_nodes}] do
      {pid, ref} =
        spawn_monitor(fn ->
          Process.flag(:max_heap_size, %{size: 100_000, kill: true, error_logger: false})
          exit({:result, ITC.decode_compact(bits, opts)})
        end)

      assert_receive {:DOWN, ^ref, :process, ^pid, {:result, {:error, ^reason}}}, 5_000
    end
  end

  test "ETF budgets and structural tags reject before constructing large heap terms" do
    deep_etf =
      <<131, 104, 3, 97, 1, :binary.copy(<<104, 2, 97, 0>>, 15_000)::binary, 97, 1, 97, 0>>

    string_etf =
      <<131, 104, 3, 97, 1, 107, 60_000::16, :binary.copy(<<0>>, 60_000)::binary, 97, 0>>

    for {payload, opts, reason} <- [
          {deep_etf, [max_depth: 64], :too_deep},
          {deep_etf, [max_nodes: 64], :too_many_nodes},
          {string_etf, [], :malformed}
        ] do
      {pid, ref} =
        spawn_monitor(fn ->
          Process.flag(:max_heap_size, %{size: 100_000, kill: true, error_logger: false})
          exit({:result, ITC.decode(payload, opts)})
        end)

      assert_receive {:DOWN, ^ref, :process, ^pid, {:result, {:error, ^reason}}}, 5_000
    end
  end

  test "both decoders reject cumulative counter overflow before building trailing subtrees" do
    half = Bitwise.bsl(1, 63)

    <<_id::3, half_compact::bitstring>> =
      ITC.encode_compact(ITC.from_tuple({1, half}) |> elem(1), pad: false)

    <<131, half_etf::binary>> = :erlang.term_to_binary(half)

    compact_overflow =
      <<0b001::3, 0::1, 3::2, 0::1, 0::1, half_compact::bitstring, 0::1, 3::2, 0::1, 0::1,
        half_compact::bitstring, :binary.copy(<<0::8>>, 20_000)::binary, 0b1001::4>>

    etf_overflow =
      <<131, 104, 3, 97, 1, 97, 1, 104, 3, half_etf::binary, 97, 0, 104, 3, half_etf::binary, 97,
        0, :binary.copy(<<104, 3, 97, 0, 97, 0>>, 10_000)::binary, 97, 1>>

    for {decode, payload} <- [
          {&ITC.decode_compact/1, compact_overflow},
          {&ITC.decode/1, etf_overflow}
        ] do
      {pid, ref} =
        spawn_monitor(fn ->
          Process.flag(:max_heap_size, %{size: 100_000, kill: true, error_logger: false})
          exit({:result, decode.(payload)})
        end)

      assert_receive {:DOWN, ^ref, :process, ^pid, {:result, {:error, :counter_too_large}}}, 5_000
    end
  end

  defp assert_malformed_on_small_heap(bytes, options) do
    {pid, ref} =
      spawn_monitor(fn ->
        Process.flag(:max_heap_size, %{size: 20_000, kill: true, error_logger: false})
        exit(ITC.decode(bytes, options))
      end)

    assert_receive {:DOWN, ^ref, :process, ^pid, {:error, :malformed}}, 5_000
  end

  defp codecs,
    do: [{&ITC.encode/1, &ITC.decode/2}, {&ITC.encode_compact/1, &ITC.decode_compact/2}]
end
