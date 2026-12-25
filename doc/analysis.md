The player can show you the sound it plays: a spectrum that moves with the music, the waveform of a whole track, a loudness meter. It can also measure how loud a track is, so that you can play all of them at the same level. Each of these is a stream. The work starts when you listen and stops when you cancel, so an app that uses none of them pays nothing.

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

`stream.waveform` describes the whole track in about 2000 steps, so you can draw it as a seek bar. For each step you get the lowest and the highest sample, and in `rms` the average level:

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

A few files say they are shorter than they are. The waveform then covers all the audio, so place the playback position with `wave.duration` and not with the duration of the player. Over HTTP this needs a track that plays from its start and fits in the cache of the player. Otherwise the waveform and the loudness stop at the length the file declares.

The stream sends `null` when a new track loads, so the old waveform does not stay on the screen. Then it sends the new one several times, more complete each time. Modern music is often so loud that the peaks fill the whole height. Drawing `rms` on top in a darker colour brings the shape back.

How soon the waveform is complete depends on where the track comes from:

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/source.svg" width="100%" alt="Six sources at one moment. Local and smb2 files are decoded ahead by 4 workers or by 1, HTTP files from the cache as they download: these get a loudnessScan. HLS, DASH and external tracks grow as they play, live audio keeps a window of 87 min at most, with no loudnessScan."></picture>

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

Leave ReplayGain off when you do this, or the two corrections add up. The volume changes when the scan is ready, which can be a moment after the track has started. To avoid that, save the result and set the gain yourself when the same track comes again.

HLS, DASH and live streams cannot be read ahead, so their scan ends with `unavailable`. The [LoudnessScan](https://pub.dev/documentation/mpv_audio_kit/latest/mpv_audio_kit/LoudnessScan-class.html) reference describes the other results, such as the peaks.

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

## With more than one player

The analysis is shared by all the players of an app. `fft` and `pcm` show the player that wrote sound last, and the waveform and the scan belong to the track that was opened last. If your app plays two things at once, show them for one player only.
