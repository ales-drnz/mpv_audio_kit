# Migrating to 0.11.0

You need to change your code if your tests have a class that implements `PlayerStream`. If your app leaves HLS and DASH tracks out of the analysis, it no longer has to. Everything else keeps building.

- **A new member in your fakes.** `PlayerStream` has `exclusiveOutput`. A class that implements it needs that stream too: `Stream.empty()` is enough if your tests do not use it.
- **Streams can be analysed.** For HLS, DASH and a track converted while it is sent, `openTrack()` and `analyze()` used to throw `notReopenable`, and `watch()` gave it in `unavailable`. They now work while such a track plays, and for the next one once `setPrefetchPlaylist(true)` has opened it. If your app skipped them, you can delete that check. A track that does not say how long it is needs `Media.waveformDurationHint`. Radios and entries further on are still refused. After a seek far ahead, a read from the missing part on throws a `SamplesUnavailableException` with the new reason `notKept`.
- **The loudness scan of HLS and DASH.** `stream.loudnessScan` used to answer `unavailable` at once for them. It now gives `scanning`, then `ready` when the whole track has downloaded.
- **A read can wait.** A read of a part that has not downloaded yet completes when it arrives. For HLS, DASH and a track converted while it is sent, `track.growth` says how much is there, so you can show only that part. For any other file it gives the length the file declares, also while it downloads, and 0 when it declares none:

```dart
final growth = track.growth;
final count = min(growth.samples - first, track.maxCount);
if (count > 0) show(await track.read(first: first, count: count));
```

# Migrating to 0.10.0

You need to change your code if it does a `switch` over every `PlayerException`, if your tests have a class that implements `Player`, `PlayerApi` or `PlayerStream`, if you save the loudness of AC-3 files, or if you set one of the three options that did nothing. Everything else keeps building.

- **A new exception.** `SamplesUnavailableException` says that a track cannot be read by `player.analysis`. Add a case for it to a `switch` over `PlayerException` with no `default`.
- **A new member in your fakes.** `PlayerApi` has `analysis`, and `PlayerStream` has `live`. A class that implements `Player` itself needs `analysis` too. If your tests do not use it, `final class FakeAnalysis extends PlayerAnalysis {}` is enough. Extend it and do not implement it, so that what later versions add does not break your tests.
- **Three options are gone.** Delete `AiirEffect.response`, `AnequalizerEffect.curves` and `Ebur128Effect.video` from your code. They have done nothing since 0.9.3.
- **Each player shows its own sound.** With several players, `stream.fft`, `stream.pcm`, `stream.tap`, `stream.waveform` and `stream.loudnessScan` used to show whichever player came last. If you listened to one player to see the sound of another, listen to the one that plays.
- **Measure AC-3 and E-AC-3 again.** `stream.loudnessScan` and `stream.waveform` used to count a compression that playback leaves out, so many of these files measured quieter than they sound. If you saved their loudness, delete it and measure them once more.

# Migrating to 0.9.0

You need to change your code if it does a `switch` over `PlayerError`, or if it reconnects by itself when the network drops. Everything else keeps building. The package needs Flutter 3.41 or later.

## Add a case for NetworkError

A failed attempt to reach the network now has its own error:

```dart
player.stream.error.listen((error) {
  switch (error) {
    case EndFileError():
      showMessage('This track could not be played');
    case NetworkError(): // new
      break; // trying again, unless error.givenUp
    case LogError():
      log(error.message);
  }
});
```

A track that fails to open because of the network used to arrive as an `EndFileError`. It is a `NetworkError` now. Each failed attempt still sends an `endFile` event with the reason `error`, so check `player.state.network.wait` before you count a track as failed or move on.

## Remove your own reconnection code

Before, a dropped connection ended the track and the next one started. Now the track stays where it is, and the player reconnects by itself for up to five minutes. If your app reopened the track or seeked back to its position, delete that code, because the two would get in each other's way.

To tell the user what is going on, listen to `stream.networkWait`. The [Network and cache](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Network%20and%20cache-topic.html) guide has an example.

If you would rather keep the old behaviour:

```dart
await player.setNetworkRecovery(NetworkRecovery.off);
```

## What behaves differently

These need no change in your code. Each one can be set back.

| What changed | To set it back |
| :--- | :--- |
| Phones and TVs cache 64 MiB ahead and 16 MiB behind, instead of 150 and 50 | `setDemuxer(const DemuxerSettings())` |
| The network timeout is 15 seconds instead of 60. A server that prepares a file before it answers may need more | `setNetworkTimeout(const Duration(seconds: 60))` |
| On Android, the sound is marked as music for the system | `setAudioMediaRole(false)` |

`seek()` also works while a track is still opening, so there is no need to wait for the duration first.

If your tests have a class that implements `PlayerApi` or `PlayerStream`, add the new members: `setNetworkRecovery` and `retry` to the first, `networkRecovery` and `networkWait` to the second.

# Migrating to 0.8.0

You need to change your code if it reads values such as `state.position` straight from the state, or if it plays from a server with a self-signed certificate. The analyzer points out the first case, but not the second.

## Trust your own server

The player now checks the certificate of every `https://` server, and a home server with a self-signed one fails to open. Save its certificate as a PEM file and tell the player to trust it, before you open a track:

```dart
await player.setTlsExtraCaFile('/path/to/nas.pem');
```

If you would rather turn the check off, as it was in 0.7:

```dart
final player = Player(
  configuration: const PlayerConfiguration(tlsVerify: false),
);
```

The player then accepts any certificate, so keep this for tests. The [Network and cache](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Network%20and%20cache-topic.html) guide says more. Plain `http://`, local files and SMB are not affected.

## Read the state from its groups

The fields that 0.7.0 marked as deprecated are gone. Each value is now in one of six groups:

```dart
player.state.position // before
player.state.playback.position // after
```

The streams do not change, so `player.stream.position` stays as it is. `copyWith` still takes every field by its name.

| Group | Fields |
| :--- | :--- |
| `playback` | `playlist`, `playing`, `playWhenReady`, `completed`, `position`, `duration`, `seeking`, `seekable`, `partiallySeekable`, `percentPos`, `timeRemaining`, `playtimeRemaining`, `eofReached`, `audioPts`, `currentChapter`, `loop`, `shuffle`, `abLoopA`, `abLoopB`, `abLoopCount`, `remainingAbLoops` |
| `network` | `buffering`, `buffer`, `bufferingPercentage`, `bufferDuration`, `demuxerCacheState`, `pausedForCache`, `demuxerViaNetwork`, `demuxerIdle`, `cacheSpeed`, `cacheBufferingState`, `readError`, `skippedSegments` |
| `file` | `metadata`, `chapterMetadata`, `chapters`, `tracks`, `currentAudioTrack`, `audioParams`, `audioBitrate`, `coverArt`, `mediaTitle`, `fileFormat`, `fileSize`, `path`, `filename`, `streamPath`, `streamOpenFilename`, `playlistPath`, `currentDemuxer`, `demuxerStartTime` |
| `output` | `audioOutParams`, `audioDevice`, `audioDevices`, `audioOutputState`, `currentAo`, `systemVolume`, `systemMute` |
| `settings` | `volume`, `mute`, `volumeMax`, `volumeGain`, `volumeGainMin`, `volumeGainMax`, `rate`, `pitch`, `pitchCorrection`, `audioDelay`, `gapless`, `replayGain`, `audioEffects`, `spectrum`, `coverArtAuto`, `prefetchPlaylist`, `cache`, `demuxer`, `networkTimeout`, `tlsVerify`, `tlsCaFile`, `hlsBitrate`, `cookies`, `httpProxy`, `audioExclusive`, `audioMediaRole`, `audioBuffer`, `audioStreamSilence`, `audioNullUntimed`, `audioSpdif`, `audioSampleRate`, `audioFormat`, `audioChannels`, `audioClientName`, `audioDriver`, `mediaSession` |
| `versions` | `mpvVersion`, `ffmpegVersion` |

## Say when live PCM should play

`openPcmStream` used to play at once. It now follows `PlayerConfiguration.autoPlay`, which is off by default:

```dart
await player.openPcmStream(format); // before
await player.openPcmStream(format, play: true); // after
```

## Catch the new exceptions

| Call | Before | Now |
| :--- | :--- | :--- |
| `setMediaSession`, when it cannot take the session | `StateError` | `MediaSessionException`, with a `reason` |
| `setVolume` above 1000, `setVolumeMax`, `setVolumeGain`, `setVolumeGainMin`, `setVolumeGainMax`, `setAudioBuffer`, `setNetworkTimeout`, `setAudioSampleRate`, out of range | `MpvCommandException` | `RangeError` |
| `setAbLoopCount(-1)` | `ArgumentError` | `RangeError` |

`MediaSessionException` is a `PlayerException`, so a `switch` over `PlayerException` needs a case for it. A `RangeError` is not one, and an `on PlayerException` no longer catches it.

## Update your test doubles

A class that implements `PlayerApi` or `Player` needs the new signatures `stop({bool keepPlaylist = false})` and `openPcmStream(format, {bool? play, ...})`, and the new member `initialized`.

`Player` and `PlayerStream` can be implemented but no longer extended. `CoverArt`, `FftFrame`, `Loudness`, `LoudnessScan`, `MediaSession`, `MpvHookEvent`, `MpvLogEntry`, `PcmFrame`, `PlayerConfiguration` and `BandProcessor` can be neither.

# Migrating to 0.7.1

You need to change your code if your app runs on Linux and people use its desktop controls for stop, repeat, shuffle or speed. A few apps also have to stop editing lists that come from the state.

## Declare the actions of the Linux controls

On Linux every control used to reach the player. Now only the ones in `MediaSession.actions` do, as on the other platforms. The default has play, pause, next, previous and seek. If you want the others too, list them all:

```dart
await player.setMediaSession(const MediaSession(
  actions: {
    MediaAction.play,
    MediaAction.pause,
    MediaAction.playPause,
    MediaAction.next,
    MediaAction.previous,
    MediaAction.seek,
    MediaAction.stop,
    MediaAction.setRepeatMode,
    MediaAction.setShuffle,
    MediaAction.setPlaybackRate,
  },
));
```

## Copy a list before you change it

The lists, maps and sets that mpv fills in the state throw `UnsupportedError` when you change them. Work on a copy:

```dart
state.file.chapters.sort(byTitle); // before
final chapters = [...state.file.chapters]..sort(byTitle); // after
```

## Use dispose instead of quit

`sendRawCommand(['quit'])` and `quit-watch-later` throw `ArgumentError`. Call `await player.dispose()`.

## What behaves differently

The bands of the spectrum move more slowly with the same settings. For the motion of 0.7.0 at 30 frames per second:

```dart
player.updateSpectrum((s) => s.copyWith(
  attackSmoothing: 0.83,
  releaseSmoothing: 0.24,
));
```

# Migrating to 0.7.0

You need to change your code if it creates a `PlayerState`, which mostly happens in tests. Reading the state the old way still works in 0.7, but the analyzer marks it as deprecated.

## Read the state from its groups

`PlayerState` now has six groups: `playback`, `network`, `file`, `output`, `settings` and `versions`.

| Before | Now |
| :--- | :--- |
| `player.state.position` | `player.state.playback.position` |
| `player.state.buffering` | `player.state.network.buffering` |
| `player.state.metadata` | `player.state.file.metadata` |
| `player.state.audioDevice` | `player.state.output.audioDevice` |
| `player.state.volume` | `player.state.settings.volume` |
| `player.state.mpvVersion` | `player.state.versions.mpvVersion` |

The old fields are gone in 0.8.0. The chapter on 0.8.0 lists every field with its group.

## Create the state from its groups

```dart
PlayerState(volume: 50) // before
PlayerState(settings: PlayerSettings(volume: 50)) // after
```

`copyWith(volume: 50)` works as before.

## What behaves differently

- **The duration uses your hint more often.** When FFmpeg can only guess the duration from the bitrate, the player shows `Media.waveformDurationHint` instead, if you gave one.
- **A track that repeats keeps its waveform.** `stream.waveform` and `stream.loudnessScan` no longer give `null` between one pass and the next.
- **On the web, a pause from outside the page pauses the player.** The browser or a call can cause it. To play on as in 0.6, set `interruptionPolicy: InterruptionPolicy.keepPlaying` in the `MediaSession`.

# Migrating to 0.6.2

Your code keeps building. Read on if your app gives lists or `params` to the effects, or if it runs on the web.

## What behaves differently

- **Empty lists are refused.** `AechoEffect.withTaps`, `ChorusEffect.withVoices` and `CompandEffect.withTransferPoints` throw `ArgumentError`. To turn the effect off, use `enabled: false`.
- **Unknown effect options are refused.** A key of `params` that is not the name of an option throws `ArgumentError`.
- **On the web, the cache is smaller.** It holds 64 MiB ahead and 16 MiB behind, instead of 150 and 50. `setDemuxer` sets other sizes.
- **On the web, a sample rate can be refused.** `setAudioSampleRate` throws `StateError` when the browser does not accept the rate, and the sound goes on at the old one.

# Migrating to 0.6.0

You need to change your code if it uses `RubberbandEffect` or `Hook.load`, or if several Flutter engines of your app use the media session. The package needs Flutter 3.41 or later.

## Replace RubberbandEffect

The bundled libmpv is now LGPL, and Rubber Band is GPL. `RubberbandEffect`, its `Rubberband*` enums and `AudioFilter.rubberband` are gone.

| Before | Now |
| :--- | :--- |
| `RubberbandEffect(pitch: p)` | `player.setPitch(p)` |
| `RubberbandEffect(tempo: t)` | `player.setRate(t)`, or `AtempoEffect(tempo: t)` among the effects |
| `RubberbandEffect(pitch: p, tempo: t)` | `AsetrateEffect` with `AresampleEffect`, which change pitch and speed together, then `AtempoEffect` to correct the speed |
| `formant`, `transients`, `window` and the other options | Nothing equivalent |

If your app saves its effects by name, `AudioFilter.values.byName('rubberband')` now throws `ArgumentError`. Skip that effect, or replace it, when you read a saved list.

## Handle Hook.prefetch

With `setPrefetchPlaylist(true)`, the next track opens while the current one still plays. That early open used to run `Hook.load`, and now has a hook of its own, `Hook.prefetch`. `Hook.load` runs once for each track, when it starts.

- A `switch` over `Hook` needs the new case.
- If you rewrite the URL in `Hook.load`, register `Hook.prefetch` as well. There the property to write is `prefetch-open-filename` instead of `stream-open-filename`.

If you use `setSourceResolver`, there is nothing to change.

## Use the media session from one engine

The first Flutter engine that calls `setMediaSession` keeps the session until it turns it off or closes. In any other engine, such as a second screen in a native app, the call throws a `StateError`. Since 0.8.0 it is a `MediaSessionException`.

## Keep the reconnect options

This concerns you only if you set `stream-lavf-o` with `setRawProperty`. The options that make the player reconnect are now in that property, and writing it removes them. Add yours instead:

```dart
await player.sendRawCommand(
  ['change-list', 'stream-lavf-o', 'add', 'timeout=5000000'],
);
```

For a single track, use `Media.streamLavfOptions`.

## What behaves differently

- **Problems inside the package have their own stream.** They arrive on `stream.internalLog` instead of `stream.log` and `stream.error`.
- **`endFile` describes the track that ended.** Read the track, position and duration from the event, because the state may already be on the next one.

# Migrating to 0.5.2

Most apps change nothing. Read on if your app relied on calls that failed in silence, saves resume points together with effects, or plays on Android after its activity closes.

## Handle the calls that now throw

| Call | What it throws |
| :--- | :--- |
| `setSystemVolume` outside 0 to 100 | `RangeError` |
| `addAudioTrack` and `removeAudioTrack`, when mpv refuses | `MpvCommandException` |
| An effect value that FFmpeg cannot use safely | `ArgumentError` |
| `setMediaSession` outside the root isolate | `StateError`, and `MediaSessionException` since 0.8.0 |

`openAll` now fails as a whole. If mpv refuses one track, the ones already added are removed.

## What behaves differently

- **On Android, players stop when their Flutter engine is destroyed.** To play on after the activity closes, keep the engine alive.
- **A-B loop points belong to one track.** They go back to `null` when it ends, so set them again on the next.
- **Resume points no longer hold the effects.** Save the effects yourself and set them when the app starts.
- **`audioDriver` starts as `''`** instead of `'auto'`. Both mean the automatic choice.
- **A missing audio device is reported.** The player still goes on in silence, and now sends a `LogError` on `stream.error`.

If your tests have a class that implements `PlayerApi`, add `insert` and the `keepCurrent` parameter of `clearPlaylist`.

# Migrating to 0.5.0

Most apps have something to change here. Start with the effects if you use them, then go through the renames and the exceptions. The analyzer points out most of it. Building for iOS needs Flutter 3.47.4 or later, and the other platforms Flutter 3.38.

## Turn AudioEffects into a list

The `AudioEffects` bundle had one field for each effect, in a fixed order. Effects are now a list, applied in the order you write them, and the same effect can appear twice.

```dart
// before
await player.setAudioEffects(const AudioEffects(
  bass: BassSettings(enabled: true, g: 3),
  acompressor: AcompressorSettings(enabled: true, threshold: 0.1),
));

// after
await player.setAudioEffects(const [
  BassEffect(gain: 3),
  AcompressorEffect(threshold: 0.1),
]);
```

To change one effect, for example from a slider, map the list:

```dart
// before
await player.updateAudioEffects(
  (e) => e.updateBass((b) => b.copyWith(g: gain)),
);

// after
await player.updateAudioEffects((effects) => [
  for (final e in effects) e is BassEffect ? e.copyWith(gain: gain) : e,
]);
```

The names changed too:

| Before | Now |
| :--- | :--- |
| `EqualizerSettings`, `AcompressorSettings` and the others | `EqualizerEffect`, `AcompressorEffect` and so on |
| `level_in`, `balance_in`, `start_periods` | `levelIn`, `balanceIn`, `startPeriods` |
| `lr_to_ms`, `LUFS` and other enum values | `lrToMs`, `lufs` |
| `LoudnormSettings(I: -16, TP: -1, LRA: 11)` | `LoudnormEffect(i: -16, tp: -1, lra: 11)` |
| Short names of an option that has two, such as `f`, `g`, `w`, `t` | The long name: `frequency`, `gain`, `width`, `widthType` |
| `enabled: true` on every effect | Not needed, `enabled` is `true` by default |
| `AudioEffects(custom: ['lavfi-...'])` | `RawAudioEffect('lavfi-...')` anywhere in the list |
| `setAudioEffects(const AudioEffects())` | `setAudioEffects(const [])` |
| `state.audioEffects.bass` | `state.audioEffects.whereType<BassEffect>()`, and `state.settings.audioEffects` since 0.7.0 |
| `AudioEffect.equalizer`, the name of a filter | `AudioFilter.equalizer` |
| `AudioEffectsX.active` | Gone: every effect in the list has `filter` and `enabled` |
| `AfCommand` | Gone |

`stream.tap` takes an `AudioFilter`, and an `instance` when the same effect is in the list more than once:

```dart
player.stream.tap(AudioFilter.equalizer, instance: 1, side: TapSide.post);
```

`stream.loudnessMeter` needs `Ebur128Effect(metadata: true)` in the list.

## Rename types and streams

| Before | Now |
| :--- | :--- |
| `MpvPlayerError` | `PlayerError` |
| `MpvEndFileError`, `MpvEndFileErrorX` | `EndFileError`, `EndFileErrorX` |
| `MpvLogError` | `LogError` |
| `MpvPrefetchState` | `PrefetchState` |
| `player.stream.loudness` | `player.stream.loudnessScan` |
| `player.spectrumSettings` | `player.state.spectrum`, and `player.state.settings.spectrum` since 0.7.0 |

`setSpectrum`, `updateSpectrum` and `setLogLevel` return `void`, so remove the `await`.

## Catch PlayerException

Every call that fails while it runs now throws a `PlayerException`, which has these kinds:

| Before | Now |
| :--- | :--- |
| `MpvException` | `MpvCommandException` |
| `StateError` on a disposed player | `PlayerDisposedException` |
| `StateError` or `MpvLibraryException` when libmpv does not start | `PlayerInitException` |
| `StateError` for a `content://` that cannot be read | `SourceException` |
| No error for a missing `asset://` | `SourceException` |

Some calls that failed in silence now throw:

- `jump()`, `remove()`, `move()` and `replace()` throw `RangeError` for an index that does not exist.
- `setVolume()` throws `RangeError` for a negative value, and `setRate()` and `setPitch()` outside 0.01 to 100.
- `stop()`, `setShuffle()`, `reloadAudio()`, `rescanExternalFiles()`, `writeResumeConfig()` and `setAudioEffects()` throw `MpvCommandException` when mpv refuses.
- `sendRawCommand()` throws `ArgumentError` for commands that change `af` or `pause`. Use `play()`, `pause()` and `setAudioEffects()`.

`next()`, `previous()`, `nextPlaylist()` and `previousPlaylist()` return `false` when there is no track to go to.

## Check the streams you wait on

State streams now give the current value first, then the changes. You can drop `initialData` from a `StreamBuilder`, but code that waits for the next change needs one more step:

```dart
await player.stream.duration.first; // before
await player.stream.duration.skip(1).first; // after
```

Streams of events, such as `error`, `log`, `endFile` and `fft`, work as before.

## Check your build

A build hook now downloads libmpv, so the first build for each target needs the network. Three cases need your attention:

- **Scripts that look for libmpv.** The file is now `libmpv_audio_kit.so`, `mpv_audio_kit.dll` or `libmpv_audio_kit.framework`.
- **Linux apps that used the libmpv of the system.** The package no longer looks for it.
- **32-bit x86.** There is no libmpv for those Android emulators or for 32-bit Linux, and the build stops.

## What behaves differently

- **The state is emptied between tracks.** After a stop, and while the next track loads, `duration` is zero and `metadata` is empty. A progress bar that divides by the duration has to allow for that.
- **`systemVolume` and `systemMute` can be `null`**, while no audio output is open.
