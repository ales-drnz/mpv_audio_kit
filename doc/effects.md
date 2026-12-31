Effects change the sound on its way to the speakers: an equaliser, a compressor, a room, the same loudness for every track. There are 88 of them, all filters of FFmpeg, and they work the same on every platform, except the two that load an impulse response, which are not available on the web.

## Adding effects

Effects run one after the other, in the order of the list you give:

```dart
await player.setAudioEffects(const [
  BassEffect(gain: 4),
  AcompressorEffect(threshold: 0.1, ratio: 4),
  AlimiterEffect(limit: 0.9, level: false),
]);
```

This raises the bass by 4 dB, evens out loud and quiet passages with a compressor, and ends with a limiter. An effect that makes the sound louder can push the peaks too high, which you hear as distortion. The limiter holds them back, so keep it last.

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/chain.svg" width="100%" alt="Decoder, equalizer, acompressor, volume, output. Four taps show the same 2.4 s on a dBFS scale: peaks of -6.0, -3.0, -7.7 and -13.7 dB, RMS of -15.6, -13.4, -19.8 and -25.8 dB, before the equalizer, after it, after the acompressor and at stream.pcm."></picture>

The list stays in place for the tracks that follow. Every call to `setAudioEffects` replaces it, and an empty list turns everything off:

```dart
await player.setAudioEffects(const []);
```

If FFmpeg refuses a value, the call throws an `MpvCommandException`. The effects you had before stay in place, so the music is not affected.

A few effects also depend on the file: `HdcdEffect` needs 16-bit stereo, for example. When one cannot start on a track, the call does not throw. The track plays without that effect, which stays in the list for the next one, and `stream.error` says why.

## Finding the right effect

| To do this | Use |
| :--- | :--- |
| Raise or lower the bass or the treble | `BassEffect`, `TrebleEffect` |
| Build an equaliser | `EqualizerEffect` for one band, `SuperequalizerEffect` for 18 |
| Even out loud and quiet passages | `AcompressorEffect`, `DynaudnormEffect` |
| Make speech clearer | `SpeechnormEffect`, `DialoguenhanceEffect` |
| Bring every track to the same loudness | `LoudnormEffect`, or ReplayGain as described further on |
| Stop peaks from distorting | `AlimiterEffect` |
| Make headphones less tiring | `CrossfeedEffect` |
| Widen the stereo image | `StereowidenEffect`, `ExtrastereoEffect` |
| Remove noise or clicks | `AfftdnEffect`, `AdeclickEffect` |
| Add an echo or a chorus | `AechoEffect`, `ChorusEffect` |

Every class is named after its FFmpeg filter, and its parameters after the options of that filter: `acompressor` is `AcompressorEffect`, and `level_in` is `levelIn`. The [AudioEffect](https://pub.dev/documentation/mpv_audio_kit/latest/mpv_audio_kit/AudioEffect-class.html) reference links to all of them.

Most effects do something useful as they are, but not all. `EqualizerEffect()` changes nothing until you give it a frequency and a gain. `BiquadEffect()` is silent without its coefficients. `AintegralEffect()` makes the sound many times louder, so put a limiter after it.

To change only the speed or the pitch, you do not need an effect. Use `setRate` and `setPitch`.

## Changing an effect while it plays

`updateAudioEffects` gives you the current list and takes the new one. For a slider, replace the effect with a copy that has the new value:

```dart
Slider(
  min: -12,
  max: 12,
  value: gain,
  onChanged: (value) {
    setState(() => gain = value);
    player.updateAudioEffects((effects) => [
      for (final effect in effects)
        effect is BassEffect ? effect.copyWith(gain: value) : effect,
    ]);
  },
);
```

Every numeric parameter has its limits in the class, such as `AcompressorEffect.ratioMin`, `ratioMax` and `ratioDefault`. They are often much wider than what sounds good: for a gain, 12 dB each way is plenty.

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/live.svg" width="100%" alt="Three paths of a change. A live value such as gain, frequency or threshold goes out as af-command and the filter goes on. Any other change goes as af set and rebuilds only the changed stages. A refused value throws MpvCommandException and the last good chain stays."></picture>

In the reference of a class, `runtime-tunable` marks the parameters that change without rebuilding the effect. Only these are suited to a slider that moves while the music plays.

### Turning one effect off

To let the user switch an effect off and on again, keep it in the list with `enabled: false`. The sound skips it, and its settings are not lost:

```dart
await player.updateAudioEffects((effects) => [
  for (final effect in effects)
    effect is AcompressorEffect ? effect.copyWith(enabled: false) : effect,
]);
```

### An equaliser with several bands

The same effect can be in the list more than once. An equaliser is one `EqualizerEffect` for each band:

```dart
const bands = [60.0, 230.0, 910.0, 3600.0, 14000.0];

Future<void> applyEqualizer(List<double> gains) {
  return player.setAudioEffects([
    for (final (i, frequency) in bands.indexed)
      EqualizerEffect(frequency: frequency, gain: gains[i]),
    const AlimiterEffect(limit: 0.9, level: false),
  ]);
}
```

`setAudioEffects` compares the new list with the old one. If only the gains have changed, the effects are not rebuilt, so you can call this function from the sliders too.

`SuperequalizerEffect` has its 18 bands ready. Its values multiply the sound instead of adding dB: 1 leaves a band as it is and 2 doubles it.

## The same loudness for every track

Tracks from different albums can be much louder or quieter than each other. Many music files carry ReplayGain tags, which say how far to turn each one up or down. The player uses them if you ask:

```dart
await player.setReplayGain(const ReplayGainSettings(
  mode: ReplayGain.track,
  fallback: -6,
));
```

`ReplayGain.track` brings every track to the same level, which suits a shuffled queue. `ReplayGain.album` treats an album as one piece, so its quiet songs stay quieter than its loud ones. `fallback` is the gain in dB for files without tags. A value around -6 stops them from being much louder than the rest.

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/gain.svg" width="100%" alt="Two curves. ReplayGain, here 4 dB, is held under 1 over the peak of the tag when clip is false. The volume is cubic: 50 is -18.1 dB, 100 is 0 dB, 130 is +6.8 dB. setVolume, ReplayGain and setVolumeGain multiply, and give the output."></picture>

If most of your files have no tags, `LoudnormEffect(i: -16, tp: -1.5)` measures the sound as it plays and adjusts it. It works on anything, radio included, but it also reduces the difference between the loud and the quiet parts of a piece. To keep that difference, measure each track before it plays, as the [Visualizer and analysis](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Visualizer%20and%20analysis-topic.html) guide shows.

## Rooms, speakers and headphones

An impulse response is a short recording of how a room, a speaker or a pair of headphones answers to a click. `ConvolutionEffect` applies one to the music, for a reverb or for a correction filter made for your speakers:

```dart
try {
  final hall = await ImpulseResponse.load('asset:///assets/hall.wav');
  await player.setAudioEffects([
    ConvolutionEffect(
      hall,
      mix: 0.3,
      gainDb: hall.analysis?.suggestedPreampDb ?? 0,
    ),
  ]);
} on ImpulseResponseException catch (e) {
  showMessage('This file cannot be used: ${e.message}');
}
```

The file can be a WAV or a FLAC, from the device or from your assets. `mix` goes from 0, the music alone, to 1, only the processed sound. For a reverb use a low value, and for a correction filter leave it at 1.

Responses differ a lot in level, and nothing evens them out for you. `suggestedPreampDb` is a safe gain worked out from the samples. It is only there for WAV files, so with a FLAC choose the gain yourself. `gainDb` and `mix` are safe to put on a slider, except that going to or from a `mix` of exactly 1 rebuilds the effect.

Keep the file in place while the effect is in use, because the player reads it again at every track and every seek. `ImpulseResponse.load` does not work on the web.

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/ir.svg" width="100%" alt="ConvolutionEffect takes a response of 1, 4 or n channels; a chart shows gainDb going from 0 to -12 dB in 5 steps from 0 to 40 ms. HeadphoneEffect places up to 9 speakers around the head, each with a response of at most 65536 samples, 1.36 s at 48 kHz, and gives stereo."></picture>

### Surround sound on headphones

`HeadphoneEffect` makes the speakers of a surround track seem to stand around the listener. It needs a set of recordings called HRIRs, one for each speaker, which you can find online or measure:

```dart
const speakers = [
  HeadphoneSpeaker.frontLeft,
  HeadphoneSpeaker.frontRight,
  HeadphoneSpeaker.frontCenter,
  HeadphoneSpeaker.lowFrequency,
  HeadphoneSpeaker.backLeft,
  HeadphoneSpeaker.backRight,
];

await player.setAudioEffects([
  HeadphoneEffect(
    map: speakers,
    hrirs: [
      for (final speaker in speakers)
        await ImpulseResponse.load('$folder/${speaker.ffmpegName}.wav'),
    ],
  ),
]);
```

`map` says which speaker each file belongs to, in the same order. This example expects files named `FL.wav`, `FR.wav` and so on, each with a channel for the left ear and one for the right. The low-frequency speaker needs a file too, although its content is not used. Some sets come as a single file, and the [HeadphoneEffect](https://pub.dev/documentation/mpv_audio_kit/latest/mpv_audio_kit/HeadphoneEffect-class.html) reference explains how to use them.

## Writing a filter by hand

If no class does what you need, `RawAudioEffect` takes an FFmpeg filter as text, with `lavfi-` before its name. This one plays both channels at half the level:

```dart
await player.setAudioEffects(const [
  RawAudioEffect('lavfi-aeval=val(0)*0.5|val(1)*0.5'),
  AcompressorEffect(threshold: 0.1),
]);
```

A change to it always rebuilds the effects, so it does not suit a slider.
