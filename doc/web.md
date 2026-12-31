The player runs in the browser with the same API. Before you ship, your server must send two headers with the page, and your app must expect the browser to hold the sound until the user touches the page. This guide covers both, then what the browser changes for files, network and memory.

## Setting up

### Serving the page

libmpv runs on several threads, and a browser allows that only on a page that is isolated from other sites. You ask for it with two headers on every response:

```text
Cross-Origin-Opener-Policy: same-origin
Cross-Origin-Embedder-Policy: require-corp
```

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/headers.svg" width="100%" alt="Cross-Origin-Opener-Policy same-origin, with Cross-Origin-Embedder-Policy credentialless or require-corp. Safari takes only require-corp. unsupportedReason checks the secure context, the isolation, SharedArrayBuffer and AudioWorklet"></picture>

With `require-corp` your app works in every browser, Safari included. The cost is that the browser blocks images and fonts from other sites unless they come with a `Cross-Origin-Resource-Policy` header. If you show covers from a server you do not control and can do without Safari, use `credentialless` instead, which needs Chrome or Edge 96, or Firefox 119.

While you develop, let Flutter send the headers:

```sh
flutter run -d chrome --wasm --cross-origin-isolation
```

Hosts such as Netlify and Cloudflare Pages read them from a file. Create `web/_headers`:

```text
/*
  Cross-Origin-Opener-Policy: same-origin
  Cross-Origin-Embedder-Policy: require-corp
```

GitHub Pages does not let you set headers. A service worker such as coi-serviceworker can add them in the browser, but Flutter's own service worker would take its place. To prevent that, add a `web/flutter_bootstrap.js`:

```js
{{flutter_js}}
{{flutter_build_config}}
_flutter.loader.load();
```

The `web` folder of [mpv_studio](https://github.com/ales-drnz/mpv_studio), the demo app of this package, has the complete setup.

### Checking the browser

An old browser, or a server without the headers, cannot run the player. Check this before you create one:

```dart
final reason = MpvAudioKit.unsupportedReason;
if (reason != null) {
  debugPrint(reason);
  showError('This browser cannot play audio here');
  return;
}

final player = Player();
```

`reason` says what is missing. It is written for you, not for your users. On the other platforms it is always `null`, so the check can stay in shared code.

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/web.svg" width="100%" alt="Player runs on the main thread, libmpv in WebAssembly on sixteen workers made at start, and an AudioWorklet plays blocks of 128 frames on the audio thread. One worker, the net thread, asks the network through fetch"></picture>

## Starting the sound

Browsers keep a page silent until the user clicks, taps or presses a key. If your play button starts the music, that tap is enough and you have nothing to do.

It matters when the app plays by itself, for example when it goes on from the last session. The player is then playing, but nobody hears it and the position does not move. Tell the user what to do:

```dart
StreamBuilder<bool>(
  stream: MpvAudioKit.needsUserGestureStream,
  initialData: MpvAudioKit.needsUserGesture,
  builder: (context, snapshot) => snapshot.data!
      ? const Text('Tap anywhere to start the sound')
      : const SizedBox.shrink(),
);
```

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/gesture.svg" width="100%" alt="The AudioContext starts suspended, with needsUserGesture true, and a click, a tap, a key or play() in that gesture makes it running. With no session the sound goes from the AudioWorklet to the destination, with a session through a MediaStream to an audio element."></picture>

## Playing files from the user's computer

A page cannot open a path on the disk. The user has to pick the file, and you hand it to `Media.fromBlob`. This example uses `package:web`:

```dart
void pickFiles() {
  final input = web.HTMLInputElement()
    ..type = 'file'
    ..accept = 'audio/*'
    ..multiple = true;

  input.onchange = (web.Event _) {
    final files = input.files;
    if (files == null) return;
    player.openAll([
      for (var i = 0; i < files.length; i++) Media.fromBlob(files.item(i)!),
    ], play: true);
  }.toJS;

  input.click();
}
```

Files dropped on the page work in the same way. The file stays on the disk and is read as it plays, so its size does not matter. This is also the way to play from a network share, since `smb2://` does not work in a browser: if the share is mounted in the system, the user can pick files from it.

## Playing from a server

The browser makes the requests, so its rules apply. The one you are most likely to meet is CORS: a server on another address must say that your page may read its files. That goes for its error replies too: without `Access-Control-Allow-Origin` on a 403 or a 404, the browser hides them and the player only sees a failed request. If a track plays on your phone but not in the browser, look there first.

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/webnet.svg" width="100%" alt="Servers on another origin need Access-Control-Allow-Origin, and Content-Range exposed to seek. An https page opens http only on localhost. Forbidden headers are dropped. smb2, file and content do not open, Media.fromBlob does"></picture>

If you cannot change the server, put a proxy on your own site and open the tracks through it. A home server without `https` is a problem of its own, because a page served over `https` cannot reach it.

The player's settings for certificates, cookies and proxies do nothing here. The browser uses its own.

Radio stations on another address show no track titles by default. To get them, pass `streamLavfOptions: {'icy_cross_origin': '1'}` to the `Media`. The station must accept the `Icy-MetaData` header from other sites and expose `icy-metaint`.

## Keeping memory low

All the players of a page share one block of memory, with a limit. If it runs out, every player on the page stops. One player with the default settings stays well below the limit on a computer. On an iPhone there is much less room.

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/memory.svg" width="100%" alt="Bars on one axis in MiB. The shared memory starts at 32 MiB and grows to 512 MiB, or 256 MiB on an iPhone or an iPad. The demuxer cache of a player is 64 MiB ahead and 16 behind on the web, 150 and 50 on a desktop"></picture>

The cache takes the largest part. If you keep several players open, or play long files, make it smaller:

```dart
await player.setDemuxer(const DemuxerSettings(
  maxBytes: 32 * 1024 * 1024,
  maxBackBytes: 8 * 1024 * 1024,
));
```

Test on a real iPhone or iPad before you ship. A desktop browser that imitates a phone does not have the same limits.

## What else is different

- **Output device.** There is only one, the output of the page. The user chooses it in the browser or in the system.
- **Sample rate.** `setAudioSampleRate` changes it for every player of the page, and throws a `StateError` if the browser refuses the rate.
- **System volume.** `setSystemVolume` changes the volume of the player's output, not of the computer.
- **Media controls.** The [media session](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Media%20session-topic.html) works through the controls of the browser.
