<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/banner.svg" width="100%" alt="mpv_audio_kit. Audio engine for Flutter, built on mpv and FFmpeg."></picture>

<p>
<a href="https://pub.dev/packages/mpv_audio_kit"><picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/badge_pub.svg" width="90" alt="pub 0.11.1"></picture></a>
<a href="https://github.com/ales-drnz/libmpv-scripts"><picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/badge_engine.svg" width="118" alt="libmpv 0.42.0"></picture></a>
<a href="https://pub.dev/packages/mpv_audio_kit/license"><picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/badge_license.svg" width="120" alt="BSD-3-Clause"></picture></a>
<a href="https://github.com/ales-drnz/mpv_audio_kit"><picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/badge_stars.svg" width="64" alt="Star"></picture></a>
<a href="https://discord.gg/g2Qf4Mq9MP"><picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/badge_discord.svg" width="86" alt="Discord"></picture></a>
<a href="https://www.patreon.com/cw/ales_drnz"><picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/badge_patreon.svg" width="86" alt="Patreon"></picture></a>
<a href="https://www.buymeacoffee.com/ales.drnz"><picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/badge_coffee.svg" width="136" alt="Buy Me a Coffee"></picture></a>
</p>

An audio player for Flutter apps that play a media library, from a server or from the device. It drives libmpv and FFmpeg through a typed Dart API, on mobile, desktop, TV and the web.

<p><a href="https://ales-drnz.github.io/mpv_studio/"><picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/link_try_it.svg" width="212" alt="Try it in your browser"></picture></a><a href="#documentation"><picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/link_guides.svg" width="114" alt="Guides"></picture></a><a href="https://pub.dev/documentation/mpv_audio_kit/latest/"><picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/link_api.svg" width="160" alt="API reference"></picture></a><a href="https://pub.dev/packages/mpv_audio_kit/changelog"><picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/link_changelog.svg" width="140" alt="Changelog"></picture></a></p>

```sh
flutter pub add mpv_audio_kit
```

```dart
final player = Player();
await player.open(Media('https://example.com/audio.flac'), play: true);
```

Two apps are built on it: MPV Studio for professional work, and Flumael for listening to music.

<a href="https://ales-drnz.github.io/mpv_studio/"><picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/mpv_studio.svg" width="100%" alt="MPV Studio, professional audio tools: effects, meters and the mpv console. Try it in your browser"></picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/mpv_studio.webp" width="100%" alt="MPV Studio playing a track on a desktop and on a phone"></a>

<a href="https://github.com/ales-drnz/flumael"><picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/flumael.svg" width="100%" alt="Flumael, for listening to your music, from your server, NAS or device. View on GitHub"></picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/flumael.webp" width="100%" alt="Flumael playing an album on a desktop and on a phone, in the colour of its cover"></a>

---

## Features

<table>
<tr>
<td width="50%" valign="top">
<h3><picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/icon_1.svg" width="28" align="absmiddle" alt=""></picture> Any source</h3>
<p><picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/feature_1.svg" width="100%" alt="Jellyfin, Plex, Emby, SMB shares, files, assets and HLS streams become a Media, which carries its URI, HTTP headers, start, end and extras. Live PCM is played by a PcmSource"></picture></p>
<p>A <code>Media</code> opens an HTTP, HLS or DASH URL, an SMB share, a file or an asset. A <code>PcmSource</code> plays samples you write.</p>
</td>
<td width="50%" valign="top">
<h3><picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/icon_2.svg" width="28" align="absmiddle" alt=""></picture> URLs resolved at the open</h3>
<p><picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/feature_2.svg" width="100%" alt="Two waveforms on one time line. With setPrefetchPlaylist(true), once entry 1 is read to its end the source resolver gives the URL of entry 2, which then opens and is ready before entry 1 ends, so it plays with no gap. The resolver has 15 seconds, and is asked once more if the open fails"></picture></p>
<p><code>setSourceResolver</code> gives each entry its URL when it opens, or earlier if you turn on the prefetch.</p>
</td>
</tr>
<tr></tr>
<tr>
<td width="50%" valign="top">
<h3><picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/icon_3.svg" width="28" align="absmiddle" alt=""></picture> Waits for the network</h3>
<p><picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/feature_3.svg" width="100%" alt="A chart over 36 seconds. The connection drops at 0. The cache falls from 20 seconds to nothing at 20, and the sound stops there. FFmpeg tries again at 0, 1, 4 and 11 seconds, then the player at 12, 14, 18, 23, 28 and 33, where the open works and the sound goes on. networkWait goes none, reading, waiting. After 5 minutes of silence it is givenUp"></picture></p>
<p>A dropped connection plays the cache, then waits on the same entry and tries again every 5 seconds at most.</p>
</td>
<td width="50%" valign="top">
<h3><picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/icon_4.svg" width="28" align="absmiddle" alt=""></picture> 88 FFmpeg effects</h3>
<p><picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/feature_4.svg" width="100%" alt="The computed response of three EqualizerEffect stages from 20 Hz to 20 kHz, each one thin and their sum thick: plus 6 dB at 100 Hz, minus 5 at 900 Hz, plus 4 at 6 kHz"></picture></p>
<p>Each one is a Dart class with its options. Most gains, frequencies and levels change without rebuilding the filter.</p>
</td>
</tr>
<tr></tr>
<tr>
<td width="50%" valign="top">
<h3><picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/icon_5.svg" width="28" align="absmiddle" alt=""></picture> Spectrum, PCM and loudness</h3>
<p><picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/feature_5.svg" width="100%" alt="Two charts: the 64 bands of stream.fft from 20 Hz to 20 kHz in dB, measured on a test signal, and the waveform of a whole file, peaks with the RMS inside. Below, stream.pcm, and player.analysis with loudness, silences and exact samples"></picture></p>
<p>Streams of FFT bands and raw samples of what plays, and of the waveform and the loudness of the whole file. <code>player.analysis</code> measures a track before it plays.</p>
</td>
<td width="50%" valign="top">
<h3><picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/icon_6.svg" width="28" align="absmiddle" alt=""></picture> System media controls</h3>
<p><picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/feature_6.svg" width="100%" alt="The media notification with cover, title, position and buttons. Metadata goes to Media3, Now Playing, SMTC, MPRIS, mediaSession or AVSession, and the commands come back"></picture></p>
<p><code>setMediaSession</code> sends the metadata and applies the commands of the lock screen, notification and media keys.</p>
</td>
</tr>
</table>

---

## Install

```yaml
dependencies:
  mpv_audio_kit: ^0.11.1
```

Needs Flutter 3.41 or later, and 3.47.4 to build for iOS. The first build downloads libmpv and checks its SHA-256.

| Platform&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp; | Minimum&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp; | Architectures | libmpv |
| :--- | :--- | :--- | :--- |
| <picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/os_android.svg" width="20" align="absmiddle" alt=""></picture>&nbsp;Android<br><picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/os_androidtv.svg" width="20" align="absmiddle" alt=""></picture>&nbsp;Android&nbsp;TV<br><picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/os_wearos.svg" width="20" align="absmiddle" alt=""></picture>&nbsp;Wear&nbsp;OS | 7.0 (SDK 24) | `arm64-v8a` `armeabi-v7a` `x86_64` | 6.4 to 6.9 MB per ABI |
| <picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/os_apple.svg" width="20" align="absmiddle" alt=""></picture>&nbsp;iOS, tvOS | 15.0 | `arm64`<br>Simulator: `arm64` `x86_64` | 6.8 MB |
| <picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/os_apple.svg" width="20" align="absmiddle" alt=""></picture>&nbsp;macOS | 12.0 | `arm64` `x86_64` | 14.0 MB universal |
| <picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/os_windows.svg" width="20" align="absmiddle" alt=""></picture>&nbsp;Windows | 10 | `arm64` `x86_64` | 6.7 to 7.0 MB |
| <picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/os_linux.svg" width="20" align="absmiddle" alt=""></picture>&nbsp;Linux | glibc 2.31 | `aarch64` `x86_64` | 7.6 to 8.1 MB |
| <picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/os_web.svg" width="20" align="absmiddle" alt=""></picture>&nbsp;Web | <picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/os_chrome.svg" width="20" align="absmiddle" alt=""></picture>&nbsp;Chrome&nbsp;92<br><picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/os_firefox.svg" width="20" align="absmiddle" alt=""></picture>&nbsp;Firefox&nbsp;114<br><picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/os_safari.svg" width="20" align="absmiddle" alt=""></picture>&nbsp;Safari&nbsp;15.2 | `wasm32` | 4.3 MB, 2.0 MB zipped |
| <picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/os_tizen.svg" width="20" align="absmiddle" alt=""></picture>&nbsp;Tizen | 6.0 | `armv7l`<br>Emulator: `x86_64` | 5.6 MB |
| <picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/os_webos.svg" width="20" align="absmiddle" alt=""></picture>&nbsp;webOS | 26 | `armv7l` | 5.5 MB |
| <picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/os_harmonyos.svg" width="20" align="absmiddle" alt=""></picture>&nbsp;HarmonyOS | 5.0 (API 12) | `arm64-v8a`<br>Emulator: `x86_64` | 7.4 MB |

---

## Quick start

```dart
MpvAudioKit.ensureInitialized(); // once, in main(), after WidgetsFlutterBinding

final player = Player();
await player.open(Media('https://example.com/audio.flac'), play: true);
player.stream.position.listen(print);

await player.dispose(); // when you are done
```

`player.state` is a snapshot of the current values. `player.stream` has one stream per value, and a new listener gets the current one first.

---

## Working with the player

### <picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/title_queue_music.svg" width="28" align="absmiddle" alt=""></picture> A queue

```dart
await player.openAll([track1, track2, track3]);
await player.insert(player.state.playback.playlist.index + 1, track4); // play next
await player.setPrefetchPlaylist(true); // gapless over the network
```

See [Playback](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Playback-topic.html) for sources, headers, chapters and resume points.

### <picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/title_link.svg" width="28" align="absmiddle" alt=""></picture> URLs that expire

```dart
await player.setSourceResolver((request) async {
  final id = request.media.extras?['trackId'] as String?;
  return id == null ? null : api.streamUrl(id); // null keeps the URL
});
```

The resolver is asked as each entry opens, and once more after a failed open, so the tokens in a long queue never go stale. See [Hooks and raw access](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Hooks%20and%20raw%20access-topic.html).

### <picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/title_equalizer.svg" width="28" align="absmiddle" alt=""></picture> Effects

```dart
await player.setAudioEffects(const [
  EqualizerEffect(frequency: 100, width: 50, widthType: EqualizerWidthType.h, gain: 3),
  LoudnormEffect(i: -16),
]);
```

Each stage is an FFmpeg filter with typed and bounded options. Most gains and frequencies change on the running filter, without a gap. See [Effects](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Effects-topic.html).

### <picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/title_graphic_eq.svg" width="28" align="absmiddle" alt=""></picture> Spectrum and waveform

```dart
player.stream.fft.listen((frame) => paintSpectrum(frame.bands));
player.stream.waveform.listen(paintWaveform);
```

The waveform of the whole file comes from the bytes playback already downloads. Each stream works only while it has a listener.

`player.analysis` reads the exact samples of a track at any zoom, also of HLS and DASH while they play, and measures any entry of the playlist before it plays:

```dart
final next = await player.analysis.analyze(1).last;
print('${next.loudness?.integrated} LUFS, ${next.silences?.length} silences');
```

See [Visualizer and analysis](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Visualizer%20and%20analysis-topic.html).

### <picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/title_lock.svg" width="28" align="absmiddle" alt=""></picture> Lock screen and media keys

```dart
await player.setMediaSession(const MediaSession());
```

On Android this also keeps the app playing in the background, and on HarmonyOS too once the app declares the permission. Tizen and webOS have no media session. See [Media session](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Media%20session-topic.html), and [Android Auto and CarPlay](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Android%20Auto%20and%20CarPlay-topic.html) for the car.

### <picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/title_wifi.svg" width="28" align="absmiddle" alt=""></picture> Network drops

```dart
await player.setNetworkRecovery(
  const NetworkRecovery(giveUpAfter: Duration(minutes: 10)), // 5 by default
);
```

A track that lost the connection plays what is in the cache, then waits and goes on from the same point. Only an error of the content, such as a 404, moves the queue to the next entry at once. See [Network and cache](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Network%20and%20cache-topic.html).

### <picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/title_error.svg" width="28" align="absmiddle" alt=""></picture> Errors

```dart
player.stream.error.listen((error) {
  switch (error) {
    case NetworkError(givenUp: true):
      showRetry(player.retry);
    case NetworkError(:final cause, :final attempt):
      showWaiting(cause, attempt);
    case EndFileError():
      showFailed(error.message);
    case LogError():
      break; // playback can go on
  }
});
```

See [Errors and logs](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Errors%20and%20logs-topic.html).

---

## Platform setup

| Platform&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp; | What the app declares |
| :--- | :--- |
| <picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/os_android.svg" width="20" align="absmiddle" alt=""></picture>&nbsp;Android | `android.permission.INTERNET` in the manifest |
| <picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/os_apple.svg" width="20" align="absmiddle" alt=""></picture>&nbsp;iOS, in the background | `audio` under `UIBackgroundModes` in `Info.plist` |
| <picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/os_apple.svg" width="20" align="absmiddle" alt=""></picture>&nbsp;macOS | `com.apple.security.network.client` in both entitlements files |
| <picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/os_web.svg" width="20" align="absmiddle" alt=""></picture>&nbsp;Web | `Cross-Origin-Opener-Policy: same-origin` and `Cross-Origin-Embedder-Policy: require-corp` on every response ([Web](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Web-topic.html)) |
| <picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/os_linux.svg" width="20" align="absmiddle" alt=""></picture>&nbsp;Linux | ALSA (`libasound2`); PipeWire or PulseAudio are used when installed. In a container `alsa` cannot reach the sound card |
| <picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/os_harmonyos.svg" width="20" align="absmiddle" alt=""></picture>&nbsp;HarmonyOS, in the background | `ohos.permission.KEEP_BACKGROUND_RUNNING` and `"backgroundModes": ["audioPlayback"]` in `module.json5` ([HarmonyOS](https://pub.dev/documentation/mpv_audio_kit/latest/topics/HarmonyOS-topic.html)) |

Each platform has its details in [Platforms](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Platforms-topic.html).

---

## How it works

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/architecture.svg" width="100%" alt="Player calls libmpv through dart:ffi with asynchronous functions, so no call waits. In libmpv the sound goes from the source to the cache, the decoder, the effects, the volume and the audio driver. Waveform, loudness scan and player.analysis read what comes over HTTP from the cache and open local and SMB files again, tap() reads a stage of the effects, fft and pcm read the sound after the volume. Events and replies come back through one event isolate per player. MediaSession talks to the platform plugin, which drives the system controls"></picture>

---

## Limits

- Audio only, and no persistent cache. For offline listening, download the file and open its path.
- One player per process owns the media session.
- No `smb2://` on the web, where the browser fetches the sources.
- Effects, volume and analysis do not apply to a track passed through to a receiver (AC3, DTS).

---

## Documentation

The guides:

- [Playback](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Playback-topic.html): sources, the queue, controls and resume points
- [Effects](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Effects-topic.html): the FFmpeg effects chain, ReplayGain and gapless
- [Output](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Output-topic.html): drivers, devices, formats and exclusive mode
- [Network and cache](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Network%20and%20cache-topic.html): the cache, timeouts, TLS, proxies and waiting for the network
- [Metadata](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Metadata-topic.html): tags and cover art
- [State and streams](https://pub.dev/documentation/mpv_audio_kit/latest/topics/State%20and%20streams-topic.html): reading and following the player
- [Errors and logs](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Errors%20and%20logs-topic.html): typed errors, end of file and logs
- [Hooks and raw access](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Hooks%20and%20raw%20access-topic.html): the source resolver, mpv hooks and raw properties
- [Visualizer and analysis](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Visualizer%20and%20analysis-topic.html): spectrum, PCM, waveform, loudness, silences and exact samples
- [Media session](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Media%20session-topic.html): lock screen, notification and system controls
- [Android Auto and CarPlay](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Android%20Auto%20and%20CarPlay-topic.html): what plays on the car's screen, and your lists in Android Auto
- [Platforms](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Platforms-topic.html): the output, the media session and the features of each platform
- [Web](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Web-topic.html): serving the page, autoplay and the browser's limits
- [Android TV](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Android%20TV-topic.html), [Wear OS](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Wear%20OS-topic.html), [Tizen](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Tizen-topic.html), [webOS](https://pub.dev/documentation/mpv_audio_kit/latest/topics/webOS-topic.html) and [HarmonyOS](https://pub.dev/documentation/mpv_audio_kit/latest/topics/HarmonyOS-topic.html): what each one needs on top

And also:

- [API reference](https://pub.dev/documentation/mpv_audio_kit/latest/): every class and method
- [Example app](https://pub.dev/packages/mpv_audio_kit/example), and the apps [MPV Studio](https://github.com/ales-drnz/mpv_studio) and [Flumael](https://github.com/ales-drnz/flumael)
- [CHANGELOG](https://pub.dev/packages/mpv_audio_kit/changelog) and [MIGRATION](https://github.com/ales-drnz/mpv_audio_kit/blob/main/MIGRATION.md)

---

## The ecosystem

The four packages share one style and work on their own. Together they take a track from a server to the speaker.

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/ecosystem.svg" width="100%" alt="dart_jellyfin and dart_plex give the URLs of the music on a Jellyfin or Plex server, dart_smb2 the files on a NAS or a PC. mpv_audio_kit plays them on phones, computers, TVs, watches and the web"></picture>

---

## Star history

<a href="https://star-history.com/#ales-drnz/mpv_audio_kit&ales-drnz/dart_smb2&ales-drnz/dart_jellyfin&ales-drnz/dart_plex&Date"><picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/stars.svg" width="100%" alt="GitHub stars on 2026-12-27: mpv_audio_kit 50, dart_smb2 10, dart_jellyfin 2, dart_plex 1"></picture></a>

---

## License

BSD-3-Clause. The bundled libmpv is LGPL, version 3 or later, and your app keeps its own license. [LICENSES.md](https://github.com/ales-drnz/mpv_audio_kit/blob/main/LICENSES.md) has what your app should include.

Jellyfin, Plex and Samba are trademarks of their respective owners. mpv_audio_kit is not affiliated with them.

If these packages help you, you can support the work on [Patreon](https://www.patreon.com/cw/ales_drnz) or [Buy Me a Coffee](https://www.buymeacoffee.com/ales.drnz).

<p><a href="https://ales-drnz.com"><picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/foot_author.svg" width="50%" alt="Alessandro Di Ronza"></picture></a><a href="https://claude.com/claude-code"><picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/foot_claude.svg" width="50%" alt="Made with Claude"></picture></a></p>
