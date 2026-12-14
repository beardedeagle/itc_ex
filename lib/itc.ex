defmodule ITC.Normal do
  @moduledoc false

  @doc "Checks whether an id branch with normalized children is already reduced."
  defguard id_branch(l, r) when not (l in [0, 1] and l === r)

  @doc """
  Checks an event branch whose children are in normal form. Two zero leaves
  reduce to the base. Otherwise at least one child's minimum must be zero.
  """
  defguard event_branch(n, l, r)
           when is_integer(n) and n >= 0 and
                  ((l === 0 and r !== 0) or (r === 0 and l !== 0) or
                     (is_tuple(l) and elem(l, 0) === 0) or
                     (is_tuple(r) and elem(r, 0) === 0))

  @typedoc "Highest-priority validation result seen while parsing both trees."
  @type status :: :ok | :invalid_id | :invalid_event | :non_canonical

  # Report parse and padding errors first, then normal form, then wire tags.
  @doc "Records a non-canonical tag unless there's a higher priority error."
  @spec canonical(status, boolean) :: status
  def canonical(:ok, false), do: :non_canonical
  def canonical(status, _), do: status

  @doc "Combines an id branch with its children's validation status."
  @spec id(status, term, term) :: status
  def id(status, l, r) when id_branch(l, r), do: status
  def id(_, _, _), do: :invalid_id

  @doc "Combines an event branch with the id and child validation status."
  @spec event(status, integer, term, term) :: status
  def event(status, n, l, r) when event_branch(n, l, r), do: status
  def event(:invalid_id, _, _, _), do: :invalid_id
  def event(_, _, _, _), do: :invalid_event
end

defmodule ITC do
  @moduledoc groups: [
               "Lifecycle & Events",
               "Messaging & Sync",
               "Causal Comparison",
               "Wire Formats",
               "Constructors & Inspection"
             ]
  @moduledoc """
  Interval Tree Clocks (Almeida, Baquero & Fonte, OPODIS 2008).

  Each participant keeps a stamp. Its **id** says which part of the interval
  [0, 1) it owns. Its **event tree** records which events it has seen.

  Call `fork/1` to add a participant and `join/2` to retire one. You don't
  have to assign globally unique ids. Joining can shrink the trees. Their
  size depends on how you've split and joined the ids, the shape of the
  trees and the counter values, even if the number of participants stays
  the same.

      iex> {a, b} = ITC.fork(ITC.seed())
      iex> a = ITC.event(a)
      iex> b = ITC.event(b)
      iex> ITC.relation(a, b)
      :concurrent
      iex> {:ok, merged} = ITC.join(a, b)
      iex> merged
      #ITC<1 | 1>

  ## Constructing stamps

  A stamp (`t()`) is opaque. Start with `seed/0` and use the operations in
  this module to update it. If you already have the id and event trees, use
  `new/2` or `from_tuple/1` to build a stamp.

  Two trees can represent the same history. Requiring the paper's normal
  form keeps a change in representation from counting as a new event.
  Stamp operations raise `ArgumentError` for invalid stamps, including
  trees that aren't in normal form. You can pass any term to `valid?/1`.

  `new/2` and `from_tuple/1` check both trees without limiting their size or
  the counter values. For data you get from a peer, use `decode/2` or
  `decode_compact/2` with explicit limits. If you're saving stamps, store
  the bytes from `encode/1` and read them back with `decode/2`. Building a
  struct yourself bypasses these checks.

  ## Ownership rules

  If two participants use the same id, their events can have identical
  timestamps. You can't tell those events apart later.

    * Call `seed/0` once per system. Two seeds own the same interval.
    * Use `fork/1` for each new participant. Keep the children and discard
      the parent.
    * Update each owning stamp in one place. Don't give separate copies
      to tasks that can both record events.
    * On restart, use the last durable stamp or get a new fork from a live
      participant. Don't seed again.
    * Save each stamp update with the events, acknowledgements and ownership
      transfers other participants can see. If you can't save them together,
      recover all of those changes before you use the id again.
    * Before you reclaim an id, use consensus to agree that the participant
      has failed. Fence off the old owner so it can't resume writing. Join
      its last durable stamp only if it includes every visible change and
      nobody else can still use the id. Fencing can't recover missing events
      or revoke ids you've already handed out.

  If `join/2` reports overlapping ids, check whether a former owner is
  still using an id you've reclaimed.

  ## Error conventions

  Recording an event on an anonymous stamp or passing an unknown option
  raises an exception. You can match on `{:error, reason}` when ids overlap,
  a message passed to `receive_event/2` owns an id, or data fails to decode
  or validate.

  ## Wire formats

    * Use `encode/1` and `decode/2` for Erlang's External Term Format (ETF).
    * Use `encode_compact/2` and `decode_compact/2` when you need smaller
      messages or you're exchanging stamps with another implementation
      that uses the compact ITC format.

  Both decoders check the input size before parsing and limit counter
  values as they read. See `decode/2` for the defaults. They accept only
  canonical encodings of normalized stamps. Within each format, equal stamps
  have identical binary encodings. `decode_compact/2` also accepts the exact
  bitstring without padding.

  A valid stamp can't tell you who owns it, whether a peer told the truth
  or whether your application restored an old copy. Authenticate messages
  in transit. Your application has to authorize writers, persist stamp
  updates and prevent former owners from writing again.

  ## Interoperating with the Erlang implementations

  The authors' Erlang implementation uses the same trees in an `{id, event}`
  tuple. Use `to_tuple/1` and `from_tuple/1` to work with those tuples. Use
  `encode_compact/2` and `decode_compact/2` to exchange bits.

  The compact format tests use examples from Bondy's Erlang codec. They
  don't exercise the paper authors' code. CI checks ETF across OTP versions
  separately.
  """

  alias ITC.{Compact, ETF, Event, Id}
  import ITC.Normal, only: [id_branch: 2, event_branch: 3]

  @compile {:inline, stamp!: 1, valid?: 1, history!: 1, do_fork: 2, do_peek: 1, encode_trees: 2}
  @compile {:inline, check_size: 2, check_padding: 2, decoded: 3}

  @enforce_keys [:id, :event]
  defstruct [:id, :event]

  @typedoc "An opaque stamp with normalized ownership and history trees."
  @opaque t :: %__MODULE__{id: Id.t(), event: Event.t()}

  @typedoc "Causal relation between two stamps' histories."
  @type relation :: :eq | :lt | :gt | :concurrent

  @typedoc "Reason an untrusted compact encoding was rejected."
  @type compact_decode_error ::
          :too_large
          | :malformed
          | :invalid_id
          | :invalid_event
          | :non_canonical
          | :counter_too_large
          | :too_deep
          | :too_many_nodes

  @typedoc "Reason an untrusted ETF encoding was rejected."
  @type decode_error :: compact_decode_error | :unsupported_version

  @typedoc "Decoder limits on bytes, counters, total tree nodes and per-tree depth."
  @type decode_opt ::
          {:max_bytes, pos_integer}
          | {:max_counter, non_neg_integer | :infinity}
          | {:max_nodes, non_neg_integer | :infinity}
          | {:max_depth, non_neg_integer | :infinity}

  @wire_version 1
  @default_max_bytes 65_536
  @default_max_counter Bitwise.bsl(1, 64) - 1

  @doc group: "Lifecycle & Events"
  @doc """
  Returns a stamp that owns the entire interval and has no events.

      iex> ITC.seed()
      #ITC<1 | 0>
  """
  @spec seed() :: t
  def seed, do: %__MODULE__{id: 1, event: 0}

  @doc group: "Constructors & Inspection"
  @doc """
  Builds a stamp if both trees are well formed and in normal form.

  Returns `{:error, :invalid_id}` or `{:error, :invalid_event}` if either
  check fails. There's no limit on bytes, counters, nodes or depth here.
  Use a decoder with explicit limits for data you receive from a peer.

      iex> {:ok, stamp} = ITC.new({1, 0}, {0, 1, 0})
      iex> stamp
      #ITC<{1, 0} | {0, 1, 0}>
      iex> ITC.new({1, 1}, 0)
      {:error, :invalid_id}
  """
  @spec new(term, term) :: {:ok, t} | {:error, :invalid_id | :invalid_event}
  def new(id, event) do
    cond do
      not Id.normal?(id) -> {:error, :invalid_id}
      not Event.normal?(event) -> {:error, :invalid_event}
      true -> {:ok, %__MODULE__{id: id, event: event}}
    end
  end

  @doc group: "Constructors & Inspection"
  @doc """
  Builds a stamp from the `{id, event}` tuple the Erlang implementation uses.

  Returns `{:error, :malformed}` for anything other than a pair. The trees
  go through the same checks as `new/2`, with no size or counter limits.

      iex> {:ok, stamp} = ITC.from_tuple({{0, 1}, {0, 0, 2}})
      iex> ITC.to_tuple(stamp)
      {{0, 1}, {0, 0, 2}}
      iex> ITC.from_tuple(:nope)
      {:error, :malformed}
  """
  @spec from_tuple(term) :: {:ok, t} | {:error, :malformed | :invalid_id | :invalid_event}
  def from_tuple({id, event}), do: new(id, event)
  def from_tuple(_), do: {:error, :malformed}

  @doc group: "Constructors & Inspection"
  @doc "Returns the stamp as an `{id, event}` tuple."
  @spec to_tuple(t) :: {Id.t(), Event.t()}
  def to_tuple(stamp) do
    %__MODULE__{id: id, event: e} = stamp!(stamp)
    {id, e}
  end

  @doc group: "Lifecycle & Events"
  @doc """
  Splits a stamp into two with disjoint ids and the same history.

  Discard the parent after the fork. If you keep using it, you'll be
  recording events in the same interval as the children. Forking an
  anonymous stamp gives you two anonymous stamps with the same history.
  Raises `ArgumentError` for an invalid stamp.

      iex> {a, b} = ITC.fork(ITC.seed())
      iex> {ITC.to_tuple(a), ITC.to_tuple(b)}
      {{{1, 0}, 0}, {{0, 1}, 0}}
  """
  @spec fork(t) :: {t, t}
  def fork(%__MODULE__{id: id, event: e} = stamp) do
    unless (is_integer(e) and e >= 0) or Event.normal?(e), do: invalid_stamp!()
    do_fork(id, e)
  rescue
    error in ArgumentError -> stamp_error!([stamp], error, __STACKTRACE__)
  end

  def fork(other), do: invalid_stamp!(other)

  defp do_fork(id, e) do
    {i1, i2} = Id.split(id)
    {%__MODULE__{id: i1, event: e}, %__MODULE__{id: i2, event: e}}
  end

  @doc group: "Lifecycle & Events"
  @doc """
  Records a local event and returns the updated stamp with the same id.

  Raises `ArgumentError` if the stamp is invalid or anonymous.

      iex> ITC.seed() |> ITC.event() |> ITC.event()
      #ITC<1 | 2>
  """
  @spec event(t) :: t
  def event(%__MODULE__{id: 0}), do: raise_anonymous_event()

  def event(%__MODULE__{id: 1, event: n} = stamp)
      when is_integer(n) and n >= 0 and map_size(stamp) == 3,
      do: %__MODULE__{id: 1, event: n + 1}

  def event(%__MODULE__{id: id, event: e} = stamp) when map_size(stamp) == 3,
    do: %__MODULE__{id: id, event: Event.record(id, e)}

  def event(%__MODULE__{id: id, event: e} = stamp) do
    %{stamp | event: Event.record(id, e)}
  end

  def event(_), do: raise(ArgumentError, "expected an ITC stamp")

  @spec raise_anonymous_event() :: no_return
  defp raise_anonymous_event do
    raise ArgumentError, "cannot record an event on an anonymous stamp (id 0)"
  end

  @doc group: "Lifecycle & Events"
  @doc """
  Combines the ids and keeps the larger counter at each point in the interval.

  Once the join succeeds, use the result and discard both owning stamps.
  You can reuse anonymous stamps because they carry no ownership.

  Returns `{:error, :overlapping_ids}` if both stamps own part of the same
  region. Invalid stamps raise `ArgumentError` even when ownership overlaps.
  """
  @spec join(t, t) :: {:ok, t} | {:error, :overlapping_ids}
  def join(%__MODULE__{id: i1, event: e1} = a, %__MODULE__{id: i2, event: e2} = b) do
    case Id.sum(i1, i2) do
      {:ok, id} ->
        {:ok, %__MODULE__{id: id, event: Event.join(e1, e2)}}

      {:error, :overlapping_ids} = error ->
        # The failed sum skips Event.join/2, which normally checks both histories.
        unless Event.normal?(e1) and (e1 === e2 or Event.normal?(e2)), do: invalid_stamp!()
        error
    end
  rescue
    error in ArgumentError -> stamp_error!([a, b], error, __STACKTRACE__)
  end

  def join(a, b) do
    _ = stamp!(a)
    invalid_stamp!(b)
  end

  @doc group: "Lifecycle & Events"
  @doc "Like `join/2`, but raises `ITC.OverlapError` on overlapping ids."
  @spec join!(t, t) :: t
  def join!(a, b) do
    case join(a, b) do
      {:ok, stamp} -> stamp
      {:error, :overlapping_ids} -> raise ITC.OverlapError, left: a, right: b
    end
  end

  @doc group: "Messaging & Sync"
  @doc """
  Returns `{anonymous, stamp}` as defined by `peek` in the paper.

  Attach the anonymous copy to a message to share your history without
  giving the receiver your id. The second stamp is the original, unchanged.

      iex> {anon, _} = ITC.peek(ITC.event(ITC.seed()))
      iex> anon
      #ITC<0 | 1>
  """
  @spec peek(t) :: {t, t}
  def peek(stamp), do: stamp |> stamp!() |> do_peek()

  defp do_peek(%__MODULE__{event: e} = stamp), do: {%__MODULE__{id: 0, event: e}, stamp}

  @doc group: "Messaging & Sync"
  @doc """
  Records a send and returns `{message_stamp, local_stamp}`.

  Send `message_stamp` with the message and keep `local_stamp` for your next
  event. Raises `ArgumentError` if the stamp is invalid or anonymous.
  """
  @spec send_event(t) :: {t, t}
  def send_event(stamp), do: stamp |> event() |> do_peek()

  @doc group: "Messaging & Sync"
  @doc """
  Merges the message history into `local` and records the receive.

  The receiver keeps its id. Pass the anonymous copy from `peek/1` or
  `send_event/1` as `message`. If it owns an id, you'll get
  `{:error, :non_anonymous_message}`. Use `join/2` or `sync/2` if you
  intend to transfer ownership.

  Raises `ArgumentError` if either stamp is invalid or `local` is anonymous.
  """
  @spec receive_event(t, t) :: {:ok, t} | {:error, :non_anonymous_message}
  def receive_event(%__MODULE__{id: 0}, %__MODULE__{}), do: raise_anonymous_event()

  def receive_event(
        %__MODULE__{id: id, event: el} = local,
        %__MODULE__{id: 0, event: em} = message
      ) do
    {:ok, %__MODULE__{id: id, event: Event.record(id, Event.join(el, em))}}
  rescue
    error in ArgumentError -> stamp_error!([local, message], error, __STACKTRACE__)
  end

  def receive_event(local, message) do
    _ = stamp!(local)
    _ = stamp!(message)
    {:error, :non_anonymous_message}
  end

  @doc group: "Messaging & Sync"
  @doc """
  Joins the stamps and forks the result. The two new stamps share the
  same history and split the combined id space.

  On success, replace the owning stamps with the two new ones. Even if
  one input is anonymous, the fork still splits the id. Use
  `receive_event/2` if the receiver needs to keep its id.

  Returns `{:error, :overlapping_ids}` if the ids overlap. Raises
  `ArgumentError` if either stamp is invalid.
  """
  @spec sync(t, t) :: {:ok, {t, t}} | {:error, :overlapping_ids}
  def sync(a, b) do
    with {:ok, %__MODULE__{id: id, event: e}} <- join(a, b), do: {:ok, do_fork(id, e)}
  end

  @doc group: "Causal Comparison"
  @doc """
  Returns `true` if `b` has seen every event `a` has seen.
  Raises `ArgumentError` if either stamp is invalid.
  """
  @spec leq?(t, t) :: boolean
  def leq?(a, b) do
    Event.leq?(history!(a), history!(b))
  rescue
    error in ArgumentError -> stamp_error!([a, b], error, __STACKTRACE__)
  end

  @doc group: "Causal Comparison"
  @doc """
  Compares the histories of `a` and `b`.

    * `:eq` means both have seen the same events. Their ids can differ.
    * `:lt` means `b` has seen everything `a` has seen and more.
    * `:gt` means `a` has seen everything `b` has seen and more.
    * `:concurrent` means each has seen an event the other hasn't.

  Don't use this with `Enum.sort/2`. Causal order is a partial order, so
  there's no way to say which of two concurrent stamps comes first.

  Raises `ArgumentError` if either stamp is invalid.
  """
  @spec relation(t, t) :: relation
  def relation(a, b) do
    Event.relation(history!(a), history!(b))
  rescue
    error in ArgumentError -> stamp_error!([a, b], error, __STACKTRACE__)
  end

  # Event comparison validates even the branches it doesn't need for ordering.
  defp history!(%__MODULE__{id: id, event: e}) do
    unless Id.normal?(id), do: invalid_stamp!()
    e
  end

  defp history!(other), do: invalid_stamp!(other)

  @doc group: "Causal Comparison"
  @doc "True when neither history contains the other."
  @spec concurrent?(t, t) :: boolean
  def concurrent?(a, b), do: relation(a, b) == :concurrent

  @doc group: "Constructors & Inspection"
  @doc "True when the stamp owns no part of the interval."
  @spec anonymous?(t) :: boolean
  def anonymous?(stamp), do: stamp!(stamp).id == 0

  @doc group: "Constructors & Inspection"
  @doc """
  True when `term` is a stamp whose trees are both well-formed and normalized.
  """
  @spec valid?(term) :: boolean
  def valid?(%__MODULE__{id: id, event: e}), do: Id.normal?(id) and Event.normal?(e)
  def valid?(_), do: false

  defp stamp!(%__MODULE__{} = stamp) do
    unless valid?(stamp), do: invalid_stamp!()
    stamp
  end

  defp stamp!(other), do: invalid_stamp!(other)

  # Check the stamps in argument order so callers see the same error even if
  # a tree operation failed first. Reraise the original error for valid stamps.
  @spec stamp_error!([term], Exception.t(), Exception.stacktrace()) :: no_return
  defp stamp_error!(stamps, error, stacktrace) do
    Enum.each(stamps, &stamp!/1)
    reraise error, stacktrace
  end

  @spec invalid_stamp!(term) :: no_return
  defp invalid_stamp!(%__MODULE__{}), do: invalid_stamp!()
  defp invalid_stamp!(_), do: raise(ArgumentError, "expected an ITC stamp")

  @spec invalid_stamp!() :: no_return
  defp invalid_stamp!,
    do: raise(ArgumentError, "expected a stamp with normalized id and event trees")

  @doc group: "Constructors & Inspection"
  @doc """
  Counts the nodes in both trees. Raises `ArgumentError` for an invalid stamp.

  A growing count doesn't necessarily mean you've lost an id. Forking and
  joining the same two participants repeatedly can make the trees deeper.
  """
  @spec node_count(t) :: pos_integer
  def node_count(%__MODULE__{id: id, event: e}), do: id_count(id) + event_count(e)
  def node_count(other), do: invalid_stamp!(other)

  # The public tree counters also accept unnormalized trees.
  defp id_count(i) when i in [0, 1], do: 1
  defp id_count({l, r}) when id_branch(l, r), do: 1 + id_count(l) + id_count(r)
  defp id_count(_), do: invalid_stamp!()

  defp event_count(n) when is_integer(n) and n >= 0, do: 1
  defp event_count({n, l, r}) when event_branch(n, l, r), do: 1 + event_count(l) + event_count(r)
  defp event_count(_), do: invalid_stamp!()

  # ---------------------------------------------------------------------------
  # External Term Format
  # ---------------------------------------------------------------------------

  @doc group: "Wire Formats"
  @doc """
  Encodes `{#{@wire_version}, id, event}` in Erlang's External Term Format.

  Before a rolling upgrade, check that both OTP versions produce the same
  bytes. `decode/2` expects the uncompressed tuple and integer tags that
  `:erlang.term_to_binary/2` writes. If the tags differ, it can return
  `{:error, :non_canonical}`. `encode_compact/2` is independent of OTP's
  ETF encoder.

  Raises `ArgumentError` if the stamp is invalid or either tree isn't in
  normal form. The decoder's resource limits don't apply when encoding.

      iex> ITC.seed() |> ITC.encode() |> ITC.decode()
      {:ok, ITC.seed()}
  """
  @spec encode(t) :: binary
  def encode(stamp) do
    %__MODULE__{id: id, event: e} = stamp!(stamp)
    encode_trees(id, e)
  end

  defp encode_trees(id, e) do
    :erlang.term_to_binary({@wire_version, id, e}, [:deterministic])
  end

  @doc group: "Wire Formats"
  @doc """
  Decodes and validates bytes produced by `encode/1`.

  Pass a binary. Check the type first if your transport doesn't guarantee
  it. See `encode/1` if you're exchanging stamps across OTP versions.

  The decoder checks `:max_bytes` and the uncompressed ETF header before
  parsing. A compressed term could expand to roughly 8,000 times its size
  before validation. The decoder only reads tuples and integers, so it
  never creates atoms, lists, maps or process references from the input.
  It rejects trailing bytes, non-canonical tags and trees that aren't in
  normal form.

  The decoder adds up counters along each path and stops as soon as the
  total exceeds `:max_counter`. It can reject an oversized integer before
  building it or reading the remaining subtrees. If you set a very large
  finite limit, the cost of adding up offsets can still reach the tree
  depth times the integer width. `:infinity` skips the counter check.

  ## Options

    * `:max_bytes` limits input size. Defaults to #{@default_max_bytes}.
    * `:max_counter` limits the cumulative event count. Defaults to
      `2^64 - 1`. With `:infinity`, a single large integer from a peer can
      end up in every subsequent stamp.
    * `:max_nodes` limits the total nodes in both trees. It includes implicit
      zero leaves. A node's base doesn't count separately. Defaults to
      `:infinity`.
    * `:max_depth` limits the depth of each tree. Both roots start at
      depth zero. Defaults to `:infinity`.

  The decoder checks node and depth limits before building each subtree.
  With both set to `:infinity`, `:max_bytes` alone won't tell you how much
  heap or stack space a deeply nested stamp will need.

  To limit memory per process, decode in a monitored worker and set
  `:max_heap_size` inside it. Handle the worker's exit, set a timeout and
  limit how many workers run at once. The VM checks heap size during
  garbage collection, so a worker can exceed the limit between collections.

      iex> ITC.decode(ITC.encode(ITC.seed()), max_nodes: 1)
      {:error, :too_many_nodes}
      iex> ITC.decode(ITC.encode(ITC.seed()), max_depth: 0, max_nodes: 2)
      {:ok, ITC.seed()}
  """
  @spec decode(binary, [decode_opt]) :: {:ok, t} | {:error, decode_error}
  def decode(bin, opts \\ []) when is_binary(bin) and is_list(opts) do
    {max_bytes, max_counter, max_nodes, max_depth} = decode_opts!(opts)

    with :ok <- check_size(byte_size(bin), max_bytes),
         {:ok, id, e, status} <- ETF.decode(bin, @wire_version, max_counter, max_nodes, max_depth) do
      decoded(id, e, status)
    end
  end

  # ---------------------------------------------------------------------------
  # Compact encoding
  # ---------------------------------------------------------------------------

  @doc group: "Wire Formats"
  @doc """
  Encodes a stamp in the compact ITC format, with the id first and the
  event tree immediately after it.

  By default you get a binary with enough trailing zeros to complete the
  last byte. Use `pad: false` for the exact bitstring that `itc:encode/1`
  returns and `itc:decode/1` expects in the Erlang implementations.

  Raises `ArgumentError` for an invalid stamp, a tree outside normal form
  or a non-boolean `:pad`. The decoder's limits don't apply when encoding.

      iex> ITC.encode_compact(ITC.seed())
      <<0b00110000>>
      iex> ITC.encode_compact(ITC.seed(), pad: false)
      <<0b001::size(3), 0b1000::size(4)>>
  """
  @spec encode_compact(t, pad: boolean) :: bitstring
  def encode_compact(stamp, opts \\ []) when is_list(opts) do
    bits = compact_bits(stamp)
    pad? = if opts == [], do: true, else: Keyword.validate!(opts, pad: true)[:pad]

    unless is_boolean(pad?) do
      raise ArgumentError, ":pad must be a boolean, got: #{inspect(pad?)}"
    end

    if pad? do
      pad = rem(8 - rem(bit_size(bits), 8), 8)
      <<bits::bitstring, 0::size(pad)>>
    else
      bits
    end
  end

  defp compact_bits(%__MODULE__{id: id, event: e}), do: Compact.encode(id, e)
  defp compact_bits(other), do: invalid_stamp!(other)

  @doc group: "Wire Formats"
  @doc """
  Decodes the bits from `encode_compact/2` or the Erlang `itc:encode/1`.

  Pass a bitstring, including a binary. Check the type first if your
  transport doesn't guarantee it. You can pass the exact bits or pad the
  last byte with zeros. The decoder rejects any other trailing bits,
  non-canonical encodings and trees that aren't in normal form.

  Accepts the same options as `decode/2`. The decoder rounds the input
  size up to whole bytes for `:max_bytes`. As with ETF, a small input can
  take much more space in memory. The decoder checks node and depth limits
  before building each node, including implicit zero leaves.
  It checks counters as it reads, so it can reject long integer prefixes
  in linear time. Very large finite limits can still make arithmetic
  expensive on deep trees.

      iex> ITC.seed() |> ITC.encode_compact() |> ITC.decode_compact()
      {:ok, ITC.seed()}
  """
  @spec decode_compact(bitstring, [decode_opt]) :: {:ok, t} | {:error, compact_decode_error}
  def decode_compact(bits, opts \\ []) when is_bitstring(bits) and is_list(opts) do
    {max_bytes, max_counter, max_nodes, max_depth} = decode_opts!(opts)

    with :ok <- check_size(byte_size(bits), max_bytes),
         {:ok, id, e, padding, status} <-
           Compact.decode(bits, max_counter, max_nodes, max_depth),
         :ok <- check_padding(bits, padding) do
      decoded(id, e, status)
    end
  end

  # Allow the exact bits or just enough zeros to finish the byte. Accepting
  # partial padding would give callers more than one way to pad a stamp.
  defp check_padding(_bits, <<>>), do: :ok

  defp check_padding(bits, padding) when is_binary(bits) and bit_size(padding) < 8 do
    size = bit_size(padding)
    if match?(<<0::size(^size)>>, padding), do: :ok, else: {:error, :malformed}
  end

  defp check_padding(_bits, _padding), do: {:error, :malformed}

  # ---------------------------------------------------------------------------
  # Shared decode helpers
  # ---------------------------------------------------------------------------

  defp decode_opts!([]), do: {@default_max_bytes, @default_max_counter, :infinity, :infinity}

  defp decode_opts!([{:max_bytes, n}]),
    do: {pos_limit!(n, :max_bytes), @default_max_counter, :infinity, :infinity}

  defp decode_opts!([{:max_counter, n}]),
    do: {@default_max_bytes, non_neg_or_inf!(n, :max_counter), :infinity, :infinity}

  defp decode_opts!([{:max_nodes, n}]), do: tree_limits!(n, :infinity)
  defp decode_opts!([{:max_depth, d}]), do: tree_limits!(:infinity, d)
  defp decode_opts!([{:max_nodes, n}, {:max_depth, d}]), do: tree_limits!(n, d)
  defp decode_opts!([{:max_depth, d}, {:max_nodes, n}]), do: tree_limits!(n, d)

  defp decode_opts!(opts) do
    opts =
      Keyword.validate!(opts,
        max_bytes: @default_max_bytes,
        max_counter: @default_max_counter,
        max_nodes: :infinity,
        max_depth: :infinity
      )

    {
      pos_limit!(opts[:max_bytes], :max_bytes),
      non_neg_or_inf!(opts[:max_counter], :max_counter),
      non_neg_or_inf!(opts[:max_nodes], :max_nodes),
      non_neg_or_inf!(opts[:max_depth], :max_depth)
    }
  end

  defp tree_limits!(nodes, depth) do
    {@default_max_bytes, @default_max_counter, non_neg_or_inf!(nodes, :max_nodes),
     non_neg_or_inf!(depth, :max_depth)}
  end

  defp pos_limit!(value, _key) when is_integer(value) and value > 0, do: value

  defp pos_limit!(value, key) do
    raise ArgumentError, ":#{key} must be a positive integer, got: #{inspect(value)}"
  end

  defp non_neg_or_inf!(:infinity, _key), do: :infinity
  defp non_neg_or_inf!(value, _key) when is_integer(value) and value >= 0, do: value

  defp non_neg_or_inf!(value, key) do
    raise ArgumentError,
          ":#{key} must be a non-negative integer or :infinity, got: #{inspect(value)}"
  end

  defp check_size(size, max) when size <= max, do: :ok
  defp check_size(_size, _max), do: {:error, :too_large}

  defp decoded(id, e, :ok), do: {:ok, %__MODULE__{id: id, event: e}}
  defp decoded(_, _, reason), do: {:error, reason}
end

defmodule ITC.OverlapError do
  @moduledoc "Raised by `ITC.join!/2` when both stamps own part of the same region."
  defexception [:left, :right]

  @type t :: %__MODULE__{left: ITC.t(), right: ITC.t()}

  @impl true
  def message(%{left: left, right: right}) do
    "cannot join stamps with overlapping ids: #{inspect(left)} and #{inspect(right)}"
  end
end

defimpl Inspect, for: ITC do
  import Inspect.Algebra

  def inspect(%ITC{id: id, event: e}, opts) do
    concat(["#ITC<", to_doc(id, opts), " | ", to_doc(e, opts), ">"])
  end
end
