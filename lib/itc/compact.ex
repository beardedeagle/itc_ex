defmodule ITC.Compact do
  @moduledoc false
  # The compact encoding from "A Binary Encoding for ITC", bit-compatible with
  # `itc:encode/1` and `itc:decode/1` in the reference implementations.
  #
  #   enc_i(0)       = <<0:2, 0:1>>
  #   enc_i(1)       = <<0:2, 1:1>>
  #   enc_i({0, i})  = <<1:2, enc_i(i)>>
  #   enc_i({i, 0})  = <<2:2, enc_i(i)>>
  #   enc_i({l, r})  = <<3:2, enc_i(l), enc_i(r)>>
  #
  #   enc_e({0, 0, r}) = <<0:1, 0:2, enc_e(r)>>
  #   enc_e({0, l, 0}) = <<0:1, 1:2, enc_e(l)>>
  #   enc_e({0, l, r}) = <<0:1, 2:2, enc_e(l), enc_e(r)>>
  #   enc_e({n, 0, r}) = <<0:1, 3:2, 0:1, 0:1, enc_e(n), enc_e(r)>>
  #   enc_e({n, l, 0}) = <<0:1, 3:2, 0:1, 1:1, enc_e(n), enc_e(l)>>
  #   enc_e({n, l, r}) = <<0:1, 3:2, 1:1, enc_e(n), enc_e(l), enc_e(r)>>
  #   enc_e(n)         = <<1:1, enc_n(n, 2)>>
  #
  #   enc_n(n, b) = <<0:1, n:b>>                     when n < 2^b
  #               = <<1:1, enc_n(n - 2^b, b + 1)>>   otherwise
  #
  # Encoders append to an accumulator so the runtime can extend the bitstring
  # in place instead of copying subtrees at every level.

  import Bitwise

  alias ITC.{CounterBudget, Event, Id, Normal}
  import ITC.Normal, only: [event_branch: 3]

  @uint64_max bsl(1, 64) - 1

  # The marker and prefix together are as wide as the payload. Match
  # complete numbers up to one payload byte without scanning their prefixes.
  @short_numbers for width <- 2..8, do: {width, bsl(1, width) - 2, bsl(1, width) - 4}
  @compile {:inline, event_children: 7, dec_root: 6, take_pair: 2, short_leaf: 6, step: 3}
  @compile {:inline, base_status: 2, take_node: 2}

  @doc "Encodes normalized trees as exact bits. Raises `ArgumentError` for invalid input."
  @spec encode(Id.t(), Event.t()) :: bitstring
  def encode(id, event), do: event_bits(event, id_bits(id, <<>>))

  defp id_bits(0, acc), do: <<acc::bitstring, 0::2, 0::1>>
  defp id_bits(1, acc), do: <<acc::bitstring, 0::2, 1::1>>
  defp id_bits({0, 0}, _), do: invalid_stamp!()
  defp id_bits({1, 1}, _), do: invalid_stamp!()
  defp id_bits({0, i}, acc), do: id_bits(i, <<acc::bitstring, 1::2>>)
  defp id_bits({i, 0}, acc), do: id_bits(i, <<acc::bitstring, 2::2>>)
  defp id_bits({l, r}, acc), do: id_bits(r, id_bits(l, <<acc::bitstring, 3::2>>))
  defp id_bits(_, _), do: invalid_stamp!()

  defp event_bits({_, 0, 0}, _), do: invalid_stamp!()
  defp event_bits({0, 0, r}, acc), do: event_bits(r, <<acc::bitstring, 0::1, 0::2>>)
  defp event_bits({0, l, 0}, acc), do: event_bits(l, <<acc::bitstring, 0::1, 1::2>>)

  defp event_bits({0, l, r}, acc) when event_branch(0, l, r),
    do: event_bits(r, event_bits(l, <<acc::bitstring, 0::1, 2::2>>))

  defp event_bits({n, 0, r}, acc),
    do: event_bits(r, number_bits(n, <<acc::bitstring, 0::1, 3::2, 0::1, 0::1>>))

  defp event_bits({n, l, 0}, acc),
    do: event_bits(l, number_bits(n, <<acc::bitstring, 0::1, 3::2, 0::1, 1::1>>))

  defp event_bits({n, l, r}, acc) when event_branch(n, l, r),
    do: event_bits(r, event_bits(l, number_bits(n, <<acc::bitstring, 0::1, 3::2, 1::1>>)))

  defp event_bits(n, acc) when is_integer(n), do: number_bits(n, acc)
  defp event_bits(_, _), do: invalid_stamp!()

  # After k leading ones, enc_n(n, 2) subtracts 2^(k+2) - 4 and writes
  # k + 2 payload bits. The smallest k with n < 2^(k+3) - 4 is
  # bit_length(n + 4) - 3. Computing k directly keeps the cost linear.
  # Shifting and subtracting a large integer per prefix bit is quadratic.
  defp number_bits(n, acc) when is_integer(n) and n >= 0 and n < 4,
    do: <<acc::bitstring, 1::1, 0::1, n::2>>

  defp number_bits(n, acc) when n in 4..11,
    do: <<acc::bitstring, 0b110::3, n - 4::3>>

  defp number_bits(n, acc) when n in 12..27,
    do: <<acc::bitstring, 0b1110::4, n - 12::4>>

  defp number_bits(n, acc) when is_integer(n) and n >= 0 do
    value = n + 4
    width = bit_length(value) - 1
    # The leaf marker and prefix are all ones. Taking the low bits of
    # value drops the leading power of two without building a wide mask.
    <<acc::bitstring, -1::size(width - 1), 0::1, value::size(width)>>
  end

  defp number_bits(_, _), do: invalid_stamp!()

  @spec invalid_stamp!() :: no_return
  defp invalid_stamp!,
    do: raise(ArgumentError, "expected a stamp with normalized id and event trees")

  @spec bit_length(pos_integer) :: pos_integer
  defp bit_length(n) when n < 256, do: bits_in_byte(n)

  defp bit_length(n) do
    <<first, _::binary>> = bytes = :binary.encode_unsigned(n)
    8 * (byte_size(bytes) - 1) + bits_in_byte(first)
  end

  defp bits_in_byte(b) when b < 2, do: 1
  defp bits_in_byte(b), do: 1 + bits_in_byte(bsr(b, 1))

  @doc """
  Decodes a compact stamp and checks the counter, node and depth limits.

  Returns `{:ok, id, event, padding, status}` or `{:error, reason}` if the
  input is malformed or exceeds a limit. Check the padding before using
  `status` to report errors in the tree or its encoding.
  """
  @spec decode(
          bitstring,
          non_neg_integer | :infinity,
          non_neg_integer | :infinity,
          non_neg_integer | :infinity
        ) ::
          {:ok, Id.t(), Event.t(), bitstring, Normal.status()}
          | {:error, :malformed | :counter_too_large | :too_deep | :too_many_nodes}
  def decode(bits, max_counter, max_nodes, max_depth) do
    # Even an implicit id leaf and its parent consume two bits. These bounds
    # cover :infinity and leave one node check for a truncated tag.
    # Only the node count spans both trees. Each root starts at full depth.
    size = bit_size(bits)
    nodes = min(max_nodes, size + 1)
    depth = min(max_depth, size)
    decode_trees(bits, max_counter, nodes, depth)
  catch
    :throw, {__MODULE__, reason} -> {:error, reason}
  end

  defp decode_trees(<<0::2, id::1, rest::bitstring>>, max_counter, nodes, depth),
    do: decode_event(rest, id, max_counter, take_node(nodes, depth), depth, :ok)

  defp decode_trees(bits, max_counter, nodes, depth) do
    {id, rest, budget, status} = dec_id(bits, nodes, depth, :ok)
    decode_event(rest, id, max_counter, budget, depth, status)
  end

  # A scalar event has no descendants or inherited offset. The caller
  # still checks padding before interpreting the id validation status.
  for {width, prefix, bias} <- @short_numbers do
    defp decode_event(
           <<unquote(prefix)::unquote(width), x::unquote(width), rest::bitstring>>,
           id,
           max_counter,
           budget,
           depth,
           status
         ) do
      _budget = take_node(budget, depth)
      n = unquote(bias) + x
      if max_counter != :infinity and n > max_counter, do: fail(:counter_too_large)
      {:ok, id, n, rest, status}
    end
  end

  defp decode_event(bits, id, max_counter, budget, depth, status) do
    {max, _} = limits = counter_limits(max_counter, bit_size(bits))
    offset = initial_offset(bits, max)
    {event, rest, _budget, status} = dec_root(bits, limits, offset, budget, depth, status)
    {:ok, id, event, rest, status}
  end

  # Only branches retain offsets. A path's sum fits in the bits of its encoding.
  defp initial_offset(<<0::1, _::bitstring>> = bits, max) when bit_size(bits) > 256,
    do: CounterBudget.start(max)

  defp initial_offset(_, _), do: 0

  defp counter_limits(:infinity, _), do: {:infinity, :infinity}
  defp counter_limits(@uint64_max, _), do: {@uint64_max, 62}

  # A complete path sum fits in the input bits. A truncated leaf can have
  # size - 1 ones after the marker, implying a minimum of 2^(size + 1) - 4
  # before we see any payload bits. Allow one extra bit for that case.
  defp counter_limits(max, size)
       when max >= bsl(1, 256) and (size < 256 or bsr(max, size + 1) != 0),
       do: {:infinity, :infinity}

  # After k prefix ones, the smallest representable value is 2^(k+2) - 4.
  defp counter_limits(max, _), do: {max, bit_length(max + 4) - 3}

  defp dec_id(<<0::2, id::1, rest::bitstring>>, budget, depth, status),
    do: {id, rest, take_node(budget, depth), status}

  # A terminal split is already normalized. Both children count, including the implicit zero.
  defp dec_id(<<1::2, 1::3, rest::bitstring>>, budget, depth, status) do
    budget = take_pair(budget, depth)
    {{0, 1}, rest, take_node(budget, depth - 1), status}
  end

  defp dec_id(<<2::2, 1::3, rest::bitstring>>, budget, depth, status) do
    budget = take_pair(budget, depth)
    {{1, 0}, rest, take_node(budget, depth - 1), status}
  end

  defp dec_id(<<1::2, rest::bitstring>>, budget, depth, status) do
    budget = take_pair(budget, depth)
    {i, rest, budget, status} = dec_id(rest, budget, depth - 1, status)
    {{0, i}, rest, budget, Normal.id(status, 0, i)}
  end

  defp dec_id(<<2::2, rest::bitstring>>, budget, depth, status) do
    budget = take_pair(budget, depth)
    {i, rest, budget, status} = dec_id(rest, budget, depth - 1, status)
    {{i, 0}, rest, budget, Normal.id(status, i, 0)}
  end

  defp dec_id(<<3::2, rest::bitstring>>, budget, depth, status) do
    budget = take_node(budget, depth)
    {l, rest, budget, status} = dec_id(rest, budget, depth - 1, status)
    {r, rest, budget, status} = dec_id(rest, budget, depth - 1, status)
    {{l, r}, rest, budget, Normal.id(Normal.canonical(status, l != 0 and r != 0), l, r)}
  end

  defp dec_id(_, budget, depth, _) do
    _budget = take_node(budget, depth)
    fail(:malformed)
  end

  defp dec_root(bits, limits, offset, budget, depth, status) when bit_size(bits) < 128,
    do: dec_event(bits, limits, offset, budget, depth, status)

  defp dec_root(<<0::2, _::1, 0::2, _::bitstring>> = bits, limits, offset, budget, depth, status),
    do: chain(bits, 3, limits, offset, budget, depth, status)

  defp dec_root(
         <<0b0110::4, _::1, 2::2, _::2, 0b0110::4, _::1, 2::2, _::bitstring>> = bits,
         limits,
         offset,
         budget,
         depth,
         status
       ),
       do: chain(bits, 9, limits, offset, budget, depth, status)

  defp dec_root(
         <<2::3, 2::2, l::2, 2::3, 2::2, _::bitstring>> = bits,
         limits,
         offset,
         budget,
         depth,
         status
       )
       when l != 0,
       do: chain(bits, 7, limits, offset, budget, depth, status)

  defp dec_root(bits, limits, offset, budget, depth, status),
    do: dec_event(bits, limits, offset, budget, depth, status)

  # A complete short leaf needs only the cumulative check. Incomplete
  # prefixes still go through dec_number so overflow can precede truncation.
  defp dec_event(<<1::1, bits::bitstring>>, {max, _} = limits, offset, budget, depth, status) do
    budget = take_node(budget, depth)

    case bits do
      <<0::1, n::2, rest::bitstring>> ->
        short_leaf(n, rest, max, offset, budget, status)

      <<2::2, n::3, rest::bitstring>> ->
        short_leaf(n + 4, rest, max, offset, budget, status)

      <<6::3, n::4, rest::bitstring>> ->
        short_leaf(n + 12, rest, max, offset, budget, status)

      _ ->
        offset = if is_list(offset), do: {:leaf, offset}, else: offset
        {n, _total, rest} = dec_number(bits, 0, limits, offset)
        {n, rest, budget, status}
    end
  end

  # An implicit zero counts against both tree limits before reading the base.
  defp dec_event(<<0::2, side::1, rest::bitstring>>, limits, offset, budget, depth, status) do
    budget = take_pair(budget, depth)
    {child, rest, budget, status} = dec_event(rest, limits, offset, budget, depth - 1, status)
    one_child(side, 0, child, rest, budget, status)
  end

  # Keep the child in the same bitstring match context. Truncated
  # bases still use the prefix decoder to preserve error precedence.
  for {width, prefix, bias} <- @short_numbers do
    defp dec_event(
           <<0b0110::4, side::1, unquote(prefix)::unquote(width), x::unquote(width),
             rest::bitstring>>,
           {max, _} = limits,
           offset,
           budget,
           depth,
           status
         ) do
      budget = take_pair(budget, depth)
      n = unquote(bias) + x
      next = counter_offset(offset, n, max)
      status = base_status(status, n)
      {child, rest, budget, status} = dec_event(rest, limits, next, budget, depth - 1, status)
      one_child(side, n, child, rest, budget, status)
    end
  end

  defp dec_event(<<0b0110::4, side::1, rest::bitstring>>, limits, offset, budget, depth, status) do
    budget = take_pair(budget, depth)
    {n, next, rest} = dec_leaf(rest, limits, offset)
    status = base_status(status, n)
    {child, rest, budget, status} = dec_event(rest, limits, next, budget, depth - 1, status)
    one_child(side, n, child, rest, budget, status)
  end

  for {width, prefix, bias} <- @short_numbers do
    defp dec_event(
           <<2::3, unquote(prefix)::unquote(width), x::unquote(width), rest::bitstring>>,
           {max, _} = limits,
           offset,
           budget,
           depth,
           status
         ) do
      budget = take_pair(budget, depth)
      l = unquote(bias) + x
      unless CounterBudget.fits?(offset, l, max), do: fail(:counter_too_large)
      {r, rest, budget, status} = dec_event(rest, limits, offset, budget, depth - 1, status)
      siblings(l, r, rest, budget, status)
    end
  end

  defp dec_event(bits, limits, offset, budget, depth, status),
    do: do_dec_event(bits, limits, offset, take_node(budget, depth), depth - 1, status)

  defp siblings(l, r, rest, budget, status) do
    status = Normal.canonical(status, l != 0 and r != 0)
    {{0, l, r}, rest, budget, Normal.event(status, 0, l, r)}
  end

  defp short_leaf(n, rest, max, offset, budget, status) do
    unless CounterBudget.fits?(offset, n, max), do: fail(:counter_too_large)
    {n, rest, budget, status}
  end

  # The compact format omits zero bases. An explicit zero is noncanonical.
  defp base_status(status, 0), do: Normal.canonical(status, false)
  defp base_status(status, _n), do: status

  # These root paths have no pending siblings. Keep fixed-width steps
  # in the input until the tip and its limits have been checked.
  defp chain(bits, width, {max, _} = limits, offset, nodes, limit, status) do
    # Each step charges a branch and one leaf. Leave the first
    # uncertain step to dec_event to preserve node and depth error order.
    steps = min(div(nodes, 2), limit)
    {tail, next, depth, status} = scan(bits, width, max, offset, steps, 0, status)
    remaining = nodes - 2 * depth
    {tip, rest, budget, status} = dec_event(tail, limits, next, remaining, limit - depth, status)
    if bit_size(rest) >= 8, do: fail(:malformed)

    # Only the tip can invalidate a step. In a 7-bit step any positive
    # left leaf has the same normal-form check as 1. Above the tip its
    # sibling is always another zero-base branch.
    status =
      if width == 7 do
        Normal.event(Normal.canonical(status, tip != 0), 0, 1, tip)
      else
        Normal.event(status, 0, 0, tip)
      end

    {build(bits, width, bit_size(bits) - bit_size(tail), tip), rest, budget, status}
  end

  # Match the bits first so the VM can reuse the binary match context.
  defp scan(<<0::2, _::1, rest::bitstring>>, 3, max, offset, steps, depth, status)
       when depth != steps,
       do: scan(rest, 3, max, offset, steps, depth + 1, status)

  # These leaves share a zero-base path, so the largest bounds all three.
  defp scan(
         <<2::3, 2::2, a::2, 2::3, 2::2, b::2, 2::3, 2::2, c::2, rest::bitstring>>,
         7,
         max,
         offset,
         steps,
         depth,
         status
       )
       when a != 0 and b != 0 and c != 0 and depth + 3 <= steps do
    unless CounterBudget.fits?(offset, max(a, max(b, c)), max), do: fail(:counter_too_large)
    scan(rest, 7, max, offset, steps, depth + 3, status)
  end

  defp scan(<<2::3, 2::2, l::2, rest::bitstring>>, 7, max, offset, steps, depth, status)
       when depth != steps and l != 0 do
    unless CounterBudget.fits?(offset, l, max), do: fail(:counter_too_large)
    scan(rest, 7, max, offset, steps, depth + 1, status)
  end

  # Three positive bases occupy 27 bits. Only combine steps known to
  # fit both structural budgets and the cumulative counter limit.
  defp scan(
         <<0b0110::4, _::1, 2::2, a::2, 0b0110::4, _::1, 2::2, b::2, 0b0110::4, _::1, 2::2, c::2,
           rest::bitstring>>,
         9,
         max,
         offset,
         steps,
         depth,
         status
       )
       when a != 0 and b != 0 and c != 0 and depth + 3 <= steps and
              is_integer(offset) and (max == :infinity or offset + a + b + c <= max) do
    next = if max == :infinity, do: 0, else: offset + a + b + c
    scan(rest, 9, max, next, steps, depth + 3, status)
  end

  defp scan(
         <<0b0110::4, _::1, 2::2, n::2, rest::bitstring>>,
         9,
         max,
         offset,
         steps,
         depth,
         status
       )
       when depth != steps do
    next = counter_offset(offset, n, max)
    scan(rest, 9, max, next, steps, depth + 1, base_status(status, n))
  end

  defp scan(rest, _, _, offset, _, depth, status), do: {rest, offset, depth, status}

  defp build(_, _, 0, tree), do: tree

  # Six 9-bit steps fit in a small integer on a 64-bit VM. Unpack the
  # innermost step first, leaving at most one partial block at the root.
  for width <- [3, 7, 9] do
    defp build(bits, unquote(width) = width, pos, tree) when pos >= unquote(6 * width) do
      skip = pos - unquote(6 * width)
      <<_::size(^skip), block::unquote(6 * width), _::bitstring>> = bits

      tree =
        tree
        |> step(width, block)
        |> step(width, bsr(block, width))
        |> step(width, bsr(block, 2 * width))
        |> step(width, bsr(block, 3 * width))
        |> step(width, bsr(block, 4 * width))
        |> step(width, bsr(block, 5 * width))

      build(bits, width, skip, tree)
    end
  end

  defp build(bits, width, pos, tree) do
    <<block::size(^pos), _::bitstring>> = bits
    build_partial(block, width, pos, tree)
  end

  defp build_partial(_, _, 0, tree), do: tree

  defp build_partial(block, width, pos, tree),
    do: build_partial(bsr(block, width), width, pos - width, step(tree, width, block))

  defp step(tree, 3, block), do: if(band(block, 1) == 0, do: {0, 0, tree}, else: {0, tree, 0})

  defp step(tree, 7, block), do: {0, band(block, 3), tree}

  defp step(tree, 9, block) do
    n = band(block, 3)
    if band(block, 16) == 0, do: {n, 0, tree}, else: {n, tree, 0}
  end

  defp one_child(0, n, r, rest, budget, status),
    do: {{n, 0, r}, rest, budget, Normal.event(status, n, 0, r)}

  defp one_child(1, n, l, rest, budget, status),
    do: {{n, l, 0}, rest, budget, Normal.event(status, n, l, 0)}

  defp do_dec_event(<<0::1, 2::2, rest::bitstring>>, limits, offset, budget, depth, status),
    do: event_children(0, rest, limits, offset, budget, depth, status)

  defp do_dec_event(
         <<0b0111::4, 2::2, n::2, rest::bitstring>>,
         {max, _} = limits,
         offset,
         budget,
         depth,
         status
       ) do
    next = counter_offset(offset, n, max)
    event_children(n, rest, limits, next, budget, depth, base_status(status, n))
  end

  defp do_dec_event(
         <<0::1, 3::2, 1::1, rest::bitstring>>,
         limits,
         offset,
         budget,
         depth,
         status
       ) do
    {n, child_offset, rest} = dec_leaf(rest, limits, offset)
    event_children(n, rest, limits, child_offset, budget, depth, base_status(status, n))
  end

  defp do_dec_event(_, _, _, _, _, _), do: fail(:malformed)

  defp event_children(n, rest, limits, offset, budget, depth, status) do
    {l, rest, budget, status} = dec_event(rest, limits, offset, budget, depth, status)
    {r, rest, budget, status} = dec_event(rest, limits, offset, budget, depth, status)
    status = Normal.canonical(status, l != 0 and r != 0)
    {{n, l, r}, rest, budget, Normal.event(status, n, l, r)}
  end

  defp take_pair(nodes, depth) when nodes >= 2 and depth > 0, do: nodes - 2
  defp take_pair(nodes, depth), do: nodes |> take_node(depth) |> take_node(depth - 1)

  defp take_node(_, depth) when depth < 0, do: fail(:too_deep)
  defp take_node(0, _), do: fail(:too_many_nodes)
  defp take_node(nodes, _), do: nodes - 1

  # The compact format encodes the base as a leaf, <<1:1, enc_n(n, 2)>>. The
  # reference decoder also accepts a subtree here. We require a leaf.
  defp dec_leaf(<<2::2, n::2, rest::bitstring>>, {max, _}, offset),
    do: {n, counter_offset(offset, n, max), rest}

  defp dec_leaf(<<1::1, rest::bitstring>>, limits, offset),
    do: dec_number(rest, 0, limits, offset)

  defp dec_leaf(_, _limits, _offset), do: fail(:malformed)

  # After k prefix 1-bits the value offset is sum(2^j, j = 2..k+1) = 2^(k+2) - 4
  # and the payload width is k + 2 bits. Only small integers are touched while
  # counting, so a long run of prefix bits costs linear time.
  for size <- [64, 32, 8] do
    prefix = bsl(1, size) - 1

    defp dec_number(
           <<unquote(prefix)::unquote(size), rest::bitstring>>,
           k,
           {_, limit} = limits,
           offset
         ) do
      next = k + unquote(size)
      if limit != :infinity and next > limit, do: fail(:counter_too_large)
      dec_number(rest, next, limits, offset)
    end
  end

  defp dec_number(<<1::1, _::bitstring>>, k, {_max, k}, _offset), do: fail(:counter_too_large)

  defp dec_number(<<1::1, rest::bitstring>>, k, limits, offset),
    do: dec_number(rest, k + 1, limits, offset)

  defp dec_number(<<0::1, rest::bitstring>>, k, {max, _}, offset) do
    width = k + 2

    case rest do
      <<x::size(^width), rest::bitstring>> ->
        n = bsl(1, width) - 4 + x
        {n, counter_offset(offset, n, max), rest}

      _ ->
        fail(:malformed)
    end
  end

  defp dec_number(_, _k, _limits, _offset), do: fail(:malformed)

  defp counter_offset(offset, n, @uint64_max) do
    total = offset + n
    if total > @uint64_max, do: fail(:counter_too_large)
    total
  end

  defp counter_offset(offset, n, max) do
    case CounterBudget.advance(offset, n, max) do
      :overflow -> fail(:counter_too_large)
      next -> next
    end
  end

  @spec fail(:malformed | :counter_too_large | :too_deep | :too_many_nodes) :: no_return
  defp fail(reason), do: throw({__MODULE__, reason})
end
