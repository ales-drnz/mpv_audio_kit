When a track opens, the player reads the tags and the picture stored in the file. This page shows how to put them on screen. The player reads only the file that it plays: for the other tracks of a queue, see [Playback](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Playback-topic.html).

## Title, artist and other tags

If you only need a title, use `mediaTitle`. It falls back to the name of the file when there is no title tag, so there is always something to show. For a stream from a server that name comes from the URL and can contain a token, so show a title of your own there.

```dart
StreamBuilder<String>(
  stream: player.stream.mediaTitle,
  builder: (context, snapshot) => Text(snapshot.data ?? ''),
);
```

All the tags are in `metadata`, a map from names to values. The names are written as they are in the file, so one file has `artist` and another `ARTIST`. Compare them without looking at the case:

```dart
String? tag(Map<String, String> tags, String name) {
  for (final entry in tags.entries) {
    if (entry.key.toLowerCase() == name) return entry.value;
  }
  return null;
}

player.stream.metadata.listen((tags) {
  final artist = tag(tags, 'artist') ?? 'Unknown artist';
  final album = tag(tags, 'album');
  showTrack(artist: artist, album: album);
});
```

The names you will meet most often are `title`, `artist`, `album`, `album_artist`, `date`, `track`, `disc`, `genre`, `comment` and `composer`. Any of them can be missing.

To read the tags once, without following them, use `player.state.file.metadata`.

## Cover art

`coverArt` gives you the picture inside the file, ready for an `Image`:

```dart
StreamBuilder<CoverArt?>(
  stream: player.stream.coverArt,
  builder: (context, snapshot) {
    final art = snapshot.data;
    if (art == null) return const Icon(Icons.music_note, size: 96);
    return Image(image: art.image, fit: BoxFit.cover, gaplessPlayback: true);
  },
);
```

A file without a picture gives `null`, so the cover of the previous track does not stay on screen.

### Saving the picture

```dart
final art = player.state.file.coverArt;
if (art != null && art.extension.isNotEmpty) {
  await File('${dir.path}/cover.${art.extension}').writeAsBytes(art.bytes);
}
```

`bytes` is the picture as it is stored in the file, with nothing converted. `extension` is empty when the player does not recognise the type.

## A cover next to the file

Many music folders keep the cover in a separate image, such as `cover.jpg`. The player can look for it, but does so only if you ask:

```dart
await player.setCoverArtAuto(Cover.exact);
```

With `Cover.exact` it takes images with the usual names, or with the same name as the track. The other values are less strict, and can pick up pictures that are not covers.

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/meta.svg" width="100%" alt="coverArt is null when open() returns, then changes with each file: CoverArt for one with a picture inside, null for one without. Of the images in the folder, setCoverArtAuto loads none with no, song.jpg and cover.jpg with exact, also song live.jpg with fuzzy, every one with all."></picture>

An image found this way does not arrive on `coverArt`. It is listed among the tracks of the file, with its path, and you open it yourself:

```dart
final image = player.state.file.tracks
    .where((track) => track.external && track.albumArt)
    .firstOrNull;

final path = image?.externalFilename;
if (path != null) showCover(FileImage(File(path)));
```

The setting applies from the next track you open. A sensible order is the picture inside the file first, then the one in the folder.
