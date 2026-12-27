---
status: accepted
date: 2026-12-27
---

# The analysis belongs to a player and an entry, behind player.analysis

## Context and problem statement

The spectrum, the samples, the taps, the waveform and the loudness scan keep
their native state in variables of the process. With two players, one reads
the sound of the other: on libmpv-r34 a player on a 440 Hz tone gets samples
of the 3000 Hz tone of the second one, and its scan never ends when the
second one closes a file (`two_players_test`). There is also one result per
process, so the entry that comes next cannot be measured without losing the
one that plays.

Version 0.10.0 adds exact reads of the samples, a waveform to zoom into,
silences, energy, and the loudness of an entry before it plays. Later ones
will add more. Where does the state live, how do the samples come out, and
what does the app see?

## Decision drivers

* No value of one player, or of one entry, reaches another.
* The core and the audio thread never wait for an analysis.
* A result that is not whole says so, and is never cut in silence.
* `PlayerAnalysis` grows in later versions without breaking an app.
* The same functions on the web, with the limits told.

## Considered options

For the state:

* A table by player, looked up from the process: a lock or a search in the
  audio callback, and pointers that come back for another player.
* Inside the filter or the audio output: it dies at each change of format.
* One object per core, reached from `mpv_global`, which every part has.

For the samples: a property (it runs on the core thread, 8 ms for each read
of 60 s, and cannot be cancelled), new C functions (more exports, a second
binding for the web), or asynchronous mpv commands (0.08 ms of the core,
cancelled in 1 ms on a file).

For the interface: members on `PlayerApi` and `PlayerStream` (each new one
breaks a fake written by hand), an extension on `Player` (a fake cannot
replace it), or one member with an object of its own.

## Decision outcome

* **State.** One `mak_core` per core, reached from `mpv_global` and freed
  after the audio output and the filters. An analysis is an object of its
  own, counted by reference: its results, their lock and whether it was
  cancelled. The core points at two of them, the one of the entry that plays
  and the one asked for next, and a detached thread holds the analysis, never
  the core. A late result lands in an object nobody reads. The wait for the
  threads at the exit, the limit on their number and the registry of
  `mak-pcm://` stay of the process.
* **Samples.** Asynchronous commands. The reader stays open between two
  blocks, and closes with the track, with `close()` or with the player.
  `openTrack(index:)` reads an entry of the queue too.
* **Sample N** is the N-th of a decode from the start, without the delay and
  the padding of the encoder. PCM, FLAC, ALAC, WavPack, TTA and MP3 are read
  with a seek, when the time base of the file tells one sample from the next;
  the other formats from the start, since a seek gives other values in AAC
  and AC-3. To go back in those, the reader opens the decoder again: a flush
  leaves state behind. A broken frame is silence of its length.
  `exact: false` seeks in AAC inside MP4 too: the values may differ, the
  position never does. Ogg, Matroska and ADTS still go from the start.
* **Waveform.** A close look decodes its part. A wide one fills a summary the
  reader keeps: the lowest, the highest and the RMS of every 256 samples, and
  twice as many whenever a channel would pass 262,144 of them. There is one
  level, not a pyramid: adding up its bins for a whole screen takes less than
  a frame.
* **A measure** runs in slices of 0.25 s of work, each a command, so it can
  be paused and stopped, and tells how far it got.
* **One decoder.** The scan, the cache and the reader open it as mpv does,
  so that they measure what is heard.
* **An entry before it plays.** `analyze(index)` takes the entry at the index
  when it is called, and stays with it when the playlist changes. It ends
  when the entry leaves the playlist, when the app stops listening or when
  the player is disposed. The core closes the readers of a file that ends,
  so an entry skipped meanwhile is measured again from its start, and one
  whose file loads is waited for. It uses the address the resolver gives, asked for
  once, and the network options of that entry, never those of the one that
  plays. It runs only when the app asks, since over HTTP it is a second
  download, and never opens again a source that cannot be: a live stream,
  HLS, DASH, a transcode. The result passes on to playback only when the
  track, the start and the length are the same.
* **Interface.** One new member, `analysis`, on `PlayerApi`. `PlayerAnalysis`
  and `TrackSamples` are `abstract base` classes whose bodies throw
  `UnsupportedError`: a method added later breaks no fake that extends them,
  while a new parameter does. So `analyze` and `watch` take an
  `AnalysisRequest`, which says what to measure and can grow, and both are
  streams, with the progress on the way. The results are final classes with
  optional fields: null is "not measured". `SamplesUnavailableException` is a
  `PlayerException`, and its reasons are constants, not an enum, so that a
  new one breaks no `switch`.
* **What stays.** `stream.waveform`, `stream.loudnessScan` and
  `stream.loudnessMeter` keep their place: they follow playback, live streams
  included.

### Consequences

* Good, because two players, and two entries, no longer mix.
* Good, because the beats, the continuous samples and the signal path can
  come later behind the same member.
* Bad, because a fake of `PlayerApi` with no `noSuchMethod` needs the new
  member, and `implements PlayerAnalysis` does not compile: MIGRATION.md.
* Bad, because `fft` and `pcm` of a player no longer show the output of
  another one, which the documentation told.
* Bad, because a `switch` over every `PlayerException` needs a new case:
  MIGRATION.md.
* Bad, because over the network a measure downloads the track a second time,
  also of the track that plays: the cache of playback feeds one reader, the
  waveform and the scan.
* Neutral, because a second player on the same file scans it again.
