An Android app with this package already plays on Android TV, Google TV and Fire TV. To ship it there you need a manifest that TVs accept and a media session for the remote. If your users have a surround receiver, you can also send it Dolby and DTS tracks untouched.

## Setting up

### The manifest

A TV shows your app on its home screen only if the manifest says that it is made for TVs. Add these parts to `android/app/src/main/AndroidManifest.xml`: two `uses-feature` lines, a banner and the `LEANBACK_LAUNCHER` category. Leanback is Android's name for the TV interface.

```xml
<manifest xmlns:android="http://schemas.android.com/apk/res/android">
    <uses-feature android:name="android.hardware.touchscreen" android:required="false" />
    <uses-feature android:name="android.software.leanback" android:required="false" />

    <application android:banner="@drawable/tv_banner" ...>
        <activity android:name=".MainActivity" ...>
            <intent-filter>
                <action android:name="android.intent.action.MAIN" />
                <category android:name="android.intent.category.LAUNCHER" />
                <category android:name="android.intent.category.LEANBACK_LAUNCHER" />
            </intent-filter>
        </activity>
    </application>
</manifest>
```

With this manifest the same APK serves phones and TVs. The banner is the picture that stands for your app on the home screen, so put its name in it.

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/tv_tvmanifest.svg" width="100%" alt="What a TV launcher asks of the manifest: android:banner on the application, a picture of 320 by 180, the LEANBACK_LAUNCHER category, android.hardware.touchscreen with required false, and android.software.leanback with required false, or true for TVs only."></picture>

### The remote

The play, pause, next and previous keys reach the player through the [media session](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Media%20session-topic.html), so turn it on:

```dart
await player.setMediaSession(const MediaSession());
```

The arrows and the select key are not for the player. Flutter uses them to move the focus between your widgets, so check that every button can be reached and that the focused one stands out.

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/tv_remote.svg" width="100%" alt="A TV remote. The arrows and select go to Flutter, which moves the focus of your widgets. Play, pause, next and previous go to the MediaSession and then to the player, and need setMediaSession(). In front, the activity hands the keys to the session."></picture>

## What works differently

### Surround sound

By default the player decodes every track and sends plain audio to the TV. With passthrough, it sends the compressed track as it is, and the receiver or soundbar decodes it. Ask which formats the connected device takes, and turn on those:

```dart
await player.setAudioSpdif(await MpvAudioKit.passthroughCodecs());
```

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/tv_probe.svg" width="100%" alt="On Android 10 and later the package asks AudioTrack.isDirectPlaybackSupported, before that it reads the HDMI plug broadcast. passthroughCodecs answers with ac3, eac3 and dts"></picture>

The answer can change when the user turns on a soundbar or moves a cable, so ask again when playback starts rather than once per installation. An empty answer is normal for a TV without a receiver, and turns passthrough off.

While a track passes through, the player no longer touches the sound. The volume, the effects and the visualiser have no effect on it, so make passthrough a setting that the user can turn off.

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/tv_spdif.svg" width="100%" alt="setAudioSpdif with the answer of passthroughCodecs. A codec in the set goes untouched through audiotrack as IEC61937 and the receiver decodes it. For any other, or when the output refuses it, the player decodes and sends PCM"></picture>

### Memory

TVs often have little of it. The player keeps a smaller cache there, as it does on phones, and the [Network and cache](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Network%20and%20cache-topic.html) guide shows how to lower it further.

## What has been tested

Each release is tested on the Android TV emulator with Android 16, including the media keys of the remote. The emulator has no receiver connected to it, so test passthrough on the devices you want to support.
