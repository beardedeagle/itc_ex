defmodule ITC.Event do
  @moduledoc """
  An event tree records a stamp's history as a counter at each point in [0, 1).

    * An integer `n` gives every point in the interval the same count.
    * In `{n, l, r}`, add `n` to the counts in `l` for the left half and to
      the counts in `r` for the right half.

  In normal form, at least one child of every branch has a minimum of `0`.
  If both children are the same integer `m`, `{n, m, m}` reduces to `n + m`.

  History operations require normal form. You can normalize any well-formed
  tree or pass it to `max_of/1`, `node_count/1` and the arithmetic helpers.
  `lift/2` and `sink/2` take signed offsets and leave the children alone.
  The result can have a negative root, which falls outside `t()`.

  Invalid inputs raise `ArgumentError`. You can pass any term to `normal?/1`.
  """

  alias ITC.Id
  import ITC.Normal, only: [event_branch: 3]

  @compile {:inline, shift: 2, base: 1, do_max: 1}
  @compile {:inline, compare_leaves: 6, combine: 8, join_value: 3}
  @compile {:inline, normal!: 1, normal?: 1}
  @compile {:inline, fill_branch: 2, fill_child: 6, grow_event: 2, grow_children: 7}
  @compile {:inline, compare_normal: 3, do_norm: 1}

  @typedoc "An event tree. History operations require normal form."
  @type t :: non_neg_integer | {non_neg_integer, t, t}

  # The paper's N must exceed the maximum id depth so expanding a leaf always
  # costs more than following an existing path.
  @expand_cost Bitwise.bsl(1, 32)

  # Beyond the immediate integer range on a 64-bit BEAM, carrying an
  # offset can allocate a new bignum at every descendant.
  @wide_base Bitwise.bsl(1, 59)

  @doc """
  Normalizes one node whose children are already normalized.

      iex> ITC.Event.norm({2, 1, 1})
      3
      iex> ITC.Event.norm(3)
      3
      iex> ITC.Event.norm({2, {2, 1, 0}, 3})
      {4, {0, 1, 0}, 1}
  """
  @spec norm(t) :: t
  def norm(n) when is_integer(n) and n >= 0, do: n

  def norm({n, l, r} = e) when is_integer(n) and n >= 0 do
    normal!(l)
    normal!(r)
    do_norm(e)
  end

  def norm(_), do: invalid!()

  defp do_norm({n, l, r} = e) do
    if event_branch(n, l, r), do: e, else: do_norm(n, l, r)
  end

  defp do_norm(n, l, r) when is_integer(l) and l === r, do: n + l

  defp do_norm(n, l, r) do
    case min(base(l), base(r)) do
      0 -> {n, l, r}
      m -> {n + m, shift(l, -m), shift(r, -m)}
    end
  end

  @doc """
  Normalizes a well-formed event tree bottom-up.
  Reuses unchanged subtrees and raises `ArgumentError` for a malformed tree.

      iex> ITC.Event.normalize({1, {0, 2, 2}, {3, 0, 0}})
      {3, 0, 1}
  """
  @spec normalize(t) :: t
  def normalize(e), do: do_normalize(e) || e

  # nil marks unchanged subtrees without comparing their descendants again.
  defp do_normalize({n, l, r}) when is_integer(n) and n >= 0 do
    left = do_normalize(l)
    right = do_normalize(r)

    if left != nil or right != nil or not event_branch(n, l, r),
      do: do_norm({n, left || l, right || r})
  end

  defp do_normalize(n) when is_integer(n) and n >= 0, do: nil
  defp do_normalize(_), do: invalid!()

  defguardp leaves(l, r) when is_integer(l) and is_integer(r)
  defguardp counters(l, r) when leaves(l, r) and l >= 0 and r >= 0

  @doc """
  Adds the signed integer `m` to the root of a well-formed tree `e`,
  shifting every point by `m`. Returns the shifted tree with its children
  unchanged, even if the resulting root is negative.

  Accepts unnormalized trees. Raises `ArgumentError` for a malformed tree
  or a non-integer offset.
  """
  @spec lift(t, integer) :: integer | {integer, t, t}
  def lift(e, m) when is_integer(m) do
    check_tree!(e)
    shift(e, m)
  end

  def lift(_, _), do: invalid!()

  defp check_tree!(n) when is_integer(n) and n >= 0, do: :ok
  defp check_tree!({n, l, r}) when is_integer(n) and n >= 0 and counters(l, r), do: :ok

  defp check_tree!({n, l, r}) when is_integer(n) and n >= 0 do
    check_tree!(l)
    check_tree!(r)
  end

  defp check_tree!(_), do: invalid!()

  defp shift(e, 0), do: e
  defp shift(n, m) when is_integer(n), do: n + m
  defp shift({n, l, r}, m), do: {n + m, l, r}

  @doc """
  Subtracts the signed integer `m` from the root of `e`.
  Returns the same result as `lift(e, -m)` and raises `ArgumentError`
  for a malformed tree or a non-integer offset.
  """
  @spec sink(t, integer) :: integer | {integer, t, t}
  def sink(e, m) when is_integer(m), do: lift(e, -m)
  def sink(_, _), do: invalid!()

  @doc "Minimum value of a normalized tree."
  @spec min_of(t) :: non_neg_integer
  def min_of(e) do
    normal!(e)
    base(e)
  end

  defp base(n) when is_integer(n), do: n
  defp base({n, _l, _r}), do: n

  @doc "Returns the maximum value of `e`. Raises `ArgumentError` for a malformed tree."
  @spec max_of(t) :: non_neg_integer
  def max_of(e), do: do_max(e)

  defp do_max(n) when is_integer(n) and n >= 0, do: n

  defp do_max({n, l, r}) when is_integer(n) and n >= 0 and counters(l, r),
    do: n + max(l, r)

  defp do_max({n, 0, r}) when is_integer(n) and n >= 0, do: n + do_max(r)
  defp do_max({n, l, 0}) when is_integer(n) and n >= 0, do: n + do_max(l)

  defp do_max({n, l, r}) when is_integer(n) and n >= 0,
    do: n + max(do_max(l), do_max(r))

  defp do_max(_), do: invalid!()

  @doc """
  Returns `true` if the count in `a` is less than or equal to the count in
  `b` at every point in the interval.

  The comparison adds up the offsets on each path as it goes. This avoids
  building intermediate trees with `lift/2`. Large counters can still
  require heap allocations.

  Raises `ArgumentError` if either tree is malformed or isn't in normal form.

      iex> ITC.Event.leq?({0, 1, 0}, 1)
      true
      iex> ITC.Event.leq?({0, 1, 0}, {0, 0, 1})
      false
  """
  @spec leq?(t, t) :: boolean
  def leq?(a, b), do: compare(a, b, :leq)

  @doc false
  @spec relation(t, t) :: :eq | :lt | :gt | :concurrent
  def relation(a, b), do: compare(a, b, :relation)

  # Equal bases and matching zero halves cancel. Check normal form as we
  # descend, without repeating structural equality on every suffix.
  defp compare({n, 0, a}, {n, 0, b}, mode)
       when is_integer(n) and n >= 0 and a !== 0 and b !== 0,
       do: compare(a, b, mode)

  defp compare({n, a, 0}, {n, b, 0}, mode)
       when is_integer(n) and n >= 0 and a !== 0 and b !== 0,
       do: compare(a, b, mode)

  defp compare({n, 0, a}, {n, b, 0}, mode)
       when is_integer(n) and n >= 0 and leaves(a, b) and a > 0 and b > 0,
       do: if(mode == :leq, do: false, else: :concurrent)

  defp compare({n, a, 0}, {n, 0, b}, mode)
       when is_integer(n) and n >= 0 and leaves(a, b) and a > 0 and b > 0,
       do: if(mode == :leq, do: false, else: :concurrent)

  defp compare(a, b, :leq) when counters(a, b), do: a <= b
  defp compare(a, b, :relation) when counters(a, b), do: rel(a, b)

  defp compare(a, a, mode) do
    normal!(a)
    if mode == :leq, do: true, else: :eq
  end

  # With equal bases, a positive minimum on one half forces a zero
  # minimum on the other. Opposite minima rule out both orders.
  defp compare({n, {l1, _, _}, {r1, _, _}} = a, {n, {l2, _, _}, {r2, _, _}} = b, :relation)
       when (l1 > 0 and r2 > 0) or (r1 > 0 and l2 > 0) do
    normal!(a)
    normal!(b)
    :concurrent
  end

  defp compare(a, b, :leq), do: checked(a, b, :leq) in [:lt, :eq]
  defp compare(a, b, :relation), do: checked(a, b, :relation)

  defp leq(n1, o1, n2, o2) when is_integer(n1) and is_integer(n2), do: n1 + o1 <= n2 + o2
  defp leq(n1, o1, {n2, _, _}, o2) when is_integer(n1), do: n1 + o1 <= n2 + o2

  defp leq({n1, l1, r1}, o1, n2, o2) when is_integer(n2) do
    b1 = n1 + o1
    b1 <= n2 + o2 and leq(l1, b1, n2, o2) and leq(r1, b1, n2, o2)
  end

  defp leq({n1, l1, r1}, o1, {n2, l2, r2}, o2) do
    d = n2 + o2 - (n1 + o1)
    d >= 0 and leq(l1, 0, l2, d) and leq(r1, 0, r2, d)
  end

  defp rel(n1, n2) when is_integer(n1) and is_integer(n2) do
    cond do
      n1 < n2 -> :lt
      n1 > n2 -> :gt
      true -> :eq
    end
  end

  defp rel(n1, {n2, _, _} = e2) when is_integer(n1) do
    cond do
      n1 <= n2 -> :lt
      leq(e2, 0, n1, 0) -> :gt
      true -> :concurrent
    end
  end

  defp rel({n1, _, _} = e1, n2) when is_integer(n2) do
    cond do
      n2 <= n1 -> :gt
      leq(e1, 0, n2, 0) -> :lt
      true -> :concurrent
    end
  end

  defp rel({n1, l1, r1}, {n2, l2, r2}) when n1 < n2 do
    d = n2 - n1
    if leq(l1, 0, l2, d) and leq(r1, 0, r2, d), do: :lt, else: :concurrent
  end

  defp rel({n1, l1, r1}, {n2, l2, r2}) when n1 > n2 do
    d = n1 - n2
    if leq(l2, 0, l1, d) and leq(r2, 0, r1, d), do: :gt, else: :concurrent
  end

  @doc """
  Returns the normalized pointwise maximum of event trees `a` and `b`.

  If one history already includes the other, `join/2` reuses that tree.
  Raises `ArgumentError` if either input is malformed or not normalized.

      iex> ITC.Event.join({0, 1, 0}, {0, 0, 1})
      1
  """
  @spec join(t, t) :: t
  def join(a, b) when is_integer(a) and a >= 0 and is_integer(b) and b >= 0, do: max(a, b)

  def join(a, a) do
    normal!(a)
    a
  end

  def join(a, b), do: join_value(checked(a, b, :join), a, b)

  defguardp decisive_left(left, mode)
            when left == :concurrent or (mode == :leq and left == :gt)

  # Equal bases cancel. Check each branch before descending, keeping the
  # original inputs intact for validation when an offset would be needed.
  defp checked(a, b, _) when counters(a, b), do: rel(a, b)

  defp checked({n, l1, r1}, {n, l2, r2}, mode)
       when event_branch(n, l1, r1) and event_branch(n, l2, r2) do
    if counters(l1, r1) and counters(l2, r2) do
      compare_leaves(n, l1, r1, l2, r2, mode)
    else
      left = checked(l1, l2, mode)

      cond do
        decisive_left(left, mode) ->
          normal!(r1)
          normal!(r2)
          left

        # Once the left half satisfies <=, only the right half can disprove it.
        mode == :leq or (mode == :relation and left == :eq) ->
          checked(r1, r2, mode)

        true ->
          right = checked(r1, r2, mode)
          combine(left, right, n, l1, r1, l2, r2, mode)
      end
    end
  end

  # Align scalar halves directly, without lifting any intermediate tree.
  defp checked({n1, l1, r1}, {n2, l2, r2}, mode)
       when counters(l1, r1) and counters(l2, r2) and event_branch(n1, l1, r1) and
              event_branch(n2, l2, r2) do
    if n1 < n2 do
      d = n2 - n1
      compare_leaves(n1, l1, r1, l2 + d, r2 + d, mode)
    else
      d = n1 - n2
      compare_leaves(n2, l1 + d, r1 + d, l2, r2, mode)
    end
  end

  # The higher base is a lower bound everywhere. If it covers the other
  # tree's maximum, no descendant needs the (possibly wide) difference.
  defp checked({na, _, _} = a, {nb, _, _} = b, mode) when nb >= @wide_base and na < nb do
    high = normal_max(a)
    normal!(b)
    if high <= nb, do: :lt, else: compare_normal(a, b, mode)
  end

  defp checked({na, _, _} = a, {nb, _, _} = b, mode) when na >= @wide_base and na > nb do
    normal!(a)
    high = normal_max(b)
    if high <= na, do: :gt, else: compare_normal(a, b, mode)
  end

  defp checked(a, b, mode) do
    normal!(a)
    normal!(b)
    compare_normal(a, b, mode)
  end

  defp compare_normal(a, b, :join), do: do_join(a, b)
  defp compare_normal(a, b, :relation), do: rel(a, b)
  defp compare_normal(a, b, :leq), do: if(leq(a, 0, b, 0), do: :lt, else: :gt)

  # A relation selects an existing input. Only concurrent histories need a new tree.
  @spec do_join(t, t) :: :eq | :lt | :gt | t
  defp do_join(n1, n2) when is_integer(n1) and is_integer(n2), do: rel(n1, n2)
  defp do_join(n, {base, _, _}) when is_integer(n) and n <= base, do: :lt
  defp do_join({base, _, _}, n) when is_integer(n) and n <= base, do: :gt

  defp do_join(n1, {n2, l2, r2}) when is_integer(n1) do
    d = n1 - n2
    join_children(n2, d, d, l2, r2)
  end

  defp do_join({n1, l1, r1}, n2) when is_integer(n2) do
    d = n2 - n1
    join_children(n1, l1, r1, d, d)
  end

  defp do_join({n, l1, r1}, {n, l2, r2}), do: join_children(n, l1, r1, l2, r2)

  defp do_join({n1, l1, r1}, {n2, l2, r2}) when n1 > n2 do
    d = n1 - n2
    join_children(n2, shift(l1, d), shift(r1, d), l2, r2)
  end

  defp do_join({n1, l1, r1}, {n2, l2, r2}) do
    d = n2 - n1
    join_children(n1, l1, r1, shift(l2, d), shift(r2, d))
  end

  defp join_children(n, l1, r1, l2, r2) when leaves(l1, r1) and leaves(l2, r2),
    do: compare_leaves(n, l1, r1, l2, r2, :join)

  defp join_children(n, l1, r1, l2, r2) do
    combine(do_join(l1, l2), do_join(r1, r2), n, l1, r1, l2, r2, :join)
  end

  defp compare_leaves(n, l1, r1, l2, r2, mode) do
    cond do
      l1 == l2 and r1 == r2 -> :eq
      l1 <= l2 and r1 <= r2 -> :lt
      l1 >= l2 and r1 >= r2 -> :gt
      mode != :join -> :concurrent
      true -> do_norm(n, max(l1, l2), max(r1, r2))
    end
  end

  defp combine(left, right, n, l1, r1, l2, r2, mode) do
    cond do
      left == :eq and right == :eq -> :eq
      left in [:eq, :lt] and right in [:eq, :lt] -> :lt
      left in [:eq, :gt] and right in [:eq, :gt] -> :gt
      mode != :join -> :concurrent
      true -> do_norm(n, join_value(left, l1, l2), join_value(right, r1, r2))
    end
  end

  defp join_value(:lt, _a, b), do: b
  defp join_value(:gt, a, _b), do: a
  defp join_value(:eq, a, _b), do: a
  defp join_value(merged, _a, _b), do: merged

  @doc """
  Advances the counters `id` owns without adding branches to `e`.

  If you own the entire interval, `fill/2` replaces the tree with its
  maximum. If you own one half, it fills the other half first, then raises
  yours to the larger of its own maximum and the other half's new minimum.
  If you own only parts of the two halves, it fills each independently.

  When `fill/2` returns `e` unchanged, `ITC.event/1` calls `grow/2`.
  Raises `ArgumentError` if either argument is invalid or isn't in normal form.
  """
  @spec fill(Id.t(), t) :: t
  def fill(id, e) do
    check_id!(id)
    do_fill(id, e) || e
  end

  # nil means no change. This preserves shared subtrees without comparing
  # entire results or allocating a return tuple at every visited node.
  @spec do_fill(Id.t(), t) :: t | nil
  defp do_fill(_id, n) when is_integer(n) and n >= 0, do: nil

  defp do_fill(0, e) do
    normal!(e)
    nil
  end

  defp do_fill(1, e), do: normal_max(e)

  defp do_fill(id, {n, l, r} = e) when event_branch(n, l, r), do: fill_branch(id, e)
  defp do_fill(_, _), do: invalid!()

  # Unlike max_of/1, fill must reject unnormalized descendants even when
  # the whole owned subtree is about to collapse.
  defp normal_max(n) when is_integer(n) and n >= 0, do: n

  defp normal_max({n, 0, r}) when is_integer(n) and n >= 0 and is_integer(r) and r > 0,
    do: n + r

  defp normal_max({n, l, 0}) when is_integer(n) and n >= 0 and is_integer(l) and l > 0,
    do: n + l

  defp normal_max({n, 0, r}) when is_integer(n) and n >= 0 and r !== 0,
    do: n + normal_max(r)

  defp normal_max({n, l, 0}) when is_integer(n) and n >= 0 and l !== 0,
    do: n + normal_max(l)

  defp normal_max({n, l, r}) when event_branch(n, l, r),
    do: n + max(normal_max(l), normal_max(r))

  defp normal_max(_), do: invalid!()

  # A positive scalar already exceeds the empty half and cannot be filled.
  defp fill_branch({1, 0}, {_, l, 0}) when is_integer(l) and l > 0, do: nil
  defp fill_branch({0, 1}, {_, 0, r}) when is_integer(r) and r > 0, do: nil

  defp fill_branch({1, ir}, {n, el, er}) do
    right = do_fill(ir, er)
    left = max(normal_max(el), base(right || er))
    if right != nil or left != el, do: do_norm({n, left, right || er})
  end

  defp fill_branch({il, 1}, {n, el, er}) do
    left = do_fill(il, el)
    right = max(normal_max(er), base(left || el))
    if left != nil or right != er, do: do_norm({n, left || el, right})
  end

  defp fill_branch({il, ir}, {n, el, er}) do
    left = do_fill(il, el)
    right = do_fill(ir, er)
    if left != nil or right != nil, do: do_norm({n, left || el, right || er})
  end

  # ITC.event/1 needs the updated tree but has no use for the cost.
  @doc false
  @spec record(Id.owning(), t) :: t
  def record(1, n) when is_integer(n) and n >= 0, do: n + 1

  # A scalar cannot fill. With a single owned half, expansion is forced.
  def record({1, 0}, n) when is_integer(n) and n >= 0, do: {n, 1, 0}
  def record({0, 1}, n) when is_integer(n) and n >= 0, do: {n, 0, 1}

  # With two scalar halves, fill catches up to the other half or grow
  # increments the owned one. The nonzero half is unique in normal form.
  def record({1, 0}, {n, l, 0}) when is_integer(n) and n >= 0 and is_integer(l) and l > 0,
    do: {n, l + 1, 0}

  def record({0, 1}, {n, 0, r}) when is_integer(n) and n >= 0 and is_integer(r) and r > 0,
    do: {n, 0, r + 1}

  def record({1, 0}, {n, 0, r}) when is_integer(n) and n >= 0 and is_integer(r) and r > 0,
    do: n + r

  def record({0, 1}, {n, l, 0}) when is_integer(n) and n >= 0 and is_integer(l) and l > 0,
    do: n + l

  def record(id, e) do
    check_id!(id)
    advance(id, e, :record)
  end

  @doc """
  Increments one owned leaf and returns `{tree, cost}`.

  `grow/2` picks the path that splits the fewest leaves. If several paths
  require the same number of splits, it takes the shortest one. A tie
  goes to the right branch.

  Only call `grow/2` if `fill/2` left `e` unchanged. For example, if `id`
  is `1` and `e` is a branch, `fill/2` would reduce it to a single counter.
  Calling `grow/2` on that branch raises `ArgumentError`.

  Also raises `ArgumentError` if `id` is zero, either tree is malformed or
  out of normal form, or any other part of the tree can still be filled.
  """
  @spec grow(Id.owning(), t) :: {t, non_neg_integer}
  def grow(1, n) when is_integer(n) and n >= 0, do: {n + 1, 0}

  def grow(id, e) do
    check_id!(id)
    advance(id, e, :grow)
  end

  # A partial owner opposite an empty id passes the fill decision to its
  # child. A full owner must still catch up to its sibling before growing.
  defp advance({il, 0}, {n, l, r}, mode) when is_tuple(il) and event_branch(n, l, r) do
    normal!(r)

    case advance(il, l, mode) do
      {left, cost} -> {{n, left, r}, cost + 1}
      left when r === 0 -> {n, left, 0}
      left -> do_norm({n, left, r})
    end
  end

  defp advance({0, ir}, {n, l, r}, mode) when is_tuple(ir) and event_branch(n, l, r) do
    normal!(l)

    case advance(ir, r, mode) do
      {right, cost} -> {{n, l, right}, cost + 1}
      right when l === 0 -> {n, 0, right}
      right -> do_norm({n, l, right})
    end
  end

  defp advance(id, e, mode) do
    case advance(id, e) do
      {tree, _} when mode == :record -> tree
      {_, cost} = result when is_integer(cost) -> result
      :empty when mode == :record -> raise ArgumentError, "record requires a non-zero id"
      _ -> raise ArgumentError, "grow requires a non-zero id and history unchanged by fill"
    end
  end

  defp advance(0, e) do
    normal!(e)
    :empty
  end

  defp advance({il, ir} = id, {_, _, _} = e) when is_tuple(il) and is_tuple(ir) do
    case fill_or_path(id, e, 0, [], nil) do
      {:filled, tree} -> {tree, :filled}
      {cost, path} -> {grow_at(e, Enum.reverse(path)), cost}
    end
  end

  defp advance(id, e) do
    case do_fill(id, e) do
      nil -> grow_event(id, e)
      tree -> {tree, :filled}
    end
  end

  # A partial owner needs another edge, and two partial children need two.
  # When growth cannot win, fill and validate the entire subtree as usual.
  defp fill_child({il, ir} = id, e, cost, _, _, {best_cost, _} = best)
       when cost + 1 >= best_cost or
              (is_tuple(il) and is_tuple(ir) and cost + 2 >= best_cost) do
    case do_fill(id, e) do
      nil -> best
      tree -> {:filled, tree}
    end
  end

  defp fill_child(id, e, cost, side, path, best),
    do: fill_or_path(id, e, cost, [side | path], best)

  # If either half fills, we don't need to grow. We still have to fill and
  # validate the other half.
  defp fill_or_path({il, ir}, {n, l, r}, cost, path, best)
       when is_tuple(il) and is_tuple(ir) and event_branch(n, l, r) do
    case fill_child(ir, r, cost + 1, :right, path, best) do
      {:filled, right} ->
        {:filled, do_norm({n, do_fill(il, l) || l, right})}

      best ->
        case fill_child(il, l, cost + 1, :left, path, best) do
          {:filled, left} -> {:filled, do_norm({n, left, r})}
          candidate -> candidate
        end
    end
  end

  defp fill_or_path(id, e, cost, path, best) do
    case do_fill(id, e) do
      nil -> grow_path(id, e, cost, path, best)
      tree -> {:filled, tree}
    end
  end

  # A single owning child forces the path. Search only where both can grow.
  defp grow_event(1, n), do: {n + 1, 0}

  defp grow_event(id, n) when is_integer(n) do
    {tree, cost} = grow_event(id, {n, 0, 0})
    {tree, cost + @expand_cost}
  end

  defp grow_event({0, ir}, {n, l, r}) do
    {right, cost} = grow_event(ir, r)
    {{n, l, right}, cost + 1}
  end

  defp grow_event({il, 0}, {n, l, r}) do
    {left, cost} = grow_event(il, l)
    {{n, left, r}, cost + 1}
  end

  defp grow_event(id, e) do
    {cost, reverse_path} = grow_path(id, e, 0, [], nil)
    {grow_at(e, Enum.reverse(reverse_path)), cost}
  end

  defp grow_path({il, ir}, n, cost, path, best) when is_integer(n),
    do: grow_children(il, ir, 0, 0, cost + @expand_cost + 1, path, best)

  defp grow_path({il, ir}, {_n, el, er}, cost, path, best),
    do: grow_children(il, ir, el, er, cost + 1, path, best)

  # Every candidate pays for this edge. Ties stay with the earlier right path.
  defp grow_children(_, _, _, _, cost, _, {best_cost, _} = best) when cost >= best_cost,
    do: best

  # After fill, a fully owned half is a leaf. A partial owner must go deeper.
  defp grow_children(_, 1, _, _, cost, path, _), do: {cost, [:right | path]}
  defp grow_children(1, _, _, _, cost, path, _), do: {cost, [:left | path]}

  # Below an expanded scalar another partial owner must expand again.
  defp grow_children(_, _, 0, 0, cost, _, {best_cost, _} = best)
       when cost + @expand_cost + 1 >= best_cost,
       do: best

  defp grow_children(il, ir, el, er, cost, path, best) do
    best = if ir == 0, do: best, else: grow_path(ir, er, cost, [:right | path], best)
    if il == 0, do: best, else: grow_path(il, el, cost, [:left | path], best)
  end

  defp grow_at(n, []) when is_integer(n), do: n + 1
  defp grow_at(n, path) when is_integer(n), do: grow_at({n, 0, 0}, path)
  defp grow_at({n, l, r}, [:left | path]), do: {n, grow_at(l, path), r}
  defp grow_at({n, l, r}, [:right | path]), do: {n, l, grow_at(r, path)}

  defp check_id!(id) do
    unless Id.normal?(id), do: raise(ArgumentError, "expected a normalized id tree")
  end

  defp normal!(e) do
    unless normal?(e), do: invalid!()
  end

  @doc """
  Returns `true` for an event tree in normal form and `false` for anything else.

      iex> ITC.Event.normal?({0, 1, 0})
      true
      iex> ITC.Event.normal?({0, 1, 1})
      false
      iex> ITC.Event.normal?({1, 2, 3})
      false
  """
  @spec normal?(term) :: boolean
  def normal?(n) when is_integer(n), do: n >= 0

  def normal?({n, 0, r}) when is_integer(n) and n >= 0 do
    if is_integer(r), do: r > 0, else: normal?(r)
  end

  def normal?({n, l, 0}) when is_integer(n) and n >= 0 do
    if is_integer(l), do: l > 0, else: normal?(l)
  end

  # With scalar zero halves handled above, at least one subtree must
  # have a zero base. Both descendants must still be normalized.
  def normal?({n, {0, _, _} = l, r}) when is_integer(n) and n >= 0, do: normal?(l) and normal?(r)
  def normal?({n, l, {0, _, _} = r}) when is_integer(n) and n >= 0, do: normal?(l) and normal?(r)

  def normal?(_), do: false

  @doc "Number of nodes in a well-formed tree. Raises `ArgumentError` otherwise."
  @spec node_count(t) :: pos_integer
  def node_count(e), do: do_node_count(e)

  defp do_node_count({n, l, r}) when is_integer(n) and n >= 0,
    do: 1 + do_node_count(l) + do_node_count(r)

  defp do_node_count(n) when is_integer(n) and n >= 0, do: 1
  defp do_node_count(_), do: invalid!()

  @spec invalid!() :: no_return
  defp invalid!, do: raise(ArgumentError, "invalid event tree or normalization precondition")
end
