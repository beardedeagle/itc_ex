defmodule ITC.CounterBudget do
  @moduledoc false
  # Both children start with the same limit. Sharing the high digits saves
  # us from keeping a full copy of a large integer at every pending branch.

  import Bitwise

  @width 256
  @base bsl(1, @width)

  @typedoc "The sum so far, or the remaining limit as a list of digits."
  @type offset :: non_neg_integer | [integer]

  @doc """
  Checks a branch or leaf against the counter limit. Returns the updated
  offset or `:overflow`. For a leaf with a list of digits, the offset stays
  the same because there are no children to pass it to.
  """
  @spec advance(offset | {:leaf, [integer]}, non_neg_integer, non_neg_integer | :infinity) ::
          offset | :overflow
  def advance(_, _, :infinity), do: 0

  def advance({:leaf, remaining}, n, _) do
    if fits?(remaining, n), do: remaining, else: :overflow
  end

  def advance(remaining, n, _) when is_list(remaining), do: spend(remaining, n)

  def advance(offset, n, max) do
    total = offset + n

    if total > max, do: :overflow, else: total
  end

  @doc "Checks whether a leaf fits without changing the limit for its sibling."
  @spec fits?(offset, non_neg_integer, non_neg_integer | :infinity) :: boolean
  def fits?(_, _, :infinity), do: true
  def fits?(offset, n, max) when is_integer(offset), do: offset + n <= max
  def fits?(remaining, n, _), do: fits?(remaining, n)

  @doc """
  Initializes the counter state for a validated decoder limit.

  Returns zero for `:infinity` and limits up to 256 bits. For larger limits
  it returns the digits of the limit, least significant first.
  """
  @spec start(non_neg_integer | :infinity) :: 0 | [non_neg_integer]
  def start(:infinity), do: 0
  def start(max) when max < @base, do: 0
  def start(max), do: digits(max)

  @doc """
  Subtracts a non-negative event base from the remaining limit on this path.

  Returns the digits left for the children, dropping leading zeros. The
  low digit can be negative until we borrow from a higher one. An empty
  list means we've used the entire limit. Returns `:overflow` if the
  cumulative counter exceeds it.
  """
  @spec spend([integer], non_neg_integer) :: [integer] | :overflow
  def spend(remaining, 0), do: remaining
  def spend([digit | rest], n) when n <= digit, do: prepend(digit - n, rest)

  # Two higher digits contribute at least base^2. Deferring the borrow keeps
  # siblings from copying the same run of zeros.
  def spend([digit | [_, _ | _] = rest], n) when n < @base and digit - n > -@base,
    do: [digit - n | rest]

  def spend([digit | rest], n) when digit < 0, do: subtract([0 | rest], digits(n - digit), 0)
  def spend(remaining, n) when n < @base, do: subtract(remaining, [n], 0)
  def spend(remaining, n), do: subtract(remaining, digits(n), 0)

  @doc """
  Returns `true` if the leaf fits in the remaining limit. A leaf has no
  children, so there's no need to build a new list of digits.
  """
  @spec fits?([integer], non_neg_integer) :: boolean
  def fits?([], n), do: n == 0

  # A deferred borrow still leaves at least one significant higher digit.
  def fits?([digit | rest], n) when n < @base, do: rest != [] or n <= digit

  def fits?([digit | rest], n) when digit < 0,
    do: fits_digits?([0 | rest], digits(n - digit), true)

  def fits?(remaining, n), do: fits_digits?(remaining, digits(n), true)

  # Each more significant difference overrides the result for the lower digits.
  defp fits_digits?(remaining, [], fits), do: remaining != [] or fits
  defp fits_digits?([], _digits, _fits), do: false

  defp fits_digits?([digit | rest], [n | more], fits) do
    fits_digits?(rest, more, n < digit or (n == digit and fits))
  end

  defp digits(n) do
    bytes = :binary.encode_unsigned(n)
    padding = Integer.mod(-bit_size(bytes), @width)
    padded = <<0::size(padding), bytes::binary>>

    for <<digit::@width <- padded>>, reduce: [] do
      rest -> [digit | rest]
    end
  end

  defp subtract(remaining, [], 0), do: remaining
  defp subtract([], _, _), do: :overflow
  defp subtract(remaining, [], 1), do: subtract(remaining, [1], 0)

  defp subtract([digit | rest], [n | more], borrow) do
    diff = digit - n - borrow

    case subtract(rest, more, if(diff < 0, do: 1, else: 0)) do
      :overflow -> :overflow
      remaining -> prepend(band(diff, @base - 1), remaining)
    end
  end

  defp prepend(0, []), do: []
  defp prepend(digit, rest), do: [digit | rest]
end
