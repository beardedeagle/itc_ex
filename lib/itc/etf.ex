defmodule ITC.ETF do
  @moduledoc false
  # Read the {version, id, event} tuples written by
  # :erlang.term_to_binary({version, id, event}, [:deterministic]).
  # Decoding the entire term first would allocate the trees and large
  # integers before we could check node, depth and counter limits.

  alias ITC.{CounterBudget, Event, Id, Normal}

  @max_small_int 255
  @unbounded_tree {:infinity, :infinity}
  @uint64_max Bitwise.bsl(1, 64) - 1
  @compile {:inline, counter_offset: 3, check_limit: 2, pair_offset: 6}
  @compile {:inline, right_child: 8, take_node: 2}

  @doc """
  Parses a versioned ETF stamp under counter, node and depth limits.
  Returns both trees and their validation status, or a tagged parse error.
  """
  @spec decode(
          binary,
          pos_integer,
          non_neg_integer | :infinity,
          non_neg_integer | :infinity,
          non_neg_integer | :infinity
        ) ::
          {:ok, Id.t(), Event.t(), Normal.status()}
          | {:error,
             :malformed | :unsupported_version | :counter_too_large | :too_deep | :too_many_nodes}
  def decode(
        <<131, 104, 3, 97, version, rest::binary>>,
        wire_version,
        max_counter,
        max_nodes,
        max_depth
      ) do
    if version == wire_version do
      decode_trees(rest, max_counter, max_nodes, max_depth)
    else
      {:error, :unsupported_version}
    end
  end

  def decode(_bin, _wire_version, _max_counter, _max_nodes, _max_depth),
    do: {:error, :malformed}

  defp decode_trees(bin, max_counter, max_nodes, max_depth) do
    # Each node needs a tag byte. Allow one final check for a truncated tag
    # so a large finite allowance never needs bignum arithmetic per node.
    nodes = if max_nodes == :infinity, do: :infinity, else: min(max_nodes, byte_size(bin) + 1)
    {id, rest, budget, status} = dec_id(bin, {nodes, max_depth}, 0, :ok)
    {max, _} = limits = counter_limits(max_counter, rest)
    offset = initial_offset(rest, max)
    {event, rest, _budget, status} = dec_event(rest, limits, offset, budget, 0, status)

    if rest == <<>> do
      {:ok, id, event, status}
    else
      {:error, :malformed}
    end
  catch
    :throw, {__MODULE__, reason} -> {:error, reason}
  end

  # A tree of small tuples with b branches has b + 1 leaves. Its size
  # is 6b + 2 plus three bytes per INTEGER_EXT. Scan ambiguous tags only
  # when even a path of 32-bit counters cannot exceed the allowance.
  defp check_event_size(bin, offset, max, trees)
       when byte_size(bin) >= 64 and rem(byte_size(bin), 3) != rem(2 * trees, 3) and
              (max == :infinity or max - offset >= div(byte_size(bin), 2) * 2_147_483_647),
       do: check_tags(bin)

  defp check_event_size(_, _, _, _), do: :ok

  defp check_tags(<<104, 3, 97, _, 97, _, rest::binary>>), do: check_tags(rest)
  defp check_tags(<<104, 3, 97, _, rest::binary>>), do: check_tags(rest)
  defp check_tags(<<97, _, 97, _, rest::binary>>), do: check_tags(rest)
  defp check_tags(<<97, _, rest::binary>>), do: check_tags(rest)
  defp check_tags(<<98, _::32, rest::binary>>), do: check_tags(rest)
  defp check_tags(rest) when byte_size(rest) < 2, do: fail(:malformed)
  defp check_tags(_), do: :ok

  # Only branches retain offsets. A path's sum fits in the bits of its encoding.
  defp initial_offset(<<tag, _::binary>> = bin, max)
       when tag in [104, 105] and byte_size(bin) > 32,
       do: CounterBudget.start(max)

  defp initial_offset(_, _), do: 0

  defp counter_limits(:infinity, _), do: {:infinity, :infinity}
  defp counter_limits(0, _), do: {0, 0}
  defp counter_limits(@uint64_max, _), do: {@uint64_max, 8}
  defp counter_limits(max, _) when max <= @max_small_int, do: {max, 1}

  # The sum of nonnegative counters fits in their combined payload bits.
  # A limit wider than the entire event cannot be reached, even on a prefix.
  defp counter_limits(max, bin)
       when max >= Bitwise.bsl(1, 256) and
              (byte_size(bin) <= 32 or Bitwise.bsr(max, bit_size(bin)) != 0),
       do: {:infinity, :infinity}

  # A standalone integer needs one width check. Branches reuse a byte limit
  # so a wide allowance is never shifted for every counter in the tree.
  defp counter_limits(max, <<tag, _::binary>>) when tag in [110, 111], do: {max, :scalar}
  defp counter_limits(max, _), do: {max, byte_size(:binary.encode_unsigned(max))}

  # ---------------------------------------------------------------------------
  # Id tree
  # ---------------------------------------------------------------------------

  defp dec_id(<<104, 2, 97, l, 97, r, rest::binary>>, @unbounded_tree, _, status)
       when l in [0, 1] and r in [0, 1] do
    {{l, r}, rest, @unbounded_tree, Normal.id(status, l, r)}
  end

  defp dec_id(bin, budget, depth, status) do
    do_dec_id(bin, take_node(budget, depth), depth + 1, status)
  end

  defp do_dec_id(<<104, 2, rest::binary>>, budget, depth, status),
    do: id_children(rest, budget, depth, status)

  defp do_dec_id(<<105, 2::32-big, rest::binary>>, budget, depth, status),
    do: id_children(rest, budget, depth, Normal.canonical(status, false))

  defp do_dec_id(<<97, n::8, rest::binary>>, budget, _depth, status) when n in [0, 1],
    do: {n, rest, budget, status}

  defp do_dec_id(<<97, n::8, rest::binary>>, budget, _depth, _),
    do: {n, rest, budget, :invalid_id}

  defp do_dec_id(<<98, n::32-big-signed, rest::binary>>, budget, _depth, status),
    do: id_integer(n, rest, budget, status)

  defp do_dec_id(
         <<110, len::8, sign::8, digits::binary-size(len), rest::binary>>,
         budget,
         _depth,
         status
       ),
       do: id_integer(id_big_value(sign, digits), rest, budget, status)

  defp do_dec_id(
         <<111, len::32-big, sign::8, digits::binary-size(len), rest::binary>>,
         budget,
         _depth,
         status
       ),
       do: id_integer(id_big_value(sign, digits), rest, budget, status)

  defp do_dec_id(_bin, _budget, _depth, _status), do: fail(:malformed)

  defp id_children(rest, budget, depth, status) do
    {l, rest, budget, status} = dec_id(rest, budget, depth, status)
    {r, rest, budget, status} = dec_id(rest, budget, depth, status)
    {{l, r}, rest, budget, Normal.id(status, l, r)}
  end

  defp id_integer(n, rest, budget, status) when n in [0, 1],
    do: {n, rest, budget, Normal.canonical(status, false)}

  defp id_integer(n, rest, budget, _), do: {n, rest, budget, :invalid_id}

  # Only 0 and 1 are valid ids here. We can report :invalid_id for a larger
  # integer without allocating it.
  defp id_big_value(sign, digits) do
    case effective_len(digits, byte_size(digits)) do
      0 -> 0
      1 when sign == 0 -> min(:binary.at(digits, 0), 2)
      _ -> 2
    end
  end

  # ---------------------------------------------------------------------------
  # Event tree
  # ---------------------------------------------------------------------------

  # With no tree limits, canonical small integers need only a path check.
  defp dec_event(<<97, n, rest::binary>>, {max, _}, offset, @unbounded_tree, depth, status) do
    unless CounterBudget.fits?(offset, n, max), do: fail(:counter_too_large)
    if depth == 0 and rest != <<>>, do: fail(:malformed)
    {n, rest, @unbounded_tree, status}
  end

  defp dec_event(
         <<104, 3, 97, n, 97, l, 97, r, rest::binary>>,
         {max, _},
         offset,
         @unbounded_tree,
         depth,
         status
       ) do
    unless CounterBudget.fits?(offset, n + max(l, r), max), do: fail(:counter_too_large)
    if depth == 0 and rest != <<>>, do: fail(:malformed)
    {{n, l, r}, rest, @unbounded_tree, Normal.event(status, n, l, r)}
  end

  # A branch with a small base and left leaf takes six bytes before its
  # right child. Short inputs cost less to decode directly than to rescan.
  defp dec_event(
         <<104, 3, 97, n, 97, l, 104, 3, 97, m, 97, k, rest::binary>> = bin,
         {max, _} = limits,
         offset,
         @unbounded_tree,
         depth,
         status
       )
       when is_integer(offset) and byte_size(bin) >= 36 do
    next = pair_offset(offset, n, l, m, k, max)
    {tail, next, zeros} = scan_right(rest, next, max, l == 0 and k == 0)
    last = byte_size(bin) - byte_size(tail) - 3
    {r, rest, budget, status} = dec_event(tail, limits, next, @unbounded_tree, depth, status)
    if depth == 0 and rest != <<>>, do: fail(:malformed)
    {tree, status} = build_right(bin, last, r, status, zeros)
    {tree, rest, budget, status}
  end

  defp dec_event(
         <<104, 3, 97, n, 97, l, rest::binary>>,
         {max, _} = limits,
         offset,
         @unbounded_tree,
         depth,
         status
       ) do
    next = counter_offset(offset, n, max)
    if l != 0 and not CounterBudget.fits?(next, l, max), do: fail(:counter_too_large)

    # Without tree limits, preserve depth zero along the root's right chain.
    # Its last leaf can reject trailing bytes before we rebuild the chain.
    {r, rest, budget, status} = dec_event(rest, limits, next, @unbounded_tree, depth, status)
    {{n, l, r}, rest, budget, Normal.event(status, n, l, r)}
  end

  # Smaller or negative INTEGER_EXT bases need the general status checks.
  defp dec_event(
         <<104, 3, 98, n::32-big-signed, 97, 0, rest::binary>>,
         {max, _} = limits,
         offset,
         @unbounded_tree,
         depth,
         status
       )
       when n > @max_small_int and is_integer(offset) do
    next = counter_offset(offset, n, max)
    {r, rest, budget, status} = dec_event(rest, limits, next, @unbounded_tree, depth, status)
    {{n, 0, r}, rest, budget, Normal.event(status, n, 0, r)}
  end

  # Depth zero means no pending siblings. Keep the left child's right
  # chain in the input until the final sibling and the ending are valid.
  defp dec_event(
         <<104, 3, 97, n, 104, 3, 97, _, 97, _, 104, 3, 97, _, 97, _, _::binary>> = bin,
         {max, _} = limits,
         offset,
         @unbounded_tree,
         0,
         status
       )
       when is_integer(offset) and byte_size(bin) >= 64 do
    next = counter_offset(offset, n, max)
    <<_::32, left::binary>> = bin
    {tail, child, zeros} = scan_right(left, next, max, true)
    check_event_size(tail, child, max, 2)
    last = byte_size(left) - byte_size(tail) - 3
    {tip, rest, _, status} = dec_event(tail, limits, child, @unbounded_tree, 1, status)
    {r, rest, budget, status} = dec_event(rest, limits, next, @unbounded_tree, 1, status)
    if rest != <<>>, do: fail(:malformed)
    {l, status} = build_right(left, last, tip, status, zeros)
    {{n, l, r}, rest, budget, Normal.event(status, n, l, r)}
  end

  # Consecutive left bases stay in the input. Their right siblings occur
  # in reverse order, so each base can be removed after its sibling parses.
  defp dec_event(
         <<104, 3, 97, _, 104, 3, 97, _, 104, 3, 97, _, 104, 3, 97, _, _::binary>> = bin,
         {max, _} = limits,
         offset,
         @unbounded_tree,
         0,
         status
       )
       when is_integer(offset) and byte_size(bin) >= 64 do
    {tail, next} = scan_left(bin, offset, max)
    size = byte_size(bin) - byte_size(tail)
    {tip, rest, _, status} = dec_event(tail, limits, next, @unbounded_tree, 1, status)

    if zero_siblings?(rest, div(size, 4)) do
      status = if tip === 0, do: invalid_event(status), else: status
      {build_left(bin, size - 1, tip), <<>>, @unbounded_tree, status}
    else
      check_event_size(bin, offset, max, 1)
      build_left(bin, size - 1, tip, rest, limits, next, status)
    end
  end

  # Keep the length check off the recursive path for well-formed small tuples.
  defp dec_event(
         <<104, 3, 97, _::binary>> = bin,
         {max, _} = limits,
         offset,
         @unbounded_tree,
         0,
         status
       )
       when is_integer(offset) and byte_size(bin) >= 64 and rem(byte_size(bin), 3) != 2 do
    check_event_size(bin, offset, max, 1)
    do_dec_event(bin, limits, offset, @unbounded_tree, 1, status)
  end

  # A left turn followed by a right turn can start a mixed path. A complete
  # small-counter path uses six bytes per branch and two for the tip.
  # As with straight runs, decode short inputs directly.
  defp dec_event(
         <<104, 3, 97, _, 104, 3, 97, _, 97, 0, _::binary>> = bin,
         limits,
         offset,
         @unbounded_tree,
         0,
         status
       )
       when is_integer(offset) and byte_size(bin) >= 64 and rem(byte_size(bin), 6) == 2,
       do: dec_path(bin, limits, offset, @unbounded_tree, status)

  # Each six-byte step consumes a branch and its left leaf, then descends
  # one level. Limit the scan to complete steps that fit both budgets.
  # The :infinity sentinel sorts above every integer allowance.
  # The ordinary parser handles the first uncertain step in wire order.
  defp dec_event(
         <<104, 3, 97, _, 97, _, 104, 3, 97, _, 97, _, _::binary>> = bin,
         {max, _} = limits,
         offset,
         {nodes, max_depth},
         depth,
         status
       )
       when is_integer(offset) and byte_size(bin) >= 36 and nodes >= 4 and max_depth >= depth + 2 do
    size = scan_bytes(byte_size(bin), nodes, max_depth, depth)
    {tail, next, zeros} = scan_right(binary_part(bin, 0, size), offset, max, true)
    used = size - byte_size(tail)
    levels = div(used, 6)
    remaining = remaining_nodes(nodes, levels)
    suffix = binary_part(bin, used, byte_size(bin) - used)

    {tip, rest, budget, status} =
      right_tip(suffix, limits, next, {remaining, max_depth}, depth, levels, status)

    if depth == 0 and rest != <<>>, do: fail(:malformed)
    {tree, status} = build_right(bin, used - 3, tip, status, zeros)
    {tree, rest, budget, status}
  end

  defp dec_event(<<104, 3, 97, _, _::binary>> = bin, limits, offset, budget, 0, status)
       when is_integer(offset) and budget != @unbounded_tree and byte_size(bin) >= 36,
       do: dec_path(bin, limits, offset, budget, status)

  defp dec_event(<<97, n, rest::binary>>, {max, _}, offset, budget, depth, status)
       when is_integer(offset) do
    budget = take_node(budget, depth)
    check_limit(offset + n, max)
    {n, rest, budget, status}
  end

  defp dec_event(
         <<104, 3, 97, n, 97, l, rest::binary>>,
         limits,
         offset,
         budget,
         depth,
         status
       )
       when is_integer(offset),
       do: right_child(n, l, rest, limits, offset, budget, depth, status)

  defp dec_event(
         <<104, 3, 98, n::32-big-signed, 97, 0, rest::binary>>,
         limits,
         offset,
         budget,
         depth,
         status
       )
       when n > @max_small_int and is_integer(offset),
       do: right_child(n, 0, rest, limits, offset, budget, depth, status)

  # Avoid a separate parse result for each small base on the way down.
  # For wide limits, keeping a digit list per pending sibling can trigger
  # extra garbage collections, so use the general parser instead.
  defp dec_event(
         <<104, 3, 97, n, rest::binary>>,
         {max, _} = limits,
         offset,
         budget,
         depth,
         status
       )
       when is_integer(offset) do
    budget = take_node(budget, depth)
    next = counter_offset(offset, n, max)
    {l, rest, budget, status} = dec_event(rest, limits, next, budget, depth + 1, status)
    {r, rest, budget, status} = dec_event(rest, limits, next, budget, depth + 1, status)
    {{n, l, r}, rest, budget, Normal.event(status, n, l, r)}
  end

  defp dec_event(bin, limits, offset, budget, depth, status) do
    do_dec_event(bin, limits, offset, take_node(budget, depth), depth + 1, status)
  end

  # When all three nodes fit, the larger leaf bounds both paths.
  # Tight budgets still need the individual checks in wire order.
  defp right_child(
         n,
         l,
         <<97, r, rest::binary>>,
         {max, _},
         offset,
         {nodes, limit} = budget,
         depth,
         status
       )
       when nodes >= 3 and limit > depth do
    check_limit(offset + n + max(l, r), max)
    budget = if nodes == :infinity, do: budget, else: {nodes - 3, limit}
    {{n, l, r}, rest, budget, Normal.event(status, n, l, r)}
  end

  # The base can overflow before the left leaf exceeds a structural limit.
  defp right_child(n, l, rest, {max, _} = limits, offset, budget, depth, status) do
    budget = take_node(budget, depth)
    next = counter_offset(offset, n, max)
    budget = take_node(budget, depth + 1)
    check_limit(next + l, max)
    {r, rest, budget, status} = dec_event(rest, limits, next, budget, depth + 1, status)
    {{n, l, r}, rest, budget, Normal.event(status, n, l, r)}
  end

  # Keep the bases in the input until the tip and all pending zero
  # siblings have passed their limits.
  defp dec_path(bin, {max, _} = limits, offset, budget, status) do
    case scan_path(bin, offset, max, budget, 0, 0) do
      {pending, tip, remaining} ->
        status = if tip == 0, do: invalid_event(status), else: status

        # Exclude the tip and deferred zeros. A left step uses four bytes
        # and defers one zero, while a right step uses six and defers none.
        size = byte_size(bin) - 2 * (pending + 1)

        tree =
          if size == 4 * pending do
            build_left(bin, size - 1, tip)
          else
            build_path(bin, size, tip)
          end

        {tree, <<>>, remaining, status}

      :other ->
        do_dec_event(bin, limits, offset, take_node(budget, 0), 1, status)
    end
  end

  # Each branch consumes one node. A zero left leaf consumes a second
  # immediately, while a right sibling is charged only after the tip.
  defp scan_path(
         <<104, 3, 97, n, 104, 3, 97, m, rest::binary>>,
         offset,
         max,
         {nodes, limit} = budget,
         depth,
         used
       )
       when budget == @unbounded_tree or (nodes >= used + 3 and limit >= depth + 2) do
    next = counter_offset(offset, n + m, max)

    case rest do
      <<97, 0, tail::binary>> -> scan_path(tail, next, max, budget, depth + 2, used + 3)
      _ -> scan_path(rest, next, max, budget, depth + 2, used + 2)
    end
  end

  defp scan_path(
         <<104, 3, 97, n, 97, 0, rest::binary>>,
         offset,
         max,
         {nodes, limit} = budget,
         depth,
         used
       )
       when nodes != used and nodes != used + 1 do
    next = counter_offset(offset, n, max)
    if depth == limit, do: fail(:too_deep)
    scan_path(rest, next, max, budget, depth + 1, used + 2)
  end

  defp scan_path(
         <<104, 3, 97, n, rest::binary>>,
         offset,
         max,
         {nodes, limit} = budget,
         depth,
         used
       )
       when nodes != used do
    next = counter_offset(offset, n, max)
    if depth == limit, do: fail(:too_deep)
    scan_path(rest, next, max, budget, depth + 1, used + 1)
  end

  defp scan_path(<<97, tip, rest::binary>>, offset, max, {nodes, limit}, depth, used)
       when nodes != used do
    check_limit(offset + tip, max)
    pending = 2 * depth - used
    remaining = if nodes == :infinity, do: :infinity, else: nodes - used - 1

    if path_ending?(rest, pending, remaining) do
      left = if remaining == :infinity, do: :infinity, else: remaining - pending
      {pending, tip, {left, limit}}
    else
      :other
    end
  end

  defp scan_path(_, _, _, {used, _}, _, used), do: fail(:too_many_nodes)
  defp scan_path(_, _, _, _, _, _), do: :other

  defp path_ending?(rest, pending, remaining)
       when is_integer(remaining) and remaining < pending do
    prefix = binary_part(rest, 0, min(byte_size(rest), 2 * remaining))
    if zero_siblings?(prefix, remaining), do: fail(:too_many_nodes), else: false
  end

  defp path_ending?(rest, pending, _), do: zero_siblings?(rest, pending)

  # Four bytes back is the tuple tag for a left step or the base's
  # SMALL_INTEGER_EXT tag for a right step with a zero leaf.
  defp build_path(_, 0, tree), do: tree

  defp build_path(bin, pos, tree) do
    case :binary.at(bin, pos - 4) do
      104 -> build_path(bin, pos - 4, {:binary.at(bin, pos - 1), tree, 0})
      97 -> build_path(bin, pos - 6, {:binary.at(bin, pos - 3), 0, tree})
    end
  end

  # Only a root's right chain has no pending siblings. Look for two
  # left turns, consecutive or alternating, before scanning the suffix.
  defp right_tip(bin, limits, offset, {nodes, limit} = budget, 0, levels, status)
       when byte_size(bin) >= 36 do
    if left_turns?(bin) do
      remaining = min(limit, levels + byte_size(bin)) - levels
      dec_path(bin, limits, offset, {nodes, remaining}, status)
    else
      dec_event(bin, limits, offset, budget, levels, status)
    end
  end

  defp right_tip(bin, limits, offset, budget, depth, levels, status),
    do: dec_event(bin, limits, offset, budget, depth + levels, status)

  defp left_turns?(<<104, 3, 97, _, 104, 3, 97, _, 104, 3, 97, _, _::binary>>), do: true

  defp left_turns?(
         <<104, 3, 97, _, 104, 3, 97, _, 97, 0, 104, 3, 97, _, 104, 3, 97, _, _::binary>>
       ),
       do: true

  defp left_turns?(_), do: false

  # Each complete step still needs a right child at a depth the scan allowed.
  defp remaining_nodes(:infinity, _), do: :infinity
  defp remaining_nodes(nodes, levels) when nodes == 2 * levels, do: fail(:too_many_nodes)
  defp remaining_nodes(nodes, levels), do: nodes - 2 * levels

  defp scan_bytes(bytes, nodes, max_depth, depth) do
    steps = div(bytes, 6)
    steps = if max_depth >= depth + steps, do: steps, else: max_depth - depth
    steps = if nodes == :infinity, do: steps, else: min(steps, div(nodes, 2))
    6 * steps
  end

  # Both bases are non-negative. The two left paths bound every counter
  # in the pair, but only the bases carry over to the right child.
  defp pair_offset(_, _, _, _, _, :infinity), do: 0

  defp pair_offset(offset, n, l, m, k, max) do
    first = offset + n
    check_limit(first + l, max)
    next = first + m
    check_limit(next + k, max)
    next
  end

  # Zero leaves add nothing to the cumulative limit, so the deeper base
  # bounds both paths.
  defp scan_right(
         <<104, 3, 97, n, 97, 0, 104, 3, 97, m, 97, 0, rest::binary>>,
         offset,
         max,
         zeros
       ),
       do: scan_right(rest, counter_offset(offset, n + m, max), max, zeros)

  defp scan_right(<<104, 3, 97, n, 97, l, 104, 3, 97, m, 97, k, rest::binary>>, offset, max, _),
    do: scan_right(rest, pair_offset(offset, n, l, m, k, max), max, false)

  defp scan_right(rest, offset, _max, zeros), do: {rest, offset, zeros}

  defp build_right(_bin, pos, tree, status, _) when pos < 0, do: {tree, status}

  # When every left leaf is zero, only a zero at the end can collapse a pair.
  defp build_right(bin, pos, r, status, true) when r !== 0,
    do: {build_zero_right(bin, pos, r), status}

  defp build_right(bin, pos, r, status, zeros) do
    n = :binary.at(bin, pos)
    l = :binary.at(bin, pos + 2)
    build_right(bin, pos - 6, {n, l, r}, Normal.event(status, n, l, r), zeros)
  end

  defp build_zero_right(bin, pos, r) when pos >= 6 do
    inner = {:binary.at(bin, pos), 0, r}
    build_zero_right(bin, pos - 12, {:binary.at(bin, pos - 6), 0, inner})
  end

  defp build_zero_right(bin, pos, r) when pos >= 0, do: {:binary.at(bin, pos), 0, r}
  defp build_zero_right(_, _, r), do: r

  defp scan_left(<<104, 3, 97, n, 104, 3, 97, m, rest::binary>>, offset, max),
    do: scan_left(rest, counter_offset(offset, n + m, max), max)

  defp scan_left(<<104, 3, 97, n, rest::binary>>, offset, max),
    do: scan_left(rest, counter_offset(offset, n, max), max)

  defp scan_left(rest, offset, _max), do: {rest, offset}

  # Only zero siblings are known to fit without further counter checks.
  # Any other sibling must be parsed before deciding on trailing data.
  defp zero_siblings?(<<>>, 0), do: true

  defp zero_siblings?(<<97, 0, 97, 0, rest::binary>>, n) when n >= 2,
    do: zero_siblings?(rest, n - 2)

  defp zero_siblings?(<<97, 0, rest::binary>>, n) when n > 0, do: zero_siblings?(rest, n - 1)
  defp zero_siblings?(<<_, _, _::binary>>, n) when n > 0, do: false
  defp zero_siblings?(_, _), do: fail(:malformed)

  defp build_left(_, pos, tree) when pos < 0, do: tree
  defp build_left(bin, pos, tree), do: build_left(bin, pos - 4, {:binary.at(bin, pos), tree, 0})

  defp build_left(_, pos, tree, rest, _, _, status) when pos < 0,
    do: {tree, rest, @unbounded_tree, status}

  defp build_left(bin, pos, l, <<97, 0, rest::binary>>, limits, offset, status) when l !== 0 do
    n = :binary.at(bin, pos)
    build_left(bin, pos - 4, {n, l, 0}, rest, limits, parent_offset(offset, n, limits), status)
  end

  defp build_left(bin, pos, l, rest, limits, offset, status) do
    n = :binary.at(bin, pos)
    {r, rest, _, status} = dec_event(rest, limits, offset, @unbounded_tree, 1, status)

    build_left(
      bin,
      pos - 4,
      {n, l, r},
      rest,
      limits,
      parent_offset(offset, n, limits),
      Normal.event(status, n, l, r)
    )
  end

  defp parent_offset(_, _, {:infinity, _}), do: 0
  defp parent_offset(offset, n, _), do: offset - n

  defp do_dec_event(<<104, 3, rest::binary>>, limits, offset, budget, depth, status),
    do: event_children(rest, limits, offset, budget, depth, status)

  defp do_dec_event(<<105, 3::32-big, rest::binary>>, limits, offset, budget, depth, status),
    do: event_children(rest, limits, offset, budget, depth, Normal.canonical(status, false))

  defp do_dec_event(bin, limits, offset, budget, _depth, status) do
    offset = if is_list(offset), do: {:leaf, offset}, else: offset
    {n, _total, rest, status} = dec_event_int(bin, limits, offset, status)
    {n, rest, budget, status}
  end

  defp event_children(rest, limits, offset, budget, depth, status) do
    {n, child_offset, rest, status} = dec_event_int(rest, limits, offset, status)
    {l, rest, budget, status} = dec_event(rest, limits, child_offset, budget, depth, status)
    {r, rest, budget, status} = dec_event(rest, limits, child_offset, budget, depth, status)
    {{n, l, r}, rest, budget, Normal.event(status, n, l, r)}
  end

  defp dec_event_int(<<97, n::8, rest::binary>>, {max, _max_bytes}, offset, status) do
    {n, counter_offset(offset, n, max), rest, status}
  end

  defp dec_event_int(
         <<98, n::32-big-signed, rest::binary>>,
         {max, _max_bytes},
         offset,
         status
       ) do
    if n < 0 do
      {-1, offset, rest, invalid_event(status)}
    else
      {n, counter_offset(offset, n, max), rest, Normal.canonical(status, n > @max_small_int)}
    end
  end

  defp dec_event_int(
         <<110, len::8, sign::8, digits::binary-size(len), rest::binary>>,
         limits,
         offset,
         status
       ) do
    dec_big(len, sign, digits, rest, limits, offset, Normal.canonical(status, len >= 4))
  end

  defp dec_event_int(
         <<111, len::32-big, sign::8, digits::binary-size(len), rest::binary>>,
         limits,
         offset,
         status
       ) do
    dec_big(len, sign, digits, rest, limits, offset, Normal.canonical(status, len >= 256))
  end

  defp dec_event_int(_bin, _limits, _offset, _status), do: fail(:malformed)

  defp invalid_event(:invalid_id), do: :invalid_id
  defp invalid_event(_), do: :invalid_event

  defp dec_big(len, sign, digits, rest, limits, offset, status) do
    case effective_len(digits, len) do
      0 -> {0, offset, rest, Normal.canonical(status, false)}
      _eff when sign != 0 -> {-1, offset, rest, invalid_event(status)}
      eff -> dec_pos_big(eff, len, digits, rest, limits, offset, status)
    end
  end

  defp dec_pos_big(eff, len, digits, rest, {max, max_bytes}, offset, status) do
    check_width(eff, max_bytes, max)
    status = Normal.canonical(status, big_canonical?(eff, len, :binary.at(digits, eff - 1)))
    slice = if eff == len, do: digits, else: binary_part(digits, 0, eff)
    n = :binary.decode_unsigned(slice, :little)
    {n, counter_offset(offset, n, max), rest, status}
  end

  # With high zero bytes stripped, a positive integer needs at least one
  # bit in its highest byte. The exact value is checked by counter_offset/3.
  defp check_width(eff, :scalar, max) do
    if Bitwise.bsr(max, 8 * (eff - 1)) == 0, do: fail(:counter_too_large)
  end

  defp check_width(eff, max_bytes, _), do: check_limit(eff, max_bytes)

  defp big_canonical?(eff, len, msb), do: eff == len and (eff > 4 or (eff == 4 and msb >= 128))

  defp counter_offset(_, _, :infinity), do: 0

  defp counter_offset(offset, n, max) when is_integer(offset) do
    total = offset + n
    check_limit(total, max)
    total
  end

  defp counter_offset(offset, n, max) do
    case CounterBudget.advance(offset, n, max) do
      :overflow -> fail(:counter_too_large)
      next -> next
    end
  end

  defp check_limit(_val, :infinity), do: :ok
  defp check_limit(val, max) when val <= max, do: :ok
  defp check_limit(_val, _max), do: fail(:counter_too_large)

  defp effective_len(_digits, 0), do: 0

  defp effective_len(digits, len) do
    if :binary.at(digits, len - 1) == 0 do
      effective_len(digits, len - 1)
    else
      len
    end
  end

  # ---------------------------------------------------------------------------
  # Tree budget
  # ---------------------------------------------------------------------------

  defp take_node({:infinity, :infinity} = budget, _depth), do: budget

  defp take_node({nodes, max_depth} = budget, depth) do
    if max_depth != :infinity and depth > max_depth, do: fail(:too_deep)

    case nodes do
      :infinity -> budget
      0 -> fail(:too_many_nodes)
      n -> {n - 1, max_depth}
    end
  end

  @spec fail(:malformed | :counter_too_large | :too_deep | :too_many_nodes) :: no_return
  defp fail(reason), do: throw({__MODULE__, reason})
end
