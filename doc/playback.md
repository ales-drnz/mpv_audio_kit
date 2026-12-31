This page takes you from opening your first track to a queue that plays without gaps. The first three sections are all that many apps need. The later ones cover chapters, resume points and audio that arrives while it plays.

## Playing a track

Prepare the package once, before the app starts:

```dart
void main() {
  WidgetsFlutterBinding.ensureInitialized();
  MpvAudioKit.ensureInitialized();
  runApp(const MyApp());
}
```

Then create a player and open something:

```dart
final player = Player();

await player.open(Media('https://example.com/song.flac'), play: true);
```

Without `play: true` the track opens paused and waits for `play()`.

Most apps need one player for as long as they run. If yours stops needing it, call `await player.dispose()`.

`open` does not wait for the track to load, so a wrong address does not make it throw. Listen for errors instead:

```dart
player.stream.error.listen((error) {
  if (error is EndFileError) showMessage('This track could not be played');
});
```

The [Errors and logs](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Errors%20and%20logs-topic.html) guide explains the other kinds of error.

### What you can open

| Address | What it plays |
| :--- | :--- |
| `https://`, `http://` | A file or a live stream, including HLS (`.m3u8`) and DASH (`.mpd`), which send the audio in short pieces |
| `file://` | A file on the device, by its full path |
| `asset:///assets/bell.mp3` | A Flutter asset of your app |
| `smb2://nas.local/music/song.flac` | A file on a network share |
| `content://` | On Android, a file from a file picker or the media store |
| `blob:` | In the browser, a file that the user picked. See the [Web](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Web-topic.html) guide |

If the server needs a header, give it to the `Media`:

```dart
await player.open(Media(
  'https://api.example.com/stream/episode-42.mp3',
  httpHeaders: {'Authorization': 'Bearer $token'},
));
```

The header goes with every request for this track and with no other track. That includes a server that the first one redirects to, the servers a playlist names, and a new address that your resolver gives, so do not put a secret in it that those must not see. If your tokens expire, the [Hooks and raw access](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Hooks%20and%20raw%20access-topic.html) guide shows how to get a new one each time a track opens.

## Controls

### Play and pause

The button should follow `playWhenReady`, which is what the user asked for:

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
);
```

There is also `playing`, which tells whether sound is coming out. A button that followed it would flicker at every seek.

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/ready.svg" width="100%" alt="An example over 15 seconds: the sound, the position and five values as traces. playWhenReady is on from open(play: true) to the end. playing is on only while sound comes out: not in the load, the seek to 14 s or the stall of the cache. At the end completed turns on."></picture>

When the last track has finished, `play()` starts it again from the beginning.

### Seeking

```dart
await player.seek(const Duration(minutes: 1, seconds: 30));

// Ten seconds back from here:
await player.seek(const Duration(seconds: -10), relative: true);
```

A normal seek may land slightly away from the position you ask for, because it goes to a point where the file is quick to read. Add `exact: true` when the exact position matters. It takes a little longer.

For a seek bar there is `seekToPercent`:

```dart
StreamBuilder<Duration>(
  stream: player.stream.position,
  builder: (context, snapshot) {
    final playback = player.state.playback;
    return Slider(
      max: 100,
      value: playback.percentPos.clamp(0, 100),
      onChanged: playback.live || playback.duration == Duration.zero
          ? null
          : player.seekToPercent,
    );
  },
);
```

The duration is zero while a track loads. A live stream has no end, and its duration grows as it plays. The slider is disabled in both cases. Seeking with nothing loaded throws an `MpvCommandException`.

### Volume and speed

```dart
await player.setVolume(80);
await player.setMute(true);

await player.setRate(1.5); // faster, with the same pitch
await player.setPitch(0.9); // lower, at the same speed
```

A volume of 100 leaves the sound as it is. Values above that make it louder and can distort it. `setPitchCorrection(false)` makes the pitch follow the speed, as on a tape.

## Playing a queue

```dart
await player.openAll([track1, track2, track3], index: 1, play: true);
```

This opens the three tracks and starts from the second. To move through them:

```dart
await player.next();
await player.previous();
await player.jump(2); // the third track, and it starts playing
```

`next` and `previous` return `false` when there is no track on that side, and then nothing happens.

### Showing the queue

Tags are read from a file only when it plays, so the player does not know the titles of the tracks that follow. Put what your list needs in `extras`, and find it again on each entry:

```dart
final track = Media(
  song.url,
  extras: {'title': song.title, 'artist': song.artist, 'art': song.coverUrl},
);

player.stream.playlist.listen((playlist) {
  final current = playlist.current;
  if (current == null) return; // nothing open yet
  final title = current.extras?['title'];
  print('${playlist.index + 1} of ${playlist.items.length}: $title');
});
```

You can store anything there. The controls on the lock screen also use `title`, `artist`, `album` and `art` when the file has no tags of its own.

### Changing the queue

These calls work while a track plays, and do not interrupt it unless you remove or replace that very track:

```dart
await player.add(track); // at the end
await player.move(5, 0);
await player.remove(3);
await player.replace(2, track);
await player.clearPlaylist(keepCurrent: true); // everything else goes
```

For a "play next" button, insert the track after the current one:

```dart
Future<void> playNext(Media track) async {
  final playlist = player.state.playback.playlist;
  if (playlist.items.isEmpty) {
    await player.open(track, play: true);
  } else {
    await player.insert(playlist.index + 1, track);
  }
}
```

### Stopping

`stop()` closes the track and empties the queue. If the user should be able to press play again later, keep the queue with `stop(keepPlaylist: true)`.

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/stop.svg" width="100%" alt="Two sequences of calls. After stop() there are no entries, play() does nothing and only open() plays again. After stop(keepPlaylist: true) the 3 entries stay: next() moves from entry 2 to 3 in silence and play() starts entry 3 from 0:00."></picture>

### Shuffle and repeat

```dart
await player.setShuffle(true);
await player.setLoop(Loop.playlist);
```

Shuffling mixes the queue itself, so a list on screen that follows `stream.playlist` shows the new order. Turning it off brings the original order back.

`Loop.playlist` repeats the queue and `Loop.file` repeats the current track. You can also repeat a part of a track, for someone who is learning a song or a language:

```dart
await player.setAbLoopA(const Duration(seconds: 30));
await player.setAbLoopB(const Duration(seconds: 45));
await player.setAbLoopCount(3); // null repeats until you turn it off
```

The two points belong to the current track and are gone when it ends. Pass `null` to `setAbLoopA` or `setAbLoopB` to turn the loop off before that.

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/loop.svg" width="100%" alt="Loop.off ends after entry 3 with completed, Loop.file repeats entry 2, Loop.playlist goes from entry 3 to 1. Below, an example A-B loop from 30 s to 45 s with a count of 3: the position jumps back three times, plays the section four times and goes on to 60 s, after 105 s."></picture>

## Playing without gaps

Live albums and mixes run from one track into the next. The player keeps the audio output open between tracks of the same sample rate, so on local files there is no gap and nothing to set.

If your tracks have different sample rates and you want no gap there either, use `setGapless(Gapless.yes)`. Every track is then converted to the format of the first.

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/gapless.svg" width="100%" alt="Three entries: 44.1 kHz 16-bit, 44.1 kHz 24-bit, 96 kHz 24-bit. Gapless.no reopens the output at each one. Gapless.weak, the default, keeps it for the second and reopens it for the new rate of the third. Gapless.yes keeps it for all three and resamples to the first format."></picture>

Over the network, the next track also has to be opened, and that takes time. Ask the player to do it in advance:

```dart
await player.setPrefetchPlaylist(true);
```

It is off by default. Turning it on means that part of the next track is downloaded even if the user then skips it. A track with different headers or options from the current one is not opened in advance. The reference of [setPrefetchPlaylist](https://pub.dev/documentation/mpv_audio_kit/latest/mpv_audio_kit/Player/setPrefetchPlaylist.html) has the other cases.

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/prefetch.svg" width="100%" alt="Two example entries of 4 minutes, read 5 times faster than they play. Entry 1 is read by 48 s, then entry 2 opens and is ready at 96 s. prefetchState goes idle, loading, ready, used, then loading again. A failed open stays failed until the entry starts at 4 minutes and opens again."></picture>

## Audiobooks and podcasts

### Going on from where the user stopped

Save the position with your own data, and open the file from there the next time:

```dart
Future<void> savePosition() async {
  final playback = player.state.playback;
  final episode = playback.playlist.current;
  if (episode == null || playback.position == Duration.zero) return;
  await saved.write(episode.uri, playback.position);
}

await player.open(
  Media(episode.url, start: await saved.read(episode.url)),
  play: true,
);
```

Here `saved` stands for your own storage. Save when the user pauses, when the app goes to the background and every minute or so in between. Forget the position once the episode has finished, or it would open at its end.

The player can also keep a resume point by itself, with the speed, the pitch and the volume as well. Call `writeResumeConfig()` whenever you want to save, and the next `open` of the same address picks it up. The speed, the pitch and the volume it brings back then stay for the next tracks too. On phones, create the player with a `watchLaterDir` that your app can write to. A resume point is deleted once it has been used, and it is never found again if the address contains a token that changes. The reference of [writeResumeConfig](https://pub.dev/documentation/mpv_audio_kit/latest/mpv_audio_kit/Player/writeResumeConfig.html) has the details.

### Chapters

```dart
player.stream.chapters.listen((chapters) {
  for (final chapter in chapters) {
    print('${chapter.time}: ${chapter.title}');
  }
});

await player.setChapter(2); // the third chapter
```

If the chapters come from somewhere else, such as the feed of the podcast, give them to the player with `setChapters` once the file has loaded.

### Playing part of a file

```dart
final preview = Media(
  url,
  start: const Duration(minutes: 1),
  end: const Duration(minutes: 1, seconds: 30),
);
await player.open(preview, play: true);
```

This plays a preview of 30 seconds, and then goes on as if the file had finished. The position and the duration still refer to the whole file.

## Playing audio as it is generated

Some services, such as text to speech, send raw samples (PCM) instead of a file. Open a stream with the format of the samples, and pass them on as they arrive:

```dart
final source = await player.openPcmStream(
  const PcmFormat(sampleRate: 24000, channels: 1),
  play: true,
);

await source.addStream(speech); // a Stream<Uint8List>
await source.close();
```

The samples are 16 bit unless you choose another `encoding`. After `close()`, the player finishes what it has received and the track ends.

The sound starts about 0.2 seconds after the first samples, or half that with `lowLatency: true`. A source plays once and cannot seek. [PcmSource](https://pub.dev/documentation/mpv_audio_kit/latest/mpv_audio_kit/PcmSource-class.html) explains how to queue several and how to limit the memory they use.

## Special cases

### Playlist files

`openPlaylistFile` reads an `.m3u`, `.m3u8`, `.pls` or `.cue` file and makes its entries the queue. Many radio stations are published this way:

```dart
await player.openPlaylistFile(
  Media('https://example.com/stations.m3u'),
  play: true,
);
```

Headers and the other options of the `Media` do not apply here. Entries that start with `smb2://` load only if the list itself is on a network share.

### Long paths on Windows

To open paths of 260 characters or more, the computer needs `LongPathsEnabled` in its registry, and your app must declare its support in `windows/runner/runner.exe.manifest`:

```xml
<longPathAware xmlns="http://schemas.microsoft.com/SMI/2016/WindowsSettings">true</longPathAware>
```

### Background isolates

A player can live in a background isolate. Call `MpvAudioKit.ensureInitialized(hotRestartCleanup: false)` in that isolate first. Assets do not load there, so copy them to a file and open that. For `content://` addresses, call `BackgroundIsolateBinaryMessenger.ensureInitialized` too.
