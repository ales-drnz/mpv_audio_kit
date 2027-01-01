The player can show you the sound it plays: a spectrum that moves with the music, the waveform of a whole track, a loudness meter. It can also read and measure a track before it plays: how loud it is, where it is silent, and its exact samples at any point.

There are two ways in. The streams, such as `stream.fft` and `stream.waveform`, follow what plays. `player.analysis` works on any entry of the playlist, apart from playback. The work starts when you ask for it and stops when you cancel, so an app that uses none of this pays nothing.

| To get | Use | For | Over the network |
| :--- | :--- | :--- | :--- |
| A waveform as a seek bar | `stream.waveform` | The track that plays | Uses what the player downloads |
| The loudness of a track | `stream.loudnessScan` | The track that plays | Uses what the player downloads |
| Loudness, silences and energy | `player.analysis.analyze()` | One entry, before or while it plays | Uses what the player downloads, otherwise downloads the track once more |
| The same, without asking each time | `player.analysis.watch()` | The track that plays, then every one that follows | Uses what the player downloads, otherwise downloads the track once more |
| Exact samples, or a waveform to zoom into | `player.analysis.openTrack()` | One entry, before or while it plays | Uses what the player downloads, otherwise downloads the parts you read |

## Drawing a spectrum

A spectrum shows how much of each frequency there is, with the bass on the left and the treble on the right. `stream.fft` sends about 30 frames a second, and each one has 64 bars ready to draw:

```dart
class SpectrumPainter extends CustomPainter {
  SpectrumPainter(this.bands);

  final List<double> bands;

  @override
  void paint(Canvas canvas, Size size) {
    final width = size.width / bands.length;
    final paint = Paint()..color = Colors.blue;
    for (var i = 0; i < bands.length; i++) {
      final height = bands[i] * size.height; // each band goes from 0 to 1
      canvas.drawRect(
        Rect.fromLTWH(i * width, size.height - height, width - 1, height),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(SpectrumPainter old) => old.bands != bands;
}
```

Put it in a `StreamBuilder<FftFrame>` and give it `frame.bands`. The bars are already smoothed, so you do not need an animation of your own.

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/spectrum.svg" width="100%" alt="One measured signal at 48 kHz: the newest 4096 samples, 85 ms, with a Hann window on the last 2048; their FFT of 1024 bins from 0 to 24 kHz, between -100 and -30 dB; and FftFrame.bands, 64 bars on a log axis from 20 Hz to 20 kHz, every 33 ms."></picture>

While the player is paused no frames arrive, so the last bars stay on the screen. Animate them to zero yourself if you prefer to see them fall.

### Changing how it looks

```dart
player.updateSpectrum((settings) => settings.copyWith(
      bandCount: 32,
      emitInterval: const Duration(milliseconds: 16),
    ));
```

| Setting | Default | Change it when |
| :--- | :--- | :--- |
| `bandCount` | 64 | You want fewer, wider bars, or more of them |
| `emitInterval` | 33 ms | You want 60 frames a second, with 16 ms |
| `minDb`, `maxDb` | -100, -30 | The bars are always too low or always at the top |
| `attackSmoothing` | 0.5 | The bars should rise faster (towards 1) or slower |
| `releaseSmoothing` | 0.1 | The bars should fall faster (towards 1) or slower |

The [SpectrumSettings](https://pub.dev/documentation/mpv_audio_kit/latest/mpv_audio_kit/SpectrumSettings-class.html) reference has the remaining ones.

## Reading the samples

For a level meter or an oscilloscope you need the sound itself. `stream.pcm` gives you its samples, the numbers that make up the sound wave, from -1 to 1. With stereo they alternate between left and right:

```dart
player.stream.pcm.listen((frame) {
  var peak = 0.0;
  for (final sample in frame.samples) {
    peak = max(peak, sample.abs());
  }
  showLevel(peak);
});
```

Each frame holds the latest moment of sound, and repeats a part of the frame before. That makes no difference to a meter, but leave out the repeated part if you draw a line that scrolls.

### Before and after an effect

`fft` and `pcm` show the sound as it leaves the player, with effects and volume applied. An equaliser screen often shows the sound before and after its own effect. A tap reads it at that point:

```dart
final processor = BandProcessor(player.state.settings.spectrum);

player.stream
    .tap(AudioFilter.equalizer, side: TapSide.pre)
    .listen((frame) {
  final spectrum = processor.process(frame);
  if (spectrum != null) showInput(spectrum.bands);
});
```

A tap gives you samples. `BandProcessor` turns them into the same bars as `stream.fft`. Use one processor for each tap, and `TapSide.post` for the sound after the effect.

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/taps.svg" width="100%" alt="stream.tap keeps 3 s of sound, at most 16 MB a side; stream.pcm keeps 256 KiB, 0.68 s at 48 kHz stereo. Below, four reads on an axis of 190 ms: each takes 4096 samples, 85 ms, every 33 ms, so about 1584 are new and the rest were read before."></picture>

The effect has to be in the chain and enabled, otherwise the tap sends nothing.

## Drawing the waveform of a track

`stream.waveform` describes the whole track in up to 2000 steps, so you can draw it as a seek bar. For each step you get the lowest and the highest sample, and in `rms` the average level:

```dart
_waveSubscription =
    player.stream.waveform.listen((wave) => setState(() => _wave = wave));

// In dispose()
_waveSubscription.cancel();

// In the painter
void paintWave(Canvas canvas, Size size, WaveformData wave) {
  final middle = size.height / 2;
  final paint = Paint()..color = Colors.blue;
  for (var i = 0; i < wave.bins; i++) {
    if (wave.filled[i] == 0) continue; // not known yet
    final x = i / wave.bins * size.width;
    canvas.drawLine(
      Offset(x, middle - wave.max[i] * middle),
      Offset(x, middle - wave.min[i] * middle),
      paint,
    );
  }
}
```

A few files say they are shorter than they are. The waveform then covers all the audio (over HTTP, when the server supports range requests), so place the playback position with `wave.duration` and not with the duration of the player. It then has between 1000 and 2000 steps.

The stream sends `null` when a new track loads, so the old waveform does not stay on the screen. Then it sends the new one several times, more complete each time. Modern music is often so loud that the peaks fill the whole height. Drawing `rms` on top in a darker colour brings the shape back.

How soon the waveform is complete depends on where the track comes from:

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/source.svg" width="100%" alt="Six sources at one moment. Local and smb2 files are decoded ahead by 4 workers or by 1, HTTP files, HLS and DASH from the cache as they download: these get a loudnessScan. A stream that cannot seek and an external track grow as they play, live audio keeps a window of 87 min at most, with no loudnessScan."></picture>

An ordinary file over HTTP is not downloaded twice, because the waveform is made from the player's cache. A second download is needed only when the cache does not hold the whole track, for example after a seek far ahead.

Some music servers convert a track while they send it, which is called transcoding, and do not say how long it is. Pass the length as `Media.waveformDurationHint`, and the waveform fills ahead of the playback for these too.

For a live station the waveform covers what is still in the cache. Step 0 is then not the start of a track but the time in `wave.start`.

## Playing every track at the same loudness

If your files have ReplayGain tags, the [Effects](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Effects-topic.html) guide shows a way that needs no measuring. If they do not, `stream.loudnessScan` measures each track as it loads, much faster than it plays:

```dart
const target = -18.0; // LUFS, the unit of loudness

player.stream.loudnessScan.listen((scan) async {
  switch (scan?.state) {
    case null: // a new track
      await player.setVolumeGain(0);
    case LoudnessScanState.ready:
      final gain = target - scan!.integrated!;
      await player.setVolumeGain(gain.clamp(-24.0, 6.0));
    default:
      break;
  }
});
```

Leave ReplayGain off when you do this, or the two corrections add up. The volume changes when the scan is ready, which can be a moment after the track has started.

To have the right volume from the first note, measure the next track while this one plays. The player remembers the result, so `watch` has it as soon as the track starts:

```dart
const target = -18.0; // LUFS

player.analysis.watch().listen((result) async {
  if (result == null) return; // a new track, not measured yet
  if (!result.complete && result.unavailable == null) return;
  final measured = result.loudness?.integrated;
  final gain = measured == null ? 0.0 : target - measured;
  await player.setVolumeGain(gain.clamp(-24.0, 6.0));
});

await player.setPrefetchPlaylist(true);

player.stream.prefetchState.listen((state) async {
  if (state != PrefetchState.ready) return; // the next track is open
  final playlist = player.state.playback.playlist;
  final next = playlist.index + 1;
  if (next >= playlist.items.length) return;
  try {
    await player.analysis.analyze(next).last;
  } on SamplesUnavailableException {
    // A live stream, for example: it plays without a correction.
  }
});
```

Use this in place of `stream.loudnessScan`, not beside it. The next track is measured from what the player downloads ahead, in one download, so wait for `PrefetchState.ready`: an earlier `analyze` downloads a file once more, and cannot read HLS or DASH. [Measuring a track before it plays](#measuring-a-track-before-it-plays) tells what else `analyze` gives you.

HLS and DASH tracks are measured as they download, so their loudness is ready once the whole track is there. A live stream ends with `unavailable`, and so does one that cannot seek, unless you give its length as `Media.waveformDurationHint`. The [LoudnessScan](https://pub.dev/documentation/mpv_audio_kit/latest/mpv_audio_kit/LoudnessScan-class.html) reference describes the other results, such as the peaks.

## Showing a loudness meter

A meter shows how loud the sound is at this moment. It is an effect that changes nothing and only measures, so add it to the chain first:

```dart
await player.updateAudioEffects(
  (effects) => [...effects, const Ebur128Effect(metadata: true)],
);

player.stream.loudnessMeter.listen((loudness) {
  final now = loudness.momentary ?? -60;
  showLoudness(now.clamp(-60.0, 0.0));
});
```

`momentary` follows the last 0.4 seconds and `shortTerm` the last three. In silence they go down to about -120, so limit them to the range of your scale, as here.

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/loud.svg" width="100%" alt="stream.loudnessScan goes from null to scanning and ready, for the whole file. stream.loudnessMeter follows what plays every 100 ms with Ebur128Effect(metadata: true): momentary, short term and integrated loudness of a test signal over 24 s, between -36 and -6 LUFS."></picture>

The meter measures the sound after the effects that come before it in the chain, and without the volume.

## Reading a track at any point

The streams above follow what plays. `player.analysis` reads a track apart from playback, at any point and before it plays. Open a track to get its exact samples:

```dart
final track = await player.analysis.openTrack();

final start = track.sampleAt(const Duration(seconds: 90));
final range = await track.read(first: start, count: 4096);
drawSamples(range.samples, channels: range.channels);

await track.close();
```

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/analysis.svg" width="100%" alt="player.analysis.analyze(1) on a test signal of 24 s: its energy ten times a second, three silences, at the start, at 13 s and at the end, and a loudness of -19.9 LUFS. openTrack() then gives the waveform of all of it, of one second, and the exact samples of 10 ms."></picture>

`openTrack(index: 3)` opens another entry of the playlist. Two tracks can be open at a time, so close them when you are done.

Right after `player.open()` the file still loads. `openTrack` then waits for it, so you do not have to.

Every value is the one the file holds. In a WAV, FLAC, ALAC, WavPack, TTA or MP3 file a read is quick anywhere. In most others, such as AAC and Opus, and in Matroska and WebM files, the player decodes the track from its start to get there, so the first read late in a long track takes a moment. `track.seeks` tells you which of the two it is. For AAC in an M4A or MP4 file, `openTrack(exact: false)` skips that wait when an approximate value is enough.

### Tracks that are still downloading

Over the network, the samples come from what the player has already downloaded. That includes HLS, DASH and tracks a music server converts while it sends them, which cannot be opened a second time. If such a track does not say how long it is, pass its length as `Media.waveformDurationHint`. Without it the player takes it for a [live stream](#live-streams).

A read of a part that has not arrived yet waits for it, also while the player waits for a network that went away. For HLS, DASH and a track converted while it is sent, `track.growth` tells you what is there before you ask:

```dart
final track = await player.analysis.openTrack();

final timer = Timer.periodic(const Duration(milliseconds: 500), (timer) {
  final growth = track.growth;
  showDownloaded(track.positionOf(growth.samples));
  if (!growth.growing) timer.cancel();
});
// Call timer.cancel() before track.close().
```

`growth.samples` is how many samples you can read without waiting, and `growth.growing` says whether more can come. An ordinary file does not grow: `samples` is the length it declares, also while it downloads over HTTP, and 0 when it declares none.

A stream is exact from its start up to the first gap. A seek far ahead leaves one, because the player skips that part:

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/growth.svg" width="100%" alt="A stream of 4 minutes in three moments. While it downloads, what has arrived is exact, a read further on waits, and growth.growing is true. After a seek far ahead the start is still exact, and a read past it throws notKept. Once downloaded, all of it is exact and growing is false."></picture>

From the gap on, a read throws a `SamplesUnavailableException` with the reason `notKept`, and `analyze` and `watch` cannot finish. A lost segment leaves a gap too, and so do times that jump ahead by more than a second. When the server refuses up to five segments in a row, the part before them stays; when it refuses more, or with a source resolver, the player opens the track again near there, and the part before is not kept. In a very long track the start can drop out of the cache, with the same result. A file over HTTP has no such limit, because the player opens it again for the missing part.

### Live streams

A radio, or an HLS or DASH stream that is on the air, is read from what the player still keeps of it, and never asked for a second time. Sample 0 is the first one that is still there when you open the track, and `positionOf` tells its place on the clock of the player:

```dart
final track = await player.analysis.openTrack(exact: false);

final now = track.sampleAt(player.state.playback.position);
final range = await track.read(first: now, count: 4096);
```

`growth` tells how far the stream has arrived, as above. What the player no longer keeps is gone: a read of it throws `notKept`. How much it keeps depends on [the cache](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Network-topic.html).

One track covers one unbroken stretch. When a part is lost, the clock jumps or the format changes, `growth.growing` turns false while the station plays on. Close the track and open it again to follow what comes next.

With `exact: false`, a read near the end of an AAC or AC-3 stream is quick at any time. Without it, the player first decodes all it keeps before that point, which can be hours of audio.

### A waveform to zoom into

`stream.waveform` has at most 2000 steps for the whole track. An editor or a DJ screen needs more detail, so ask for the part on the screen, at the zoom on the screen:

```dart
const step = 256; // start at a multiple of it, see below
final start = max(0, track.sampleAt(visibleStart)) ~/ step * step;

await for (final slice in track.waveform(
  first: start,
  bins: widthInPixels,
  samplesPerBin: 512,
)) {
  addToWaveform(slice.first, slice.min, slice.max, slice.rms);
}
```

The slices arrive as they are decoded, so you can draw them one by one. `max` comes from `dart:math`. After the first look at a wide part, the player remembers a summary of the track, and the next looks come at once if `first` and `samplesPerBin` are multiples of 256. Long tracks need multiples of 512, and so on: at 44.1 kHz from about 25 minutes, at 96 kHz from about 11.

## Measuring a track before it plays

`analyze` measures any entry of the playlist: its loudness, its silences and how its energy changes.

```dart
final playlist = player.state.playback.playlist;
final next = playlist.index + 1;
if (next >= playlist.items.length) return; // this is the last track

try {
  final result = await player.analysis.analyze(next).last;
  print('Loudness: ${result.loudness?.integrated} LUFS');
  for (final silence in result.silences ?? const <SilentRange>[]) {
    print('Silence from ${silence.start} to ${silence.end}');
  }
  drawEnergy(result.energy!.values); // ten values a second
} on SamplesUnavailableException catch (e) {
  print('Not measured: ${e.reason}');
}
```

A silence is a tenth of a second or more below -60 dB. To show the progress, listen to the stream instead of waiting for `last`. To stop it, cancel the subscription. One track is measured at a time, and a second call waits for the first. If you pause a subscription, it keeps its turn.

With the silences you can skip the quiet seconds some tracks begin with:

```dart
final result = await player.analysis.analyze(index).last;
final first = result.silences?.firstOrNull;
if (first != null && first.start == Duration.zero) {
  await player.seek(first.end);
}
```

Here `index` is the track that plays. `player.analysis.watch()` measures that one without asking for it, and then every track that follows, until you cancel the subscription:

```dart
player.analysis.watch().listen((result) {
  if (result == null) return clearAnalysis(); // a new track
  if (result.unavailable != null) return showNoAnalysis();
  if (result.complete) drawEnergy(result.energy!.values);
});
```

The player remembers the last 16 results, so a track you measured shortly before it started is complete at once.

If you need only a part of it, say so and the rest is not kept:

```dart
player.analysis.analyze(4, request: const AnalysisRequest(energy: false));
```

Over the network, the track that plays is measured as it downloads. So is the next one with `setPrefetchPlaylist(true)`, from the moment `stream.prefetchState` says `ready`. The other entries of the playlist are downloaded for it, so measure them when the user asks for it or on a connection that has room.

Some sources cannot be measured. A radio has no end, so only `openTrack` reads it. HLS, DASH, a radio and a track converted while it is sent are read only while the player downloads them, so not before their turn comes, and not with the cache switched off. `openTrack` and `analyze` then give you a `SamplesUnavailableException`, whose `reason` says why, and `watch` gives a result with the same reason in `unavailable`.

With a [source resolver](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Hooks%20and%20raw%20access-topic.html), the player asks it for the URL of a track that does not play yet. Hooks do not run for an analysis, so a header set in a hook is missing there: use `Media.httpHeaders` for it.

## With more than one player

Each player has its own analysis. Two players that play at once show each its own spectrum, waveform and loudness.
