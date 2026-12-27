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

* **State.** One `mak_core` per core, counted by reference. A detached
  thread carries the core and the generation together, never a generation
  alone. Inside it, results are kept by entry: the one that plays and the one
  asked for next. The wait for the threads at the exit and the registry of
  `mak-pcm://` stay of the process.
* **Samples.** Asynchronous commands. The reader stays open between two
  blocks, and closes with the track, with `close()` or with the player.
* **Sample N** is the N-th of a decode from the start, without the delay and
  the padding of the encoder. PCM, FLAC, ALAC, WavPack, TTA and MP3 are read
  with a seek; the other formats from the start, since a seek gives other
  values in AAC and AC-3. `exact: false` seeks in them too, and says so.
* **An entry before it plays.** `analyze(index)` takes the entry at the index
  when it is called, and stays with it when the playlist changes. It ends
  when the entry leaves the playlist or the player is disposed. It runs only
  when the app asks, since over HTTP it is a second download, and never opens
  again a source that cannot be: a live stream, HLS, DASH, a transcode.
* **Interface.** One new member, `analysis`, on `PlayerApi`. `PlayerAnalysis`
  and `TrackSamples` are `abstract base` classes whose bodies throw
  `UnsupportedError`: a method added later breaks no fake that extends them.
  The results are final classes with optional fields.

### Consequences

* Good, because two players, and two entries, no longer mix.
* Good, because the beats, the continuous samples and the signal path can
  come later behind the same member.
* Bad, because a fake of `PlayerApi` with no `noSuchMethod` needs the new
  member, and `implements PlayerAnalysis` does not compile: MIGRATION.md.
* Bad, because `fft` and `pcm` of a player no longer show the output of
  another one, which the documentation told.
* Neutral, because a second player on the same file scans it again.
