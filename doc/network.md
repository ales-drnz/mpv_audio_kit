Tune the cache, the network settings and the reconnection of streamed sources.

## Cache

```dart
await player.setCache(const CacheSettings(
  mode: Cache.yes,                 // or .auto (default), .no
  secs: Duration(seconds: 30),     // how far ahead of the playhead to cache
  onDisk: true,                    // a file instead of memory
  pause: true,                     // pause when the cache runs dry (default)
  pauseWait: Duration(seconds: 3), // cached time needed to resume, default 1 s
  pauseInitial: true,              // also wait before the start and after a seek
));

// Change one field
await player.setCache(player.state.settings.cache.copyWith(secs: const Duration(seconds: 60)));
```

`pauseInitial` gives network sources a smoother start, and it needs `pause` on.

With `onDisk`, create the player with `PlayerConfiguration(demuxerCacheDir: ...)` and a writable folder. The default location is often not writable on mobile.

`onDisk` moves the cache out of memory, and it is not a persistent cache. mpv creates a new file with a random name each time it opens a source, and never reads an earlier one. By default it deletes the file as soon as it creates it. A file played again is downloaded again. To keep a file, see Offline listening below.

### Demuxer buffer

The demuxer reads the container and buffers its packets. `setDemuxer` sets how much it keeps.

```dart
await player.setDemuxer(const DemuxerSettings(
  maxBytes: 50 * 1024 * 1024,      // ahead of the playhead, default 150 MiB, 64 MiB on phones, TVs and the web
  maxBackBytes: 20 * 1024 * 1024,  // behind the playhead, default 50 MiB, 16 MiB on phones, TVs and the web
  readahead: Duration(seconds: 5), // default 1 s
));
```

<img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/diagrams/demuxer_cache.png" width="100%" alt="The demuxer cache around the playhead: maxBackBytes behind it, maxBytes and CacheSettings.secs ahead of it">

`maxBytes` bounds the cache in practice, because the default `CacheSettings.secs` is 1000 hours.

On Android, iOS, tvOS, HarmonyOS, Tizen and webOS a player starts at 64 MiB ahead and 16 MiB behind. An Android app playing a long network file in the background holds about 176 MB with them, and about 326 MB with the 150 and 50 MiB of the desktop, where the system stops it sooner.

## Offline listening

Download the file with the app's HTTP client and open it as a local file. Write to a temporary name and rename it at the end, so a cut download never plays as a whole file.

```dart
Future<Media> download(Uri url, File target) async {
  final part = File('${target.path}.part');
  final client = HttpClient();
  try {
    final request = await client.getUrl(url);
    request.headers.set('Authorization', 'Bearer my_token');
    final response = await request.close();
    if (response.statusCode != HttpStatus.ok) {
      throw HttpException('HTTP ${response.statusCode}', uri: url);
    }
    await response.pipe(part.openWrite());
    await part.rename(target.path);
  } finally {
    client.close();
  }
  return Media(Uri.file(target.path).toString());
}

await player.open(await download(url, File('${dir.path}/episode-42.mp3')));
```

The app decides where the files go, when they expire and how much space they take. The example uses `dart:io`, so it does not run on the web. There a downloaded `Blob` plays with `Media.fromBlob` while the page stays open.

## Live streams

For live radio, turn off the cache, the cache pause and the back buffer:

```dart
await player.open(Media('https://stream.radio.example.com/live.mp3'));
await player.setCache(const CacheSettings(mode: Cache.no, pause: false));
await player.setDemuxer(player.state.settings.demuxer.copyWith(maxBackBytes: 0));
```

Set seeking and the HLS variant in the configuration:

```dart
final player = Player(
  configuration: const PlayerConfiguration(
    forceSeekable: true,        // seek within the cache on a stream marked unseekable
    hlsBitrate: HlsBitrate.min, // the lowest variant, to save data (default .max)
  ),
);

await player.setHlsBitrate(HlsBitrate.max); // from the next load
```

### Throttling servers

Some servers slow a single open-ended request to a crawl. Playback starts, then stalls after a seek once the buffer runs out. `httpChunkSize` splits the download into bounded range requests:

```dart
await player.open(Media(url, httpChunkSize: 8 * 1024 * 1024)); // 8 MiB, positive
```

It applies to that entry only. Leave it `null` for servers that do not throttle, such as a music server of your own, because one request buffers fastest there.

## Connection settings

```dart
await player.setNetworkTimeout(const Duration(seconds: 10)); // default 15 s

await player.setTlsVerify(false);                    // on by default
await player.setTlsCaFile('/path/to/company-ca.pem'); // replaces the built-in roots, '' for them
await player.setTlsExtraCaFile('/path/to/nas.pem');   // trusted on top of the roots, '' for none

await player.setHttpProxy('http://proxy.example:8080'); // '' clears it
await player.setCookies(true);                          // off by default
```

- The default is 15 s, in place of mpv's 60: a read that hangs, as when the phone moves from Wi-Fi to mobile data, fails in time for the recovery.
- `Duration.zero` uses FFmpeg's default timeout for each protocol. For `smb2://` it gives the connection 30 s and no limit on the reads.
- The longest timeout is about 36 minutes, and a longer one is capped there.
<img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/diagrams/tls_trust.png" width="100%" alt="Which servers open with each TLS setting: the built-in roots, setTlsExtraCaFile, setTlsCaFile and verification off">

- TLS verification is on by default, as in mpv and FFmpeg. A server with a self-signed certificate or a private CA fails to open. `setTlsExtraCaFile` with its certificate, or its CA, trusts it on top of the roots, and every other server is verified as before. The host name in the URL still has to match the certificate.
- `setTlsCaFile` replaces the roots instead: only the servers its file vouches for open. `PlayerConfiguration(tlsVerify: false)` turns verification off.
- The waveform and the loudness scan follow the same settings. The covers of the media session always verify, against the system roots plus both files.
- The built-in roots are those built into libmpv. A file set with `setTlsCaFile` replaces them.
- The proxy and cookies take effect from the next load. `https://` sources go through the proxy with `CONNECT`.

## Monitoring

```dart
// The buffered parts of a seek bar
player.stream.demuxerCacheState.listen((cache) {
  for (final r in cache.seekableRanges) print('buffered ${r.start} to ${r.end}');
});

// A network stall
player.stream.pausedForCache.listen((waiting) {
  if (waiting) showBufferingIndicator();
});
```

`demuxerCacheState` also gives the download rate and the `eofCached`, `bofCached` and `underrun` flags. It is empty for local files. `stream.demuxerViaNetwork` tells whether the current file comes over the network.

## Dropped connections

FFmpeg first retries an HTTP download cut short:

- A cut download resumes where it stopped, after 0, 1, 3 and 7 s, on a server that accepts range requests. Files and HLS segments both resume.
- An HLS segment that fails to open gets four more tries. One the server does not have (a 404) is then skipped. One lost to the network keeps the entry waiting, and so does a DASH fragment.

Protocols other than HTTP, such as `smb2://`, do not retry there.

## Waiting for the network

When those retries fail, or a connection fails to open, the player keeps the entry (`NetworkRecovery`, on by default):

- A connection that drops in the middle of an entry: it plays on from the cache, then holds where the reading stopped.
- A host that does not answer, a name that does not resolve, a refused connection, a certificate the system refuses: the entry stays the current one, and nothing opens the next.
- A server that refuses the open (an HTTP 401, 403, 429 or 5xx): the entry gets three attempts, about 7 seconds, and then the next one plays. When that one is refused too, or none comes after it, the player waits.
- A `SourceResolver` that throws because its server does not answer, or that gives nothing by its timeout: the entry waits, and the resolver runs again at the next attempt.

The player tries the entry again after 1, 2, 4 and then every 5 seconds, from the point it stopped, with any protocol. It gives up after 5 minutes and pauses, on the entry. The time counts from where the playback stopped: while the cache plays, it tries on and pauses nothing. Meanwhile:

- `state.playback.playWhenReady` stays `true` and `state.network.buffering` is `true`.
- `state.network.wait` (`player.stream.networkWait`) tells the phase (`reading` while the cache still plays, `waiting`, `givenUp`), the attempts and when the next one is due.
- Each attempt that fails is a `NetworkError` on `player.stream.error`, with its cause, and so is the give-up. The first error is not reported.
- An app back in the foreground tries the entry that waits at once, unless it is paused or the server asked for a wait. An app that slept (in the background, or a phone in Doze) tries once when it wakes, also past `giveUpAfter`, and gives up only if that attempt fails. A given up entry waits for `retry()`.
- A pause stops the attempts. `play()` and `retry()` try at once, with a new budget. After the give-up `retry()` also plays again, unless the user paused since. A `seek()` or `seekToPercent()` of an entry that stopped while it played reads it again from the target. A seek of an entry that failed to open opens it at once from the target, also paused or after the give-up. A paused player stays paused. A stop, an open, a jump, `next()` or `previous()` ends the wait, also a jump to the entry that waits. `replace()` of an entry that failed to open loads the new one in its place, playing if the player was; `remove()` of it stops the player.
- Each attempt to open runs the `SourceResolver` and the load hooks again. Keep the result of a request that costs the server.
- Paused, the wait ends as soon as the entry reads again. Playing, it ends once the playback passes where the entry stopped.
- A server that answers a resume with 401 or 403 (a signed URL that expired) makes the entry open again from its URL, through the `SourceResolver` when one is set, and the playback goes on from where it stopped.
- A server that asks for a wait with `Retry-After` (a 503 or a 429) gets it, at the open and in the middle of a track: the next attempt comes no sooner. A wait longer than what is left of `giveUpAfter` gives up when that time ends. On the web the player does not see the header.
- A file or a transcode whose size the server hides goes on after a cut too, when the server takes ranges.

<img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/diagrams/network_wait.png" width="100%" alt="Waiting for the network: the phase goes from reading to waiting, each failed attempt is a NetworkError, and the wait ends when an attempt reads, after giveUpAfter, when retry() tries again, or when the server refuses the third attempt and the next entry plays">

```dart
await player.setNetworkRecovery(const NetworkRecovery(giveUpAfter: Duration(minutes: 30)));

player.stream.networkWait.listen((wait) {
  if (wait.phase == NetworkWaitPhase.givenUp) showRetryButton(); // calls player.retry()
});
```

An error of the content (a 404, a missing file, a file that is not audio) moves to the next entry, also in the middle of a track. A source that cannot seek and stopped past its first second cannot resume where it stopped, so the player gives up on it at once. One whose length nobody tells, as a live stream, opens again from its start. The player cannot tell a live stream from a transcode sent with no length and no ranges: that one starts over too. `NetworkRecovery.off` ends the entry on any error, as up to 0.8: FFmpeg then tries a connection that fails to open four more times, for 11 s, and an entry cut in the middle ends after about 55 s.

On the web a request the browser blocks (CORS) waits as `blocked`. Under `Cross-Origin-Embedder-Policy: require-corp` the browser hides the cause, and such a block looks like a network error: serve the page with `credentialless`, as the [Web](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Web-topic.html) topic recommends.

The retries come from the global `stream-lavf-o` option. Setting it with `setRawProperty` replaces them, so add a key with `change-list` instead. This one allows longer waits between retries, up to 30 s:

```dart
await player.sendRawCommand(['change-list', 'stream-lavf-o', 'add', 'reconnect_delay_max=30']);

// Let FFmpeg retry a connection that fails to open too, for one entry
Media(url, streamLavfOptions: {'reconnect_on_network_error': '1'});
```

`Media.streamLavfOptions` wins over the global value. A live stream cut by the network opens again from its start. One the server closes cleanly, with no length, ends as a finished file. `reconnect_streamed` makes FFmpeg open it again in both cases:

```dart
await player.open(Media(
  'https://stream.radio.example.com/live.mp3',
  streamLavfOptions: {'reconnect_streamed': '1'},
));
```

Use it for live streams only. A file from a server without range support would start over after a cut.

With `setPrefetchPlaylist(true)`, the player opens an entry with stream options ahead only when the playing entry has the same ones.

On the web the browser handles TLS, cookies and proxies. See the [Web](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Web-topic.html) topic.
