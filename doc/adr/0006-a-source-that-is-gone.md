---
status: accepted
date: 2026-12-31
---

# A source that is gone opens again where it stopped

## Context and problem statement

A media server that converts a track drops the session after a pause, and
then answers 404 or 400 to each segment that is left. FFmpeg skips a segment
its server does not have, so the entry ran through all of them in an instant
and the next one played, with no error and with the resolver never asked. One
missing segment and a lost session look the same to the demuxer. Who tells
them apart, and who does what?

## Decision drivers

* Never the next track in silence.
* What a track lacks for good costs its listener no more than it did before
  this decision: a jump, with no pause.
* Nothing is left out before a fresh source was asked for it, where the app
  can give one.
* No loop, and no request that cannot help.
* Each decision in one place.

## Considered options

* Count the refusals in FFmpeg, and call the source gone after three in a
  row. It drops the first ones, or has to give them back, and a threshold
  says nothing about the cause.
* Ask again in the player at each refusal. The player does not know the
  segments, and each question costs a read of the demuxer.
* Stop at the first segment refused for good, and let a fresh source tell.

## Decision outcome

Stop at the first one.

* **Ask again: libmpv.** A segment refused when it opens is asked for up to
  three more times over 2.5 s, in HLS and DASH alike, and only while the sound
  already read lasts: with half a second of it left the questions end, and a
  seek into it has none to begin with. Then the reading stops, with the cause
  `gone`, and the entry is held as for the network once it has nothing to play.
  The refused segment stays the next one to read.
* **Start further on: libmpv.** When the first segment is refused nothing was
  read yet. The open fails at once, a source resolver may give a fresh URL, and
  the next open starts at the first segment that is there, up to fifty further
  on. With none of them there the server may still be making the track, so the
  first one is asked for as above.
* **Open again: the player.** `RecoveryMachine` takes `gone` as it takes a
  refusal (401, 403): the entry opens again from a fresh URL and goes on from
  the same time, since a new list may number its segments in another way. It
  does so at once, because the server did answer. While the cache plays it
  asks nothing. An entry that waited for the network and learns it when the
  server is back takes the same road.
* **Leave out: the player asks, libmpv does it.** The player writes
  `demuxer-read-skip`, which leaves out that one segment and counts it. With a
  source resolver it does so only when two sources stopped at the same place,
  which shows a hole in the track. Without one the same URL would give the same
  hole, so it is left out at once, while the cache still plays. A source that
  has no segments refuses it, and has failed.
* **Up to five in a row.** The segment after the one left out is asked for
  once, and left out too when it does not come. Two missing together are still
  a hole, and the entry that opened again there fell silent for nothing. Five
  of 6 s, the length HLS recommends, are half a minute: with more, or with
  nothing after them, what is missing is the rest of the track, as with a lost
  session. The entry then opens again at the first of them, once what it has
  played out, and none of them counts as left out. The sources after it get
  past one there, so a lost session is not asked for five segments each time,
  but the last one leaves out up to fifty: no other will have them, and what
  comes after a long hole is better than nothing. The end is there because
  each one is a request, and a session that is lost has none of them.
* **Fail: the player.** A source opened again that cannot go on either has
  failed. Three of them, or one when no resolver can give another URL, end the
  entry with an `EndFileError`, the last one too: what it lacks will not come.
  What follows is what follows any entry that ended, the repeat included. The
  last one of the playlist stops where its reading did, as at the end of any
  last one: turning `network-hold` off for that moment gives mpv's own end. To
  stop the core instead left no file to play again or to seek in. A guard
  keeps a server that lost everything from running through the queue: after an
  entry that failed, the next one to fail with nothing heard waits within the
  budget of any other wait, and opens again after 15, 30 and then every 60 s,
  as each open can start a new conversion on the server.
* **One retry for each open.** The first question to the source resolver
  about an entry its server refused has `isRetry` true, and no second one
  follows if that URL fails. A resolver that remembers its URL would
  otherwise give the dead one back.
* **Another address: the app tells, the player compares.** An entry held for
  the network, or for a server that is busy, asks the source resolver where it
  is, `isRetry` false: a service can have several servers. An
  answer can cost the app a request, so it asks once an attempt failed, then
  after 5, 15 and 30 s, then once a minute, one question at a time and at
  most ten seconds each. Only another scheme, host or port counts: a signed
  URL differs at every question, and an expired one comes back as a refusal,
  which has its own road. The new address is used only when its server can
  be reached and an attempt made at the old one after that fails, so an app
  with several of them keeps its cache through a cut that took them all away.
  The player opens a connection to it and closes it, with no request, and again
  every 5 s while the entry waits, not while it is paused or given up. A browser opens no bare connection: there it only has to be
  online. The entry then opens on the road above, with the answer it
  already has, and only once the cache has played out. While it still plays
  the question comes after two failed reads, so the answer is there in time.
* **An outage is no refusal.** The refusals of an entry count from the first
  answer of its server, in one count for a held entry, one that opens and one
  that is gone. What failed while nobody answered would otherwise use up the
  attempts, or make the fresh URL late.
* **No waiting, still one fresh source.** The first one comes whatever the
  budget, because the server is there: a budget of zero then means no wait,
  not no repair.
* **The app sees one track.** While the entry opens again its position and
  duration stay those it goes on with, and its left out segments add up.
* **Public API.** The app sees `NetworkCause.blocked`. A new value would break
  every `switch` over the enum, and what the app can do is the same.

### Consequences

* Good, because a lost session costs one question to the resolver and a short
  silence, where it cost the rest of the track.
* Good, because the refused and the gone share one road, and the machine
  gains only the step it is at.
* Good, because up to five segments missing for good are heard as a jump, with
  no silence and with all that was read before them still there.
* Bad, because with a source resolver the same hole is heard as a short
  silence: the entry opens again before anything is left out.
* Good, because a track without its first segments starts as soon as any other.
* Bad, because a track with no segment at all takes 2.5 s to say so: a server
  that converts the track often has the first one by then.
* Bad, because a source that cannot seek starts over when it opens again, as
  it does after a 403.
* Neutral, because a live stream goes on leaving out what it no longer has.
