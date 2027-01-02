Tracks that come over the network are buffered, and when the connection drops the player waits and picks the track up again. Both work without any setup, so you can skip this page until you need something specific: a message for the user while the network is down, a smaller cache, tracks to keep offline, or a server with its own certificate.

## When the connection drops

There is nothing to write for this. If the connection drops during a track, the music goes on from what is already cached. When that runs out, the player stops where it is and keeps trying to reconnect, every five seconds at most. Within a few seconds of the network coming back, the track goes on from the same point.

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/lost.svg" width="100%" alt="An example over 36 s. The connection drops at 0 with 20 s cached. FFmpeg fails at 0, 1, 4 and 11 s, the player at 12, 14, 18, 23 and 28. The sound stops at 20 s, when networkWait goes from reading to waiting, and at 33 s an attempt works and the sound goes on."></picture>

A track that cannot start because there is no network waits in the same way. In both cases the player gives up after five minutes of silence, and pauses on that track.

### Telling the user

`networkWait` tells you where the player stands, so you can show a message and take it away again. Here `showMessage` and `hideMessage` stand for your own widgets:

```dart
player.stream.networkWait.listen((wait) {
  switch (wait.phase) {
    case NetworkWaitPhase.none:
    case NetworkWaitPhase.reading: // the connection is down, but the cache still plays
      hideMessage();
    case NetworkWaitPhase.waiting:
      showMessage(
        wait.cause == NetworkCause.network
            ? 'Waiting for the network'
            : 'The server does not give this track, trying again',
      );
    case NetworkWaitPhase.givenUp:
      showMessage('No connection', onRetry: player.retry);
  }
});
```

`retry()` tries at once, without waiting for the next attempt. Pressing play does the same.

If your play button follows `playWhenReady`, it needs no change. The value stays `true` during the wait, because the user has not asked to stop.

### When the server refuses

Waiting helps when the network is down, but not when the server answers and says no. The player looks at the kind of error to decide:

| What went wrong | What the player does |
| :--- | :--- |
| No network, the server does not answer, or it asks to slow down (429) | Waits, up to five minutes |
| The server refuses to open the track (401, 403, or a web page in place of the audio) or cannot send it now (408, 425, 5xx) | Tries three more times in about seven seconds, then plays the next track |
| The file is missing (404) or is not audio when the track opens | Plays the next track at once |
| The server no longer has the track while it plays | Opens it again where it stopped, then ends it with an error if that fails, and plays the next track if there is one |

After a refusal, if there is no next track, or the server refuses that one too, the player waits as it does without a network. A track that stays refused is then tried less often, at most once a minute.

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/refused.svg" width="100%" alt="network waits on the entry. blocked and server, such as a 403, a 408 or a 5xx, get 3 attempts, 1, 3 and 7 s after the first open, and then the next entry plays. A 404, any other 4xx or a file that is not audio gives way to the next entry at once."></picture>

The last row is about servers that convert a track while they send it. After a long pause many of them throw the converted track away, and then answer 404 to the rest of it. The player asks for the track again and goes on from the same second. If a few pieces of an HLS or DASH stream are missing, the player leaves them out and plays the rest. With more than five in a row it asks for the track again first. With a source resolver it asks for a fresh URL first, which may have them. If the last track of the playlist ends this way, the player stops there as at the end of any last track, and you get the error too. If the server has nothing left of the track, there is no end to stop at: the player is empty, and `play()` asks for the track again.

A 401 or 403 often means that the token in the URL has expired. You can give the player a fresh URL each time a track opens, with a source resolver. A track that stopped in the middle gets one too, so it does not start over.

The player also asks while a track waits for the network or for a busy server, with `isRetry` false, in case the track can now be had at another address: a server at home often has one on the Wi-Fi and another from outside, and some services have several servers. It asks once the first attempts failed, then more and more rarely, at most once a minute. If your resolver gives a URL with another host, port or scheme, its server answers and the old address still fails, the track goes on from there at the same second. A URL that only has another path or token changes nothing. The [Hooks and raw access](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Hooks%20and%20raw%20access-topic.html) guide shows how.

### Changing how long it waits

```dart
await player.setNetworkRecovery(
  const NetworkRecovery(giveUpAfter: Duration(minutes: 30)),
);
```

Pass `null` to wait forever. With the screen off, a phone may stop your app once the sound has stopped. The track then goes on when the user comes back to the app. If your app does not want to wait, pass `Duration.zero`. The player then stays on the track, pauses and sends a `NetworkError` with `givenUp` as soon as the sound stops. A track that its server refuses, or no longer has, is still opened again once from a fresh URL.

With `NetworkRecovery.off` a track that loses its connection ends, and the next one starts. Nothing on this page about waiting or opening again applies then. The engine itself still tries a connection for a few seconds before the track ends.

The wait has a few more rules, such as what a seek or a pause does in the meantime. They are in the reference of [setNetworkRecovery](https://pub.dev/documentation/mpv_audio_kit/latest/mpv_audio_kit/Player/setNetworkRecovery.html).

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/wait.svg" width="100%" alt="Over 6 minutes, with 20 s cached: networkWait is reading while the cache plays, waiting once it is empty, and givenUp after 5 minutes of silence, where playWhenReady turns off. Attempts come every 5 s. A table tells what retry(), pause(), seek() and the others do."></picture>

## Buffering

The player downloads ahead of what you hear, and keeps a little of what has already played so that seeking back is instant. On a computer it holds up to 150 MiB ahead and 50 MiB behind. Phones, TVs and the web start with 64 and 16, because memory is tighter there.

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/cache.svg" width="100%" alt="Bars in MiB: 50 behind the playhead and 150 ahead on Linux, macOS and Windows, 16 and 64 on phones, tablets, TVs and the web. Below, an example of 8 s: 3 s are cached, the cache is empty at 3 s, pausedForCache is true, and at 4.5 s, with pauseWait of 1 s cached, it plays."></picture>

The defaults hold most tracks in full. If your app keeps several players open, or runs on devices with little memory, lower them:

```dart
await player.setDemuxer(const DemuxerSettings(
  maxBytes: 32 * 1024 * 1024,
  maxBackBytes: 8 * 1024 * 1024,
));
```

### Slow connections

When the cache runs empty, playback pauses until one second of audio has arrived. On a slow connection that can turn into many short stops. Ask for more, and fill the cache before the first note too:

```dart
await player.setCache(const CacheSettings(
  pauseWait: Duration(seconds: 5),
  pauseInitial: true,
));
```

Tracks then take a little longer to start.

### Drawing the buffered part of a seek bar

```dart
player.stream.demuxerCacheState.listen((cache) {
  for (final range in cache.seekableRanges) {
    print('buffered from ${range.start} to ${range.end}');
  }
});
```

There can be more than one range, because a seek may leave a gap. The stream has nothing to report for local files, which are not cached.

## Live radio

A live station has no track to go back to, so there is no reason to keep what has already played or to pause while the cache refills:

```dart
await player.setCache(const CacheSettings(mode: Cache.no, pause: false));
await player.setDemuxer(
  player.state.settings.demuxer.copyWith(maxBackBytes: 0),
);

await player.open(Media(
  'https://radio.example.com/live.mp3',
  streamLavfOptions: {'reconnect_streamed': '1'},
));
```

The option on the last lines is for stations that close the connection now and then. Without it, the player thinks that the track has finished. Use it for live streams only, since an ordinary file could start again from the beginning.

`state.playback.live` is true while a station plays, so your app can show it without a seek bar.

`setCache` and `setDemuxer` apply to every track that follows. If your app plays other things too, set them back when the user leaves the radio.

## Listening offline

The cache is not a download. It is thrown away when the track closes, even when it is on disk. To keep a track, download it yourself and open the file:

```dart
Future<File> download(Uri url, File target) async {
  final part = File('${target.path}.part');
  final client = HttpClient();
  try {
    final request = await client.getUrl(url);
    request.headers.set('Authorization', 'Bearer $token');
    final response = await request.close();
    if (response.statusCode != HttpStatus.ok) {
      throw HttpException('HTTP ${response.statusCode}', uri: url);
    }
    await response.pipe(part.openWrite());
    return await part.rename(target.path);
  } finally {
    client.close();
  }
}

final file = await download(url, File('${dir.path}/episode-42.mp3'));
await player.open(Media(file.uri.toString()));
```

The download goes to a temporary name first. If it is cut short, your app never mistakes half a file for a whole one. The example uses `dart:io`, so it does not run in a browser.

## A server with its own certificate

Home servers often have a self-signed certificate, and the player refuses to connect to them as a browser would. Save the certificate as a PEM file and tell the player to trust it:

```dart
await player.setTlsExtraCaFile('/path/to/nas.pem');
```

Do this before you open a track. Every other server is still checked as usual. The certificate must match the host name in the URL.

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/tls.svg" width="100%" alt="By default only servers with a certificate of a known authority open. setTlsExtraCaFile adds your file to the built-in roots. setTlsCaFile uses your file in place of the roots. setTlsVerify(false) opens every server"></picture>

`setTlsVerify(false)` also makes the server work, but it accepts any certificate, including the one of somebody in the middle of the connection. Keep it for tests.

## Other connection settings

```dart
await player.setNetworkTimeout(const Duration(seconds: 10));
await player.setHttpProxy('http://proxy.example.com:8080');
await player.setCookies(true);
```

The timeout is 15 seconds by default. The proxy and the cookies are off, and apply from the next track you open.

Some servers slow down a client that asks for a whole file in one request. The track starts well, then stops after a seek. If you see this, have the player ask for the file in pieces:

```dart
await player.open(Media(url, httpChunkSize: 8 * 1024 * 1024));
```

In the browser, certificates, cookies and proxies are up to the browser. The [Web](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Web-topic.html) guide covers what changes there.
