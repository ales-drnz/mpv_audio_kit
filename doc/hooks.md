Most apps give the player a URL and need nothing else. This page is for the others: when the URL of a track is only known at the last moment, when you want to step in while a track loads, or when you need something of mpv, the engine under the player, that the package has no method for.

## Getting the URL when a track opens

Many servers give out links that expire. If you put them all in the playlist at the start, the last ones no longer work when their turn comes. A source resolver solves this. It is a function that the player calls right before it opens a track, and that returns the URL to use:

```dart
await player.setSourceResolver((request) async {
  final id = request.media.extras?['trackId'] as String?;
  if (id == null) return null; // an ordinary URL, use it as it is
  return api.playbackUrl(id, refresh: request.isRetry);
});

await player.openAll([
  for (final track in album.tracks)
    Media('track://${track.id}', extras: {'trackId': track.id}),
]);
```

The addresses in the playlist can be anything here, because the resolver replaces them. `request.media` is the `Media` you put in the playlist, so `extras` is a good place for what the resolver needs.

If the URL does not open, the player asks once more, with `isRetry` set. The link may have expired in your own cache, so return a fresh one. After that the player treats the track like any other that fails.

`isRetry` is also set when a track stops in the middle because its server refuses the URL or no longer has the stream. The player then opens the track again at the same place, and asks once for a fresh URL.

Your resolver can be called more often than once per track. A track that cannot open is tried again a few times, and each attempt asks. While a track waits in the middle, the player also asks now and then whether it can be had at another address: [Network and cache](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Network%20and%20cache-topic.html) explains when. If a URL costs you a request or money, keep the last one and return it when `isRetry` is false.

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/resolver.svg" width="100%" alt="At on_load mpv holds the open, the resolver has 15 s to answer, and its URL replaces the one of the entry. If the open fails it runs once more with isRetry true. A table tells what follows when it returns null or a file URL, throws, or runs past the timeout."></picture>

Let the resolver throw when it cannot get a URL. The player can then tell a missing network, where it waits, from a server that refuses. For this the error must be a `TimeoutException` or one of the network errors of `dart:io`, such as `SocketException`. The [Network and cache](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Network%20and%20cache-topic.html) guide explains what happens in each case.

If your server needs more than 15 seconds to prepare a track, give it longer:

```dart
await player.setSourceResolver(resolve, timeout: const Duration(seconds: 40));
```

With the prefetch on, the resolver runs for the next track while the current one still plays. It also runs when `player.analysis` reads a track that does not play yet. So two calls can overlap. If your server allows only one at a time, make the second wait for the first. `setSourceResolver(null)` removes the resolver.

## Stepping in while a track loads

A resolver can only change the URL. For anything else there are hooks: points where mpv stops and waits for your code. This one adds a header with a token that is fetched when the track opens:

```dart
player.stream.hook.listen((event) async {
  try {
    if (event.hook == Hook.load) {
      final token = await auth.freshToken();
      await player.setRawProperty(
        'file-local-options/http-header-fields',
        'Authorization: Bearer $token',
      );
    }
  } catch (e) {
    debugPrint('No token: $e');
  } finally {
    await player.continueHook(event.id);
  }
});

await player.registerHook(Hook.load, timeout: const Duration(seconds: 10));
```

Register the hook before you open the first track. If the header is already known when you build the playlist, you do not need a hook: use `Media.httpHeaders`.

mpv does nothing until you call `continueHook`, so keep it in the `finally`. The timeout is there for the day when your code hangs. When it runs out, the package lets mpv go on by itself.

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/hooks.svg" width="100%" alt="The hooks in the order of one entry: beforeStartFile, load, loadFail only when the open failed, preloaded, prefetch while the entry plays, unload, afterEndFile. Below, one stop: mpv stops, the source resolver runs, stream.hook emits, and continueHook lets mpv go on."></picture>

`Hook.prefetch` is different from the others, because the current track is still playing when it runs. What you write to `file-local-options` there would change that track and not the next one. If you use the prefetch together with hooks, read the reference of [Hook](https://pub.dev/documentation/mpv_audio_kit/latest/mpv_audio_kit/Hook.html) first.

## Using mpv directly

mpv has hundreds of properties and commands, and the package has methods for those that an audio app usually needs. You can reach the rest by name. The [mpv manual](https://mpv.io/manual/master/) describes them.

```dart
try {
  // A setting that has no method of its own
  await player.setRawProperty('user-agent', 'MyApp/2.1');

  // A command, with its arguments
  await player.sendRawCommand(['add', 'volume', '5']);
} on MpvCommandException catch (e) {
  debugPrint('mpv refused ${e.name}: ${e.message}');
}
```

Reading works in the same way. `getRawProperty` returns text, and `getRawPropertyNode` returns lists and maps for the properties that have a structure. Both return `null` when mpv has no such value:

```dart
final agent = await player.getRawProperty('user-agent');
final names = await player.getRawPropertyNode('property-list') as List?;
```

If the package has a method for what you want, use that. It checks the value, and `player.state` is already up to date when the call returns.

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/raw.svg" width="100%" alt="A typed setter updates the state as soon as mpv confirms the write, a raw one when mpv reports the change. Writes to af and pause, the af and af-command commands and quit throw ArgumentError before they reach mpv"></picture>

A few properties are closed to raw writes because the player manages them itself. To pause, call `pause()`. To add a filter that has no class of its own, use a `RawAudioEffect` in the [effects chain](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Effects-topic.html).
