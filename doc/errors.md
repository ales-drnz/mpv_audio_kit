Things go wrong in two ways. A call can throw, as in any Dart code. And a track can fail later, while nobody is waiting for a result, and then the player tells you on a stream. This page shows how to handle both, how to tell whether a track was heard to its end, and where to find the logs.

## When a track cannot play

`open()` does not wait for the track to load, so a wrong URL or a broken file does not make it throw. Listen to `stream.error` once, when you create the player:

```dart
player.stream.error.listen((error) {
  switch (error) {
    case EndFileError():
      showMessage(
        error.isFormatError
            ? 'This file is not audio that can be played'
            : 'This track could not be played',
      );
    case NetworkError():
      break; // trying again, unless error.givenUp
    case LogError(prefix: 'mpv_audio_kit'):
      showMessage('No audio device is available');
    case LogError():
      debugPrint(error.message);
  }
});
```

- **`EndFileError`** means that a track failed and the player has given up on it. If there is a next track, it starts by itself.
- **`NetworkError`** means that an attempt to reach the server failed, or that the player has given up, and then `givenUp` is true. The track usually stays where it is: [Network and cache](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Network%20and%20cache-topic.html) explains what the player does and what to show the user.
- **`LogError`** is an error message from the audio engine. Often the music goes on, so write it to your log and do not show it to the user. The exception is the one in the example, with the prefix `mpv_audio_kit`: no audio device could be opened, as [When there is no sound](#when-there-is-no-sound) explains.

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/errors.svg" width="100%" alt="A table of what happened, its own stream, and where it shows. EndFileError for a file that fails, NetworkError for a failed attempt, LogError for libmpv errors and for no device: all on stream.error. What the package logs stays on internalLog. A refused call throws PlayerException."></picture>

### Saying which track failed

By the time you get the error, the player may already be on the next track. Do not read the title from `player.state`. The `endFile` event arrives right before the error and carries the track it is about:

```dart
Media? lastEnded;

player.stream.endFile.listen((event) => lastEnded = event.media);

player.stream.error.listen((error) {
  if (error is EndFileError) {
    final title = lastEnded?.extras?['title'] ?? lastEnded?.uri;
    showMessage('$title could not be played');
  }
});
```

### Stopping after several failures

When a track fails, the next one starts. If all of them fail, the player goes through the whole playlist. To stop after three in a row, count them, and start again from zero when a track plays:

```dart
var failures = 0;

player.stream.error.listen((error) {
  if (error is EndFileError && ++failures == 3) player.stop();
});

player.stream.playing.listen((playing) {
  if (playing) failures = 0;
});
```

## When there is no sound

If no audio device can be opened, the player does not stop. The position moves on, but nothing is heard. You find out from the `LogError` whose prefix is `mpv_audio_kit`, as in the example above.

Once the user has connected a device, this tries to open the output again:

```dart
await player.reloadAudio();
```

[Output](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Output-topic.html) covers choosing a device and what happens when one is unplugged.

## When a call fails

Every exception that the player throws is a `PlayerException`:

```dart
try {
  await player.open(Media('asset:///assets/intro.mp3'));
} on PlayerException catch (e) {
  switch (e) {
    case SourceException(:final uri):
      showMessage('$uri is missing');
    case PlayerInitException(:final message):
      showMessage('The audio engine did not start: $message');
    case MpvCommandException():
    case MediaSessionException():
      debugPrint('$e');
    case SamplesUnavailableException(:final reason):
      debugPrint('This track cannot be analysed: $reason');
    case PlayerDisposedException():
      break; // the user has left the screen
  }
}
```

You rarely need all of them. This is when each one comes:

| Exception | When |
| :--- | :--- |
| `SourceException` | An asset is missing, or Android does not let the app read a `content://` file |
| `PlayerInitException` | The native library did not start. Every call on that player throws it |
| `MpvCommandException` | The engine refused the call, for example a seek with nothing open |
| `MediaSessionException` | Another player already has the media controls of the system, or yours is not in the main isolate |
| `SamplesUnavailableException` | `player.analysis` cannot read or measure the track, for example the loudness of a live stream |
| `PlayerDisposedException` | You used the player after `dispose()` |

A value outside its range, such as a negative volume, throws a `RangeError`. That is a mistake in the code, so fix it there and do not catch it. `next()` and `previous()` do not throw at the ends of the playlist, they return `false`.

## Knowing how a track ended

If your app counts plays, or marks episodes as heard, you need to know whether a track reached its end. `stream.endFile` sends an event each time one ends, with the reason:

```dart
player.stream.endFile.listen((event) {
  final cut = event.readError == true || (event.skippedSegments ?? 0) > 0;
  if (event.reason == MpvEndFileReason.eof && !cut) {
    markAsPlayed(event.media);
  }
});
```

`eof` alone is not enough. A stream that breaks off can also end with it, so check `readError`. `skippedSegments` does the same for HLS and DASH, where a track arrives in small pieces and some of them can be missing.

A track that its server dropped or refused in the middle is opened again by the player, and this sends an event too, with the reason `stop`. The track goes on after it, and `skippedSegments` counts the pieces missing since the track first started.

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/end.svg" width="100%" alt="Seven ways an entry ends, with endFile.reason and what follows. eof: it played to its end, or was cut with NetworkRecovery.off. stop: the app moved on. error: a 404, or no network, and then it waits. redirect: a playlist file. The last entry sends nothing until it is stopped."></picture>

The last track of the playlist needs its own code. The player keeps it open at its end, so that the user can seek back, and sends no event until something else replaces it. Listen to `completed` for that one:

```dart
player.stream.completed.listen((completed) {
  final network = player.state.network;
  final cut = network.readError == true || (network.skippedSegments ?? 0) > 0;
  if (completed && !cut) {
    markAsPlayed(player.state.playback.playlist.current);
  }
});
```

Do not compare the position with the duration instead. The duration can be an estimate, and a track that was played in full may then seem to end early.

## Logs

When a track fails and you do not know why, the log of the engine usually says it. There are two streams, one for the engine and one for the package:

```dart
player.stream.log.listen((entry) {
  debugPrint('${entry.prefix}: ${entry.text}');
});
player.stream.internalLog.listen((entry) {
  debugPrint('package: ${entry.text}');
});
```

In both, `REDACTED` stands for the user and the password of an address, for the values of its parameters, and for headers such as `Authorization` and `Cookie`, so a log you share does not give away an account. A token that is part of the path of an address stays: check for it before you share a log.

The second stream is quiet. It tells you, for example, that a source resolver threw an error or took too long.

By default the engine reports warnings and errors. Ask for more while you look for a problem:

```dart
player.setLogLevel(LogLevel.debug);
```

To have it from the very start, pass `PlayerConfiguration(logLevel: LogLevel.debug)` when you create the player. In a released app keep at least `LogLevel.error`, because with less than that the errors of the engine no longer reach `stream.error` either.
