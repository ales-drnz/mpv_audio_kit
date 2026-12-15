Shape the sound with a chain of FFmpeg filters. The chain works the same on every platform, the web included.

<img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/diagrams/effects_chain.png" width="100%" alt="Effects chain: the same waveform probed before and after the equalizer, after the compressor and after the volume">

## Chain

The chain is a list of stages, one class per filter. Stages run in list order, and a filter can appear more than once.

```dart
await player.setAudioEffects([
  EqualizerEffect(frequency: 100, width: 50, widthType: EqualizerWidthType.h, gain: 3),
  AcompressorEffect(threshold: 0.1, ratio: 4),
  AlimiterEffect(limit: 0.9), // limit last
]);
```

`setAudioEffects` replaces the whole chain, for a preset or saved settings. `updateAudioEffects` changes the current one, for a slider or a toggle:

```dart
await player.updateAudioEffects((fx) => [
  for (final e in fx)
    e is AcompressorEffect ? e.copyWith(enabled: false) : e,
]);
```

A stage with `enabled: false` stays in the list with its settings, and the sound bypasses it.

Moving a slider updates the running filter without a glitch for most gains, frequencies and levels. The class docs mark the parameters that update live. Adding, removing or reordering stages rebuilds the ones they touch. The chain stays from one entry to the next.

```dart
player.stream.audioEffects.listen((fx) => print('${fx.length} stages'));

await player.setAudioEffects(const []); // clear
```

## Effects

Each FFmpeg filter has a class named after it: `acompressor` is `AcompressorEffect`. Its parameters are the filter's options in camelCase, so `level_in` is `levelIn`.

```dart
await player.setAudioEffects(const [
  LoudnormEffect(i: -16, tp: -1.5, lra: 11),     // EBU R128 loudness
  SuperequalizerEffect(params: {'4b': 1.5, '8b': 0.5}),
  BassEffect(gain: 4, frequency: 100),
  AtempoEffect(tempo: 1.1),                      // tempo without pitch change
  CrossfeedEffect(),                             // for headphones
]);
```

Every numeric parameter has bounds and a default for a slider, such as `AcompressorEffect.thresholdMin`, `thresholdMax` and `thresholdDefault`. Parameters with fixed choices are enums. The band gains of `SuperequalizerEffect` go in its `params` map, with their ranges in the class docs.

| Group | Effects |
| :--- | :--- |
| Dynamics and loudness | `acompressor`, `agate`, `alimiter`, `compand`, `deesser`, `dynaudnorm`, `loudnorm`, `mcompand` and 9 more |
| Equalization and tone | `bass`, `treble`, `equalizer`, `superequalizer`, `firequalizer`, `lowshelf`, `highshelf` and 5 more |
| Filters | `highpass`, `lowpass`, `bandpass`, `bandreject`, `allpass` and 4 more |
| Pitch and tempo | `atempo`, `asetrate`, `aresample`, `afreqshift`, `aphaseshift` |
| Stereo and space | `crossfeed`, `extrastereo`, `stereowiden`, `haas`, `surround`, `virtualbass` and 3 more |
| Creative | `aecho`, `chorus`, `flanger`, `aphaser`, `tremolo`, `vibrato` and 7 more |
| Restoration | `adeclick`, `adeclip`, `afftdn`, `anlmdn`, `arnndn` and 7 more |
| Utility | `afade`, `silenceremove`, `apad`, `aformat`, `pan`, `channelmap`, `aeval` and 2 more |

There are 86 in all. The API reference lists every class with its options.

## Convolution and headphones

Two more stages take their sound from files. `ConvolutionEffect` convolves with an impulse response: a room, a speaker cabinet or a correction filter. `HeadphoneEffect` places the speakers of the audio around your head through head-related impulse responses (HRIRs).

`ImpulseResponse.load` reads a WAV or FLAC from a path, a `file://` URL or an `asset://`. It refuses what a stage cannot use with an `ImpulseResponseException` that gives the reason. Loading is not available on the web.

```dart
final hall = await ImpulseResponse.load('asset://assets/irs/hall.wav');
await player.setAudioEffects([
  ConvolutionEffect(hall, gainDb: hall.analysis?.suggestedPreampDb ?? 0, mix: 0.3),
]);
```

The response is used as it is, with no normalization. `gainDb` sets the level of the convolved signal. The analysis of a WAV suggests a gain that keeps the loudest frequency of the response at 0 dB, and gives the position of its peak in `latencySamples`. A response that peaks late, such as a linear-phase filter, delays the sound by that much.

The audio is resampled to the rate of the response, so the level is the same at every rate. A mono response applies to every channel. A response with several channels sets the channel layout. A response of 4 channels is true stereo, in the order left to left, left to right, right to left, right to right.

`gainDb` and `mix` change live, over 40 ms so the jump does not click. `mix: 0` silences the convolution without a rebuild, while it still runs. Below 1 the dry sound is not delayed to match the response, so a response that peaks late blends with a comb. Another response, or a mix that reaches 1 from below or leaves it, rebuilds the stage.

The chain opens the file at every load and seek. A file that is gone when the chain is written makes `setAudioEffects` throw `ImpulseResponseException`, and the chain keeps its earlier stages. A file that goes later makes the next track play nothing. On a desktop CPU a stage takes about 1% of a core with a response of a few seconds, and a seek takes 10 to 25 ms more, because the response is read again.

`HeadphoneEffect` takes the speakers of the audio in `map`, in the order of the HRIRs: one stereo file per speaker, or one file with a pair of channels per speaker, up to 9 speakers. Each HRIR has at most 65536 samples, 1.36 s at 48 kHz: a longer response with the room in it goes in `ConvolutionEffect`. The output is stereo.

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
    hrirs: [for (final s in speakers) await ImpulseResponse.load('$dir/${s.ffmpegName}.wav')],
  ),
]);
```

FFmpeg lowers each speaker by 3 dB so the sum does not clip, and `gainDb` adds to that. The low frequency channel reaches both ears with `lfeGainDb`, and its HRIR is not used. Nothing changes live: a change rebuilds the stage.

## Any other filter

A `RawAudioEffect` adds a filter the typed classes do not cover:

```dart
await player.setAudioEffects(const [
  RawAudioEffect('lavfi-aeval=val(0)*0.5|val(1)*0.5'),
  AcompressorEffect(threshold: 0.1),
]);
```

A raw stage is never updated live. A change to it rebuilds the chain, while the typed stages around it still update live.

## ReplayGain

`setReplayGain` applies the gain from the file's tags.

```dart
await player.setReplayGain(const ReplayGainSettings(
  mode: ReplayGain.track, // or .album, .no
  preamp: 2.0,            // dB on top of the tag
  fallback: -6.0,         // dB for files without tags
));
```

See the [Playback](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Playback-topic.html) topic for gapless playback and prefetch.
