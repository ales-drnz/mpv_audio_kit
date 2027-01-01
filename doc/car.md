With the media session on, a car shows what your app plays, and its buttons work on the player. On Android you can also give the car your lists, so that the driver picks an album without touching the phone. The sound still comes from the phone, so there is nothing else to install.

## Showing what plays

```dart
await player.setMediaSession(const MediaSession());
```

The car then shows the title, the artist, the cover and the position. Play, pause, next and previous work as on the lock screen. The [Media session](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Media%20session-topic.html) guide explains how to change the texts, the cover and the buttons.

CarPlay needs nothing else. Android Auto opens only the apps that say they are for a car, so there you also add [the manifest](#the-manifest) and a source of lists, however short.

## Your lists in Android Auto

A car asks for your lists before your app is open. Give them to the package in Kotlin, and it shows them through the same session that plays.

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/car.svg" width="100%" alt="Three screens of Android Auto. The driver opens your app and sees your albums: you give the lists with children(). They pick one or ask by voice: you start the music with play(). Then the car shows the cover, the title and the buttons, and there is nothing to write."></picture>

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

Each `Item` can be opened, played or both, and `grid` shows it as a cover instead of a row. When a list changes, call `MpvMediaLibrary.notifyChildrenChanged` with its id. When someone signs out, `MpvMediaLibrary.setSource(null)` takes the lists away from a car that is connected too, and a new source brings others. The car then asks again for the lists on its screen, so answer an id you do not know with `Children.Failed`.

### Starting without the app

The car can start your app with no activity, so no Flutter engine is running yet. The source starts one itself when there is none, and asks Dart over a channel of yours. Until the music starts, the car shows the chosen item as loading.

`play` also gets what the driver said, as a `Request.Search`, and a `Request.Resume` when they press Play with nothing loaded. If the music cannot start, answer with `Play.Failed` and a message in the user's language, which the car shows.

### Covers

A car reads the covers of your lists only from your app, at a `content://` or `android.resource://` address. `onClient` tells you which app is about to read, so that a provider that is not exported can grant it the covers. The cover of the playing track needs nothing from you.

### The manifest

Say in your `AndroidManifest.xml` that the service can be browsed, and that the app is for a car:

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

Then add `res/xml/automotive_app_desc.xml`:

```xml
<automotiveApp>
    <uses name="media" />
</automotiveApp>
```

Only the system, a car and your own app can read the lists. Without a source nothing changes for your app.

## Your lists in CarPlay

The package brings the Now Playing screen to CarPlay, not the lists. Those are screens of your app, made with Apple's [CarPlay framework](https://developer.apple.com/documentation/carplay/audio), and Apple has to grant your app the CarPlay audio entitlement first. When the driver picks something there, play it with the same `Player`, and the Now Playing screen follows.
