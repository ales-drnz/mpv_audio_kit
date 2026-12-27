Your interface needs to know what the player is doing: the position for the progress bar, the title for the header, whether something is loading. This page shows how to read those values and follow them, and which ones to use for the usual parts of a player screen.

## Reading a value, or following it

Every value is available in two ways. `player.state` gives you what it is now, and `player.stream` tells you each time it changes:

```dart
// Now, for example when a button is pressed
final volume = player.state.settings.volume;

// Every change
final subscription = player.stream.volume.listen((volume) {
  print('The volume is $volume');
});
```

In a widget, use a `StreamBuilder`. The streams of `player.stream` that describe a state give the current value as soon as you listen, so the widget has something to show from the start:

```dart
StreamBuilder<double>(
  stream: player.stream.volume,
  builder: (context, snapshot) => Text('${snapshot.data?.round() ?? 100}%'),
)
```

Other streams announce something that happens, such as an error or the end of a track. They have no current value, so you only get what happens after you start to listen. Listen to `error` and `endFile` before you open the first track.

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/state.svg" width="100%" alt="stream.volume steps from 100 to 80, 60 and 40. A listener that starts at 80 gets 80 at once, then 60 and 40. Of three errors on stream.error it gets the two that come after listen(). player.state gives the same values in six groups: playback, network, file, output, settings, versions."></picture>

In the state the values are grouped, and in the streams they are not: `state.playback.position` goes with `stream.position`. Most settings follow the same pattern, so `setRate` changes `state.settings.rate` and `stream.rate`.

## The play button

```dart
StreamBuilder<bool>(
  stream: player.stream.playWhenReady,
  builder: (context, snapshot) {
    final on = snapshot.data ?? false;
    return IconButton(
      icon: Icon(on ? Icons.pause : Icons.play_arrow),
      onPressed: on ? player.pause : player.play,
    );
  },
)
```

`playWhenReady` is what the user asked for. It stays `true` while a track loads, during a seek and while the player waits for the network, so the button does not flicker.

There is also `playing`, which is `true` only while sound comes out. It turns `false` for a moment at every seek. Use it for something that should move with the sound, not for the button.

## Loading, playing, finished

If your screen shows one thing at a time, such as a spinner or a "play again" button, listen to `playbackState`. It puts several values together into one:

```dart
player.stream.playbackState.listen((state) {
  switch (state) {
    case MpvPlaybackState.loading:
    case MpvPlaybackState.buffering:
      showSpinner();
    case MpvPlaybackState.completed:
      showPlayAgain();
    case MpvPlaybackState.idle:
      showEmptyPlayer();
    case MpvPlaybackState.playing:
    case MpvPlaybackState.paused:
      showControls();
  }
});
```

`loading` is a track that opens, and `buffering` one that has started and waits for more data. `completed` comes only at the end of the whole playlist, and never while it loops.

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/phase.svg" width="100%" alt="playbackState checks, in order: completed, a wait given up, pausedForCache, buffering, playing, no file loaded. The first true one gives completed, paused, buffering, loading, playing or idle, and otherwise it is paused"></picture>

## The progress bar

```dart
StreamBuilder<Duration>(
  stream: player.stream.position,
  builder: (context, snapshot) {
    final position = snapshot.data ?? Duration.zero;
    final duration = player.state.playback.duration;
    return LinearProgressIndicator(
      value: duration == Duration.zero
          ? 0
          : (position.inMilliseconds / duration.inMilliseconds).clamp(0.0, 1.0),
    );
  },
)
```

The duration is zero while the track loads, so check for it before you divide.

A radio has no end. `state.playback.live` is then true, and the duration is only how far the player has downloaded. Hide the bar, or show the word "live" in its place. A track that a server converts while it sends it looks like a radio too, unless you give its length as below.

Some files do not say how long they are, and the duration is then worked out from the bitrate. It can be wrong by a lot, so `durationEstimated` tells you when this is the case. If your app knows the real length, for example from a music server, pass it when you open the track:

```dart
await player.open(Media(url, waveformDurationHint: track.duration));
```

The player uses your value in place of the estimate. If the file does state its length, that one wins.

To show how much is already downloaded, see [Network and cache](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Network%20and%20cache-topic.html).

## The current track

```dart
player.stream.playlist.listen((playlist) {
  final media = playlist.current;
  if (media == null) return; // nothing open yet
  showTitle(media.extras?['title'] as String? ?? '');
});
```

`current` is the `Media` that you passed to the player, with the `extras` you gave it. If you gave it no title, follow `stream.mediaTitle` instead. What the file itself says, such as tags and cover, arrives a little later on streams of its own. [Metadata](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Metadata-topic.html) explains how to use them.

## Following the prefetch

With `setPrefetchPlaylist(true)` the player opens the next track before the current one ends. You do not need to follow this, but it helps when you want to check that it works:

```dart
player.stream.prefetchState.listen((state) => print('Next track: ${state.name}'));
```

A track that is prefetched in time goes from `loading` to `ready`, and to `used` when it starts. After `failed`, the player opens the track again when its turn comes. The [Playback](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Playback-topic.html) guide explains when to turn the prefetch on.

## Finding the other values

The reference of [PlayerStream](https://pub.dev/documentation/mpv_audio_kit/latest/mpv_audio_kit/PlayerStream-class.html) lists every stream, and [PlayerState](https://pub.dev/documentation/mpv_audio_kit/latest/mpv_audio_kit/PlayerState-class.html) the groups of the state. A few values that change all the time, such as the spectrum and the waveform, exist only as streams. Those have their own guide, [Visualizer and analysis](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Visualizer%20and%20analysis-topic.html).
