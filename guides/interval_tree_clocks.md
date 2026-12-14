# Understanding interval tree clocks

An **interval tree clock** (ITC) is a logical clock. You use it to keep
track of which events each participant in a distributed system has seen,
even as participants come and go.

We'll use a shared note to see how ITC tells us whether two people made
independent edits or one of them revised the other's work.

Suppose you're organizing a hike with a friend. You've agreed to meet at
the library. At 9:10 you change the meeting place in the note to **Bridge**
on your phone. At 9:15 your friend changes it to **Station** on a laptop.

To decide whether Station should replace Bridge, you need to know what
your friend saw on the laptop.

* If the note said Bridge, Station is a revision of your suggestion.
* If it still said Library, you each suggested a different place to meet.
  Keeping the last save would throw away your suggestion before your
  friend even saw it.

You'd get the same two timestamps in either case, even if the clocks
were perfectly synchronized. Follow the arrows to see which version each
of you edited.

```mermaid
flowchart TD
    accTitle: The same save times can describe two different histories
    accDescr {
      If the laptop saw Bridge, Library leads to Bridge and then Station.
      If both devices were offline, Bridge and Station both follow Library
      directly. Neither edit includes the other.
    }
    subgraph A["Laptop saw Bridge"]
        L1["Library"] --> B1["Bridge at 9:10"]
        B1 --> S1["Station at 9:15"]
    end
    subgraph B["Both devices offline"]
        L2["Library"] --> B2["Bridge at 9:10"]
        L2 --> S2["Station at 9:15"]
    end
```

Your application decides what counts as an **event**. In this example
we'll count each save, each send and each time a device receives a message.
A device's **history** includes its own events and the ones it learns
about from other devices. If your friend's laptop syncs with a tablet and
the tablet later syncs with your phone, your phone can learn about Station
without ever connecting to the laptop.

ITC keeps a summary of that history in a **stamp**. When one edit builds
on the other, the edits are **causally ordered**. When neither includes
the other, they're **concurrent**. You can make concurrent edits hours
apart.

## When to use an interval tree clock

A **writer** is any device, process or server that can record events on
its own. ITC is useful when you need to detect independent changes and
the set of writers can change.

* In a notes app, you can pair a tablet while your phone is offline. When
  they sync, the app can flag independent edits to the same note.
* In a replicated key-value store, two servers might accept writes to the
  same key during an outage. When they reconnect, they can tell whether
  one value replaced the other or they need to reconcile both.

Keep the stamp with the data you're comparing. For the hike, we'd save
the note and its updated stamp together, then send a snapshot of the
stamp with the note. One stamp for the whole note tells us if we made
independent edits. We'd still have to look at the edits to find out if
we both changed the meeting place or if one of us changed the start time.

Each writer needs its own share of the clock, and you'll have to keep
track of who owns what across restarts. Depending on your application,
you may already have a simpler way to handle writes.

| What the application needs | What to consider |
| --- | --- |
| One database orders every save | A revision number assigned by the database |
| A fixed set of replicas needs to detect concurrent writes | A version vector with one counter per replica |
| Only one person can reserve the last seat | A transaction or coordination protocol that enforces the reservation |

A clock can tell you that two people claimed the seat independently.
By then, both may already have received a confirmation.

## Why split an interval?

With just the phone and laptop, a version vector works well. Keep two
counters on each device. The phone increments the first and the laptop
increments the second. When they exchange updates, each can catch up on
the other's counter.

Pair a tablet and you'll need a third counter. Typically you'd give each
writer a unique name so everyone knows which counter belongs to whom.
If two devices can add writers while they're offline, they need a way to
avoid handing out the same name. When you retire a writer, you also have
to account for its counter in messages that haven't arrived yet.

ITC gives each writer a share of the interval `[0, 1)`, from zero up to
but excluding one. A writer can split its own share. The size of that
share doesn't limit how many events it can record.

```mermaid
flowchart TD
    accTitle: The laptop can give a tablet part of its share
    accDescr {
      The phone owns the left half and the laptop owns the right half.
      The laptop can split its half into two quarters for itself and a
      tablet. The phone keeps its original half.
    }
    W["Whole interval<br/>[0, 1)"] --> P["Phone<br/>[0, 1/2)"]
    W --> L["Laptop<br/>[1/2, 1)"]
    L --> Q["Laptop<br/>[1/2, 3/4)"]
    L --> T["Tablet<br/>[3/4, 1)"]
```

The laptop can give the tablet a quarter without contacting the phone
or asking a central service for an id. Both quarters came out of the
laptop's half, so neither overlaps the phone's half. Each split adds two
branches to a tree. The code uses integers and tuples to keep track of
the branches. You won't have to do any arithmetic with fractions.

## Read the two trees in a stamp

Let's go back to the phone and laptop while they're offline. From your
`itc_ex` checkout, run `just deps` and then `iex -S mix`. You can run each
example on its own. In your application, keep the updated stamp from each
operation and use it for the next one.

A stamp has two parts. The **id tree** says where this writer can
record its next event. The **event tree** summarizes what it has seen
across the whole interval, including other writers' events.

Start with one seed for the note. Record the initial save of Library,
then **fork** (split ownership) so that each device can edit it.

```elixir
iex> seed = ITC.seed()
iex> ITC.to_tuple(seed)
{1, 0}
iex> library = ITC.event(seed)
iex> {phone, laptop} = ITC.fork(library)
iex> ITC.to_tuple(phone)
{{1, 0}, 1}
iex> ITC.to_tuple(laptop)
{{0, 1}, 1}
iex> ITC.relation(phone, laptop)
:eq
```

`ITC.to_tuple/1` returns `{id, event}`. The seed is `{1, 0}`. Its id is
`1` (it owns the whole interval) and its event tree is `0` (nothing has
happened yet).

After the fork, the phone's **id** is itself a tuple, `{1, 0}`. Here the
`1` means it owns the left half and the `0` means it owns none of the
right half. The laptop owns the right half, `{0, 1}`. Their ids differ,
but `ITC.relation/2` compares only the event trees. Both devices have
seen the initial save, so the result is `:eq`.

Start with **one seed** for the note and discard the parent after each
fork. If you started each device with its own seed or a copy of the
parent, two different edits could get the same stamp.

## See how independent edits differ

The phone saves Bridge while the laptop saves Station. Each records one
event in the half it owns.

```elixir
iex> {phone, laptop} = ITC.fork(ITC.event(ITC.seed()))
iex> phone = ITC.event(phone)
iex> laptop = ITC.event(laptop)
iex> ITC.to_tuple(phone)
{{1, 0}, {1, 1, 0}}
iex> ITC.to_tuple(laptop)
{{0, 1}, {1, 0, 1}}
iex> ITC.relation(phone, laptop)
:concurrent
```

Before the edits, one integer (`1`) described both halves of the event
tree. Now we need a branch, `{base, left, right}`. Add the numbers along
each path from the root to a leaf. On the phone, `{1, 1, 0}` gives us
`1 + 1` on the left and `1 + 0` on the right.

```mermaid
flowchart TD
    accTitle: Reading the phone's event tree after saving Bridge
    accDescr {
      Both halves start at one. Saving Bridge adds one on the left.
      The right stays at one because the phone hasn't seen Station.
    }
    B["Base 1<br/>Library"] --> L["Left adds 1<br/>1 + 1 = 2"]
    B --> R["Right adds 0<br/>1 + 0 = 1"]
```

Do the same for the laptop's `{1, 0, 1}` and compare the two columns.

| Version | Left half | Right half |
| --- | ---: | ---: |
| Library | 1 | 1 |
| Bridge | 2 | 1 |
| Station | 1 | 2 |

Compare Bridge with Library first. The left count went up and the right
stayed the same, so Bridge includes Library. Now compare Bridge with
Station. Bridge is ahead on the left and Station is ahead on the right.
That's how ITC can tell the edits were concurrent without storing a list
of every edit.

## Compare versions before recording receipt

When the phone reconnects, it sends Bridge to the laptop.
`ITC.send_event/1` records the send, taking the left count from two to
three. Both stamps it returns have that history. Send the first with the
note and keep the second on the phone. The first has id `0`, so the
laptop won't get the phone's share of the clock.

```elixir
iex> {phone, laptop} = ITC.fork(ITC.event(ITC.seed()))
iex> phone = ITC.event(phone)
iex> laptop = ITC.event(laptop)
iex> {sent, _phone} = ITC.send_event(phone)
iex> message = %{place: "Bridge", stamp: sent}
iex> ITC.to_tuple(message.stamp)
{0, {1, 2, 0}}
iex> ITC.relation(message.stamp, laptop)
:concurrent
iex> {:ok, laptop} = ITC.receive_event(laptop, message.stamp)
iex> ITC.to_tuple(laptop)
{{0, 1}, 3}
iex> ITC.relation(message.stamp, laptop)
:lt
```

Call `ITC.relation/2` **before** `ITC.receive_event/2`. At that point the
phone hasn't seen Station and the laptop hasn't seen Bridge. The result,
`:concurrent`, tells the app to keep both versions until you decide where
to meet.

If you wait until after `ITC.receive_event/2`, you get `:lt`. By then the
laptop has seen everything in the message and recorded the receive as
well. You can no longer tell from those two stamps that the edits were
independent.

```mermaid
flowchart TD
    accTitle: How the laptop records receipt of the phone's message
    accDescr {
      The phone sends counts three and one. The laptop has one and two.
      Taking the larger count on each half gives three and two.
      The laptop records receipt on the right, bringing both halves
      to three.
    }
    M["Message<br/>Left 3, Right 1"] --> J
    L["Laptop<br/>Left 1, Right 2"] --> J
    J["Merge histories<br/>Left 3, Right 2"] --> R
    R["Record receipt<br/>Left 3, Right 3"] --> C["Store one value<br/>3"]
```

The laptop takes the larger count on each side. If we added the counts
together, we'd count the original save of Library twice. Recording the
receive brings the right half up to three. Both halves now have the same
count, so ITC can store a single `3`. The laptop still owns only the
right half.

We've recorded five events so far (three saves, a send and a receive).
The `3` lets us compare histories. You can't use it to count how many
events took place.

The paper calls the step that brought the right half up to three
**fill**. When you record an event, ITC first tries to advance a counter
you own and simplify the tree. If that leaves the history unchanged,
**grow** increments an owned counter, splitting a leaf if necessary.
That's what happened when the phone saved Bridge.

In this example the phone sent Bridge as soon as you saved it. If you can
make more changes before sending, call `ITC.peek/1` at save time and keep
a snapshot with each version. Compare the snapshots. Otherwise you may
end up comparing the sends, which can include events that happened after
the edits.

## Retire a writer without losing its history

You and your friend settle on Station. The laptop already says Station,
but the decision takes both suggestions into account. Record it as a new
event and save the updated stamp with the note.

Suppose you also want to stop using the phone to edit the note. First
stop the phone from writing. Then **join** its last stamp with the
laptop's. As with a receive, the join keeps the higher count on each part
of the interval. It also gives the laptop the phone's share.

```elixir
iex> {phone, laptop} = ITC.fork(ITC.event(ITC.seed()))
iex> phone = ITC.event(phone)
iex> laptop = ITC.event(laptop)
iex> {sent, phone} = ITC.send_event(phone)
iex> {:ok, laptop} = ITC.receive_event(laptop, sent)
iex> laptop = ITC.event(laptop)
iex> {decision, laptop} = ITC.peek(laptop)
iex> {:ok, laptop} = ITC.join(laptop, phone)
iex> ITC.to_tuple(laptop)
{1, {3, 0, 1}}
iex> {laptop, tablet} = ITC.fork(laptop)
iex> ITC.relation(decision, laptop)
:eq
iex> ITC.relation(sent, tablet)
:lt
```

Saving the decision brought the right count up to four. `ITC.peek/1`
took a snapshot without recording another event. The join gave the laptop
the whole interval again without changing its history. When we paired a
new tablet, both devices inherited the decision.

If the tablet gets a delayed copy of the phone's message, `:lt` tells us
its history already includes Bridge. The app can keep Station without
asking you to settle the same question twice.

An offline phone can still record events. Make sure it's stopped writing
before you join its stamp, then keep only the result. See
[Ownership](ownership.md) for how to retire a writer or recover after a
crash. [Measuring clock growth](performance.md) shows what repeated splits
and joins do to a stamp.

## What if the laptop saw Bridge first?

Let's try the other case. Your friend receives Bridge on the laptop
**before** saving Station at 9:15. This time we'll keep a snapshot of each
save so we can compare the edits directly.

```elixir
iex> {phone, laptop} = ITC.fork(ITC.event(ITC.seed()))
iex> phone = ITC.event(phone)
iex> {bridge, phone} = ITC.peek(phone)
iex> {sent, _phone} = ITC.send_event(phone)
iex> {:ok, laptop} = ITC.receive_event(laptop, sent)
iex> laptop = ITC.event(laptop)
iex> {station, _laptop} = ITC.peek(laptop)
iex> ITC.relation(bridge, station)
:lt
```

This time `ITC.relation/2` returns `:lt`. Your friend changed Bridge to
Station, so the app can treat Station as a revision of Bridge. The save
times alone couldn't tell us that.

## Further reading

Try [Getting started](getting_started.md) for a shorter example of
exchanging messages.
[Causality](causality.md) covers all four comparison results and delayed
messages. Sections 3 and 5 of Almeida, Baquero and Fonte's
[original paper](https://gsd.di.uminho.pt/members/cbm/ps/itc2008.pdf)
describe the operations and the two trees in detail.
