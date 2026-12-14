# Changelog

## 0.1.0 - 2026-12-14

First release of `itc_ex`, an Elixir implementation of Interval Tree Clocks
as described in the OPODIS 2008 paper.

* Create, fork and join clocks, record events and compare histories.
  `receive_event/2` expects an anonymous message. It returns
  `{:error, :non_anonymous_message}` if the message owns an id and raises
  `ArgumentError` if the local stamp is anonymous.
* Stamp operations, encoders and public tree operations raise `ArgumentError`
  on invalid input. This includes negative counters in hand-built stamps
  that the compact encoder could otherwise truncate. The normalizers accept
  well-formed raw trees. The constructors put no upper bound on counters.
* Encode and decode stamps in Erlang's External Term Format (ETF) or
  the compact ITC format.
  Both decoders check for canonical encodings as they read, without encoding
  the stamp a second time. You can limit the total number of nodes and the
  depth of each tree. With a finite counter limit, decoding stops as soon
  as a cumulative counter exceeds it. This avoids unnecessary arithmetic on
  large ETF integers.
* `event/1` reuses the parts of the tree that `fill` leaves alone. When the
  tree has to grow, it builds only the cheaper path, choosing the right
  branch on a tie as the paper specifies. `ITC.Event.grow/2` checks that
  `fill` would leave the tree unchanged.
* When one history already includes the other, `join/2` reuses it. This
  also works for individual subtrees and single counters. `relation/2`
  compares histories in one pass. It can stop comparing early but still
  validates both trees.
* Nine guides cover when to use ITC, clock operations, ownership, wire
  formats and decoder limits. The examples run as doctests and the diagrams
  work offline. The distribution guide explains how to verify a signed
  package.
