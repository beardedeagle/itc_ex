defmodule ITC.Id do
  @moduledoc """
  An id tree describes which parts of the interval [0, 1) a stamp owns.

    * `0` means the stamp owns none of this interval.
    * `1` means it owns the entire interval.
    * `{l, r}` describes the left and right halves separately.

  In normal form, `{0, 0}` reduces to `0` and `{1, 1}` to `1` anywhere in
  the tree. `split/1` and `sum/2` take and return trees in normal form.
  You can normalize or count the nodes of any well-formed id tree.

  Invalid inputs raise `ArgumentError`. You can pass any term to `normal?/1`.
  """

  import ITC.Normal, only: [id_branch: 2]

  @compile {:inline, do_norm: 1, normal!: 1, normal?: 1, do_sum: 2, split: 1}
  @compile {:inline, split_run: 3, restore: 4}

  @typedoc "An id tree. Use normal form for `split/1` and `sum/2`."
  @type t :: 0 | 1 | {t, t}

  @typedoc "A nonzero id in normal form."
  @type owning :: 1 | {t, t}

  @doc """
  Normalizes one node whose children are already normalized.

      iex> ITC.Id.norm({1, 1})
      1
      iex> ITC.Id.norm({1, 0})
      {1, 0}
  """
  @spec norm(t) :: t
  def norm(id) when id in [0, 1], do: id

  def norm({l, r} = id) do
    normal!(l)
    normal!(r)
    do_norm(id)
  end

  def norm(_), do: invalid!()

  defp do_norm({0, 0}), do: 0
  defp do_norm({1, 1}), do: 1
  defp do_norm(id), do: id

  @doc """
  Normalizes a well-formed id tree bottom-up.
  Reuses unchanged subtrees and raises `ArgumentError` for a malformed tree.

      iex> ITC.Id.normalize({{1, 1}, {0, {0, 0}}})
      {1, 0}
  """
  @spec normalize(t) :: t
  def normalize(id), do: do_normalize(id) || id

  defp do_normalize({l, r}) do
    left = do_normalize(l)
    right = do_normalize(r)
    if left != nil or right != nil or not id_branch(l, r), do: do_norm({left || l, right || r})
  end

  defp do_normalize(id) when id in [0, 1], do: nil
  defp do_normalize(_), do: invalid!()

  @doc """
  Splits an id into two disjoint ids whose union is the original.
  Raises `ArgumentError` if the input is malformed or not normalized.

      iex> ITC.Id.split(1)
      {{1, 0}, {0, 1}}
      iex> ITC.Id.split({1, 0})
      {{{1, 0}, 0}, {{0, 1}, 0}}
  """
  @spec split(t) :: {t, t}
  def split(0), do: {0, 0}
  def split(1), do: {{1, 0}, {0, 1}}
  def split({0, 0}), do: invalid!()
  def split({1, 1}), do: invalid!()

  def split({0, {0, r}}) when r !== 0, do: split_run(r, :right, 2)
  def split({{l, 0}, 0}) when l !== 0, do: split_run(l, :left, 2)

  def split({0, r}) do
    {r1, r2} = split(r)
    {{0, r1}, {0, r2}}
  end

  def split({l, 0}) do
    {l1, l2} = split(l)
    {{l1, 0}, {l2, 0}}
  end

  def split({l, r}) do
    normal!(l)
    normal!(r)
    {{l, 0}, {0, r}}
  end

  def split(_), do: invalid!()

  # Repeated forks can leave a long path of empty siblings. Count them until
  # the split, but leave reducible pairs for split/1 to reject.
  defp split_run({0, r}, :right, depth) when r !== 0, do: split_run(r, :right, depth + 1)
  defp split_run({l, 0}, :left, depth) when l !== 0, do: split_run(l, :left, depth + 1)

  defp split_run(id, side, depth) do
    {a, b} = split(id)
    restore(a, b, side, depth)
  end

  defp restore(a, b, _, 0), do: {a, b}

  defp restore(a, b, :right, depth) when depth >= 2,
    do: restore({0, {0, a}}, {0, {0, b}}, :right, depth - 2)

  defp restore(a, b, :left, depth) when depth >= 2,
    do: restore({{a, 0}, 0}, {{b, 0}, 0}, :left, depth - 2)

  defp restore(a, b, :right, 1), do: {{0, a}, {0, b}}
  defp restore(a, b, :left, 1), do: {{a, 0}, {b, 0}}

  @doc """
  Sums two disjoint ids.

  The paper leaves `sum` undefined for overlapping ids. If two owners
  record events in the same region, you can't always tell the events apart.
  `sum/2` returns `{:error, :overlapping_ids}` in that case.

  Raises `ArgumentError` if either id is malformed or isn't in normal form,
  even if the ids overlap elsewhere in the tree.

      iex> {a, b} = ITC.Id.split(1)
      iex> ITC.Id.sum(a, b)
      {:ok, 1}
      iex> ITC.Id.sum(1, {1, 0})
      {:error, :overlapping_ids}
  """
  @spec sum(t, t) :: {:ok, t} | {:error, :overlapping_ids}
  def sum(0, id), do: {:ok, normal!(id)}
  def sum(id, 0), do: {:ok, normal!(id)}

  def sum(id, id) do
    normal!(id)
    {:error, :overlapping_ids}
  end

  def sum(a, b) do
    {:ok, do_sum(a, b)}
  catch
    :throw, {__MODULE__, :overlapping_ids} ->
      # Overlap can short-circuit before a malformed sibling is visited.
      normal!(a)
      normal!(b)
      {:error, :overlapping_ids}
  end

  defp do_sum(0, id), do: normal!(id)
  defp do_sum(id, 0), do: normal!(id)

  defp do_sum({0, 1}, {1, 0}), do: 1
  defp do_sum({1, 0}, {0, 1}), do: 1

  # On a shared path the opposite halves can already partition their interval.
  defp do_sum({l1, r1}, {l2, r2})
       when is_tuple(l1) and is_tuple(l2) and r1 in [0, 1] and r2 in [0, 1] and r1 !== r2,
       do: do_norm({do_sum(l1, l2), 1})

  defp do_sum({l1, r1}, {l2, r2})
       when is_tuple(r1) and is_tuple(r2) and l1 in [0, 1] and l2 in [0, 1] and l1 !== l2,
       do: do_norm({1, do_sum(r1, r2)})

  defp do_sum({l1, r1}, {l2, r2}) when id_branch(l1, r1) and id_branch(l2, r2),
    do: do_norm({do_sum(l1, l2), do_sum(r1, r2)})

  defp do_sum({_, _}, {_, _}), do: invalid!()
  defp do_sum(_, _), do: throw({__MODULE__, :overlapping_ids})

  @doc """
  Returns `true` for an id tree in normal form and `false` for anything else.

      iex> ITC.Id.normal?({1, 0})
      true
      iex> ITC.Id.normal?({1, 1})
      false
      iex> ITC.Id.normal?({2, 0})
      false
  """
  @spec normal?(term) :: boolean
  def normal?(0), do: true
  def normal?(1), do: true
  def normal?({l, r}) when l in [0, 1] and r in [0, 1], do: l != r
  def normal?({l, r}) when l in [0, 1], do: normal?(r)
  def normal?({l, r}) when r in [0, 1], do: normal?(l)
  def normal?({l, r}), do: normal?(l) and normal?(r)
  def normal?(_), do: false

  @doc "Number of nodes in a well-formed tree. Raises `ArgumentError` otherwise."
  @spec node_count(t) :: pos_integer
  def node_count(id), do: do_node_count(id)

  defp do_node_count({l, r}), do: 1 + do_node_count(l) + do_node_count(r)
  defp do_node_count(id) when id in [0, 1], do: 1
  defp do_node_count(_), do: invalid!()

  defp normal!(id) when id in [0, 1], do: id

  defp normal!(id) do
    unless normal?(id), do: invalid!()
    id
  end

  @spec invalid!() :: no_return
  defp invalid!, do: raise(ArgumentError, "invalid id tree or normalization precondition")
end
