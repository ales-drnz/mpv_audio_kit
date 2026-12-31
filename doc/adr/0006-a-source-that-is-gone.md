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
* Nothing is left out before a fresh source was asked for it.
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

* **Ask again: libmpv.** A segment refused when it opens is asked for three
  more times within about 3 s, in HLS and DASH alike. Only then does the
  reading stop, with the cause `gone`, and the entry is held as for the
  network. The refused segment stays the next one to read.
* **Open again: the player.** `RecoveryMachine` takes `gone` as it takes a
  refusal (401, 403): the entry opens again from a fresh URL and goes on from
  the same time, since a new list may number its segments in another way. It
  does so at once, because the server did answer. While the cache plays it
  asks nothing. An entry that waited for the network and learns it when the
  server is back takes the same road.
* **Leave out: the player asks, libmpv does it.** Only two sources that stop
  at the same place show a hole in the track. The player then writes
  `demuxer-read-skip`, which leaves out that one segment and counts it. A
  source that has no segments refuses it, and has failed.
* **Fail: the player.** When the segment after the one left out does not come
  either, that source failed. Three of them, or one when no resolver can give
  another URL, end the entry with an `EndFileError`, and the next one plays,
  with the guard that keeps a dead server from running through the queue.
  With none after it, the entry waits within the budget of any other wait,
  and opens again after 15, 30 and then every 60 s: each open can start a new
  conversion on the server.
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
  which has its own road. The new address is used only when the old one fails
  after the answer, so an app with several of them keeps its cache through a
  short cut. The entry then opens on the road above, with the answer it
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
* Bad, because one segment missing for good is heard as a few seconds of
  silence, where it was a jump: the core asks again for it, the entry opens
  again, and the core asks once more.
* Bad, because a source that cannot seek starts over when it opens again, as
  it does after a 403.
* Neutral, because a live stream goes on leaving out what it no longer has.
