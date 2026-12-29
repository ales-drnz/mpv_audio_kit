---
status: accepted
date: 2026-12-29
---

# The analysis reads the packets the player already downloaded

## Context and problem statement

Record 0004 gives the analysis a decoder of its own, which opens the source
again. Over the network that is another download: with the waveform, the
loudness, `analyze` and `openTrack` on one FLAC the server sends it over
three times, on four connections. And a source that cannot be opened again,
which is every transcode, HLS and DASH, has no exact samples at all.

The player already holds the compressed packets of the track, in the cache of
its demuxer. Can the analysis decode those, and what does it say when some
are missing?

## Decision drivers

* Never an approximate sample: what is missing is declared.
* Playback and the audio output never wait for an analysis.
* Never a second request to a stream that cannot be opened again.
* A file gives the same samples as with libmpv-r36.
* An app that reads a file today reads a stream with the same code.

## Considered options

* A second store of the packets, beside the cache. It would hold less than
  the cache does (48 or 128 MB against 80 or 200) and lose the start of a
  file the cache still has.
* Sharing the decoded samples. A decode costs 0.03 to 0.13 s of CPU for a
  minute of music, and would tie the readers to each other.
* A cursor over the cache of the demuxer, one for each reader.

## Decision outcome

A cursor over the cache.

* **Source.** The reader takes its packets from a source, which is the cache
  of the player (`demux/mak_cursor`) or the file opened again, as before. The
  rest of the reader does not know which.
* **Cursor.** It takes references to the packets, 64 at a time, under the
  lock of the demuxer, and never waits with it held. It follows one queue of
  the cache, named by a serial number that changes when the queue is emptied.
* **Stretches.** Each packet carries the number of its stretch, which goes up
  with every seek of the demuxer on the network and with every lost segment.
  Timestamps do not tell: after a transcode that started again they can
  overlap, and look continuous. The number stays with the packet when mpv
  joins two parts of the cache, so a joint always shows. Reading on after a
  dropped connection keeps the number for a file on HTTP, where the bytes go
  on from the same place, and not in HLS and DASH.
* **What is exact.** From the first packet of the track to the end of its
  first stretch. Past it a read throws `notKept`, and so does one that has to
  go back to a start the cache dropped. There are no numbers for the samples
  after a hole: how many are missing is not known.
* **Sample N** stays the N-th of a decode from the start, as in record 0004,
  for a stream, for a file and with `exact: false`. It counts the samples and
  not the time, so a server that starts its transcode again between two
  segments moves the position by some milliseconds, and never the number.
* **Three ends.** The data that is not there yet, the end of the track and an
  error are three answers. A cache that is full is not the end.
* **Waiting** is in Dart. The command answers at once with the samples there
  are and keeps the place of its decoder, and the player asks for the rest
  when the cache grew. A read that is ready goes before one that waits.
* **Which source.** A stream: the cache alone. A file on the network: the
  cache while the download goes on from its start; the file again when the
  cache dropped the part, when it stopped ahead of the playback, or when the
  sample is far past the download in a format that seeks. Also a Matroska
  file, whose first sample differs between mpv and FFmpeg. A local file: the
  file, as before.
* **An entry that comes next** is read from the cache of its prefetch, once
  that began. Before, a file is opened and a stream is `notReopenable`.
* **At the open** the demuxer no longer seeks to where it already is. That
  seek asked for the first segments twice, and lost the first samples of an
  AAC track in MP4, also in playback and for a local file.
* **One loudness.** What `analyze` or `watch` measured is given to
  `stream.loudnessScan` too, and never the other way: the scan of a local
  file decodes it in parts, and can differ by some hundredths of a LUFS.
* **Waveform and loudness** stay on their feed, which shares the download
  already. HLS and DASH are no longer left out by name.
* **Interface.** `TrackSamples.growth`, never null: `samples`, how many from
  the first can be read without waiting, and `growing`, whether more can come.
  A file does not grow. There is no stream of it yet: one can be added
  without breaking anybody. A new reason, `notKept`.

### Consequences

* Good, because a stream has exact samples, and a track is downloaded once.
* Good, because no more memory is used: the cache is the one of playback.
* Bad, because a read of a stream can wait as long as the download does, also
  in pause: an app looks at `growth` first.
* Bad, because after a seek far ahead in HLS or DASH the samples end where
  the download was left, also when the listener goes back.
* Bad, because the cache switched off or on the disk gives no samples of a
  stream.
* Neutral, because the bytes read again at a joint could prove that a
  stretch goes on. That can come later behind the same interface.

### Confirmation

Decoding the cached packets with a new decoder gave the samples playback gave,
bit for bit, in 9 flows of 9: HLS with AAC, MP3 and AC-3 in MPEG-TS, HLS with
AAC, Opus and FLAC in MP4, DASH with AAC and Opus. With a transcode started
again in the middle of a segment, the first stretch stayed identical and the
joint showed in 7 cases of 7, also where the timestamps overlapped.
