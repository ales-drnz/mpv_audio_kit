The media session is what puts your player on the lock screen, in the notification shade and in the media controls of a desktop. It also brings the buttons of headsets, keyboards and remotes to the player. On Android it is what lets the music go on when the user leaves the app, so most apps need it.

## Turning it on

```dart
await player.setMediaSession(const MediaSession());
```

This is enough for a normal music app. The system shows the title, the artist and the cover of the current track, and its buttons work on the player. You do not need to update anything when the track changes.

Each call replaces the whole configuration. Set all your options in one `MediaSession`, or change one of them with `copyWith`, as the examples further down do.

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/session.svg" width="100%" alt="setMediaSession sends metadata and playback to the session of each system: MPNowPlayingInfoCenter, Media3, SystemMediaTransportControls, MPRIS, navigator.mediaSession, AVSession. A command such as play, next or seekTo is applied to the player, then emitted on mediaSessionCommands."></picture>

Tizen and webOS have no such controls. The call is harmless there, so you do not need to check the platform first.

An app has one session, and one player owns it. If you use several players, take the session from the first before you give it to the second:

```dart
await oldPlayer.setMediaSession(null);
await newPlayer.setMediaSession(const MediaSession());
```

Without the first line, the second one throws a `MediaSessionException`. Disposing the old player frees the session too. The player must live in the main isolate, the one that runs your UI.

## Playing in the background

On Android, the session starts a foreground service, which tells the system that the app is still in use. The package declares everything the service needs.

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/service.svg" width="100%" alt="A chart in minutes from pause(). The foreground service of type mediaPlayback keeps the app alive for 10 minutes after the pause, then Android may stop it. A call under pauseAndResume does not count as a pause. If Android refuses the service in the background, the player pauses."></picture>

The service protects the app, but not the activity. If the user presses Back on the first screen or swipes the app away, Flutter normally shuts down and the player stops with it. To keep playing even then, your app has to keep its Flutter engine alive, for example cached or run by a service.

iOS and HarmonyOS need an entry in your app's configuration before they allow background playback. The [Platforms](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Platforms-topic.html) guide has the one for iOS, and the [HarmonyOS](https://pub.dev/documentation/mpv_audio_kit/latest/topics/HarmonyOS-topic.html) guide the other.

## Choosing what is shown

The texts come from the tags of the file. Streams from a server often have none, and the system would then show a title made from the URL. Give each track its own details when you open it:

```dart
await player.openAll([
  for (final track in album.tracks)
    Media(
      track.streamUrl,
      extras: {
        'title': track.title,
        'artist': track.artist,
        'album': album.title,
        'art': album.coverUrl,
      },
    ),
]);
```

The session uses these values where the file has no tag of its own.

To replace what the file says, set the text on the session itself:

```dart
final session = player.state.settings.mediaSession ?? const MediaSession();
await player.setMediaSession(session.copyWith(title: 'Live from Studio 2'));
```

This text stays for every track that follows, until you change it. Pass `null` to go back to the title of the file, or an empty string to show nothing.

### The cover

By default the session shows the picture inside the file, or the `art` of the track when there is none. You can choose another:

```dart
await player.setMediaSession(
  session.copyWith(artwork: MediaSessionArtwork.uri(Uri.parse(coverUrl))),
);
```

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/artwork.svg" width="100%" alt="The four values of MediaSessionArtwork. embedded, the default, takes the cover inside the file and falls back to the art extra of the entry. custom sends bytes, uri and the art extra are downloaded in Dart, and on the web the browser gets the URL until that succeeds, none shows no cover"></picture>

The address can also be a file on the device or an asset of your app, written `asset:///assets/cover.png` with three slashes. If the server wants a header before it sends the image, download it yourself and pass the bytes with `MediaSessionArtwork.custom`. The [MediaSessionArtwork.uri](https://pub.dev/documentation/mpv_audio_kit/latest/mpv_audio_kit/MediaSessionArtwork/MediaSessionArtwork.uri.html) reference lists the kinds of address that each platform accepts.

## Choosing the buttons

`actions` is the set of buttons you offer. By default these are play, pause, next, previous and the seek bar. A podcast app may want to add skips of a fixed length:

```dart
await player.setMediaSession(session.copyWith(
  actions: {
    MediaAction.playPause,
    MediaAction.seek,
    MediaAction.rewind,
    MediaAction.fastForward,
  },
  rewindInterval: const Duration(seconds: 10),
  fastForwardInterval: const Duration(seconds: 30),
));
```

Both intervals are 15 seconds unless you set them.

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/actions.svg" width="100%" alt="A table of the thirteen values of MediaAction on Apple, Android, Windows, Linux, web and HarmonyOS. Windows has no like, Linux no fastForward and rewind, the web only the basic six, stop, fastForward and rewind. By default: play, pause, playPause, next, previous and seek."></picture>

The system has the last word on what it draws. GNOME, for example, shows only previous, play and next, whatever you offer. Offering a button that does not appear does no harm.

### Reacting to a button

The player carries out the commands by itself. Listen to them when your app has something to add, such as a favourite button, which only you know how to handle:

```dart
player.stream.mediaSessionCommands.listen((command) async {
  if (command case MediaSessionCommandLike()) {
    final isFavorite = !currentTrack.isFavorite;
    await library.setFavorite(currentTrack, isFavorite);

    final session = player.state.settings.mediaSession;
    if (session == null) return;
    await player.setMediaSession(session.copyWith(isFavorite: isFavorite));
  }
});
```

The button appears once `MediaAction.like` is in the set, and `isFavorite` decides whether it is filled.

### Next and previous with your own queue

If the player holds the whole playlist, next and previous move through it. If your app keeps the queue and opens one track at a time, the player has nowhere to go, so it only passes the command on:

```dart
player.stream.mediaSessionCommands.listen((command) {
  switch (command) {
    case MediaSessionCommandNext():
      myQueue.next();
    case MediaSessionCommandPrevious():
      myQueue.previous();
    case _:
      break; // the player has done it
  }
});
```

Set `autoApplyPlaylistNavigation: false` to handle the two buttons yourself even when there is a playlist. An audiobook app can use them to skip 30 seconds instead of changing chapter.

## Phone calls and other apps

When a call comes in, the player pauses, and it plays again when the call ends. This works on Android, iOS and the web, and only while the session is on. If your app should wait for the user instead, change the policy:

```dart
await player.setMediaSession(
  session.copyWith(interruptionPolicy: InterruptionPolicy.pauseOnly),
);
```

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/interrupt.svg" width="100%" alt="The sound over time in a call. pauseAndResume, the default, pauses and plays again when it ends; pauseOnly stays paused; keepPlaying plays through. When another app speaks for a moment, Android 8 and later lower the volume under any policy."></picture>

The third choice, `keepPlaying`, is for apps that should never stop by themselves, such as a player for a shop. It is a request, not a guarantee.

What happens also depends on who interrupts. When the user starts music in another app on Android, for example, yours pauses and does not come back.

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/causes.svg" width="100%" alt="Six causes under three policies. A call, an iOS interruption or a paused audio element: pauseAndResume pauses and plays again, pauseOnly pauses, keepPlaying plays on. Another player on Android pauses the first two. Unplugged headphones pause all three. A request to duck pauses none."></picture>

### Playing along with other apps

Normally your music takes the place of whatever another app is playing. That happens when it starts to play, not when you open a track. On iOS a track with more than two channels does it as soon as you open it. For background sounds, such as rain or white noise, you may want both to be heard:

```dart
await player.setMediaSession(session.copyWith(mixWithOthers: true));
```

This works on Android, iOS and tvOS, and it has a price on each. On Android the player no longer notices calls and plays through them. On iOS the controls disappear from the lock screen, because the system does not show them for an app that mixes.

## Your app's name on Windows and Linux

Phones and Macs take the name from the app itself. On Windows and Linux you can set the one the controls show:

```dart
await player.setMediaSession(session.copyWith(
  appName: 'My Player',
  desktopEntry: 'com.example.myapp',
));
```

`desktopEntry` is for Linux only. It is the name of your `.desktop` file without the extension, and the desktop uses it to find your icon.

## Android Auto

A car shows lists to choose from, and it asks for them before your app is open. The lists are yours: give them to the package in Kotlin, and it shows them through the same session that plays.

```kotlin
class MyApp : Application() {
    override fun onCreate() {
        super.onCreate()
        MpvMediaLibrary.setSource(MyLibrary(this))
    }
}

class MyLibrary(private val context: Context) : MpvMediaLibrary.Source {
    override fun children(
        parentId: String,
        limit: Int,
        answer: (MpvMediaLibrary.Children) -> Unit,
    ) {
        // MpvMediaLibrary.ROOT is the first list, the tabs of the car.
    }

    override fun play(
        request: MpvMediaLibrary.Request,
        answer: (MpvMediaLibrary.Play) -> Unit,
    ) {
        // Tell Dart to open it and play.
    }
}
```

The car can start your app with no activity, so the source starts a Flutter engine itself when there is none, and asks Dart over a channel of yours. `play` also gets what the user said, as a `Request.Search`. Until the music starts, the session shows the chosen item as loading. When a list changes, call `MpvMediaLibrary.notifyChildrenChanged` with its id.

A car reads covers only from your app, at a `content://` or `android.resource://` address. `onClient` tells you which app is about to read, so that a provider that is not exported can grant it the covers.

Then say in your `AndroidManifest.xml` that the service can be browsed, and that the app is for a car:

```xml
<application android:name=".MyApp">
    <meta-data
        android:name="com.google.android.gms.car.application"
        android:resource="@xml/automotive_app_desc" />
    <service
        android:name="com.alesdrnz.mpv_audio_kit.media_session.MpvMediaSessionService"
        android:exported="true"
        android:foregroundServiceType="mediaPlayback">
        <intent-filter>
            <action android:name="androidx.media3.session.MediaLibraryService" />
            <action android:name="android.media.browse.MediaBrowserService" />
        </intent-filter>
    </service>
</application>
```

`res/xml/automotive_app_desc.xml` holds `<automotiveApp><uses name="media" /></automotiveApp>`. Only the system, a car and your own app can read the lists. Without a source nothing changes for your app.

## Turning it off

```dart
await player.setMediaSession(null);
```

The controls disappear and the player goes on. On Android, remember that the app is then no longer protected in the background. The [MediaSession](https://pub.dev/documentation/mpv_audio_kit/latest/mpv_audio_kit/MediaSession-class.html) reference describes every option.
