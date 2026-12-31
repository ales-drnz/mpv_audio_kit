The same Dart code runs on every platform, but each system wants its own setup. This page covers what to add to your app before you ship it, and then what a platform can or cannot do. The web, TVs, watches and HarmonyOS have a guide of their own.

## Before the first build

The package needs Flutter 3.41 or later, and Flutter 3.47.4 or later for iOS.

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/minimums.svg" width="100%" alt="The minimum version, the architectures and the size of libmpv in MB: Android 6.9, iOS 6.7, tvOS 6.7, macOS 14.0 with both architectures, Windows 7.0, Linux 8.0, HarmonyOS 7.4, Tizen 5.6, webOS 5.5, web 4.3. Android starts at 7.0, iOS and tvOS at 15.0, macOS at 12.0."></picture>

The sound comes from libmpv, a native library. You do not install it: the first build for each platform downloads the right file and checks it, so that build needs a network connection. There is no version for 32-bit x86 Android emulators, and a build for one stops with an error.

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/bundle.svg" width="100%" alt="The build hook brings libmpv to Android, iOS, macOS, Windows, Linux, Tizen and HarmonyOS, Swift Package Manager to tvOS and CMake to webOS, each checking a pinned SHA-256. The web module is in the package"></picture>

The file is kept in a cache, so later builds do not download it again. Each build compares it with a checksum written in the package.

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/hook.svg" width="100%" alt="hook/build.dart picks the asset of the target, looks in the cache and bundles the file found there as a code asset. When it is missing it downloads it, checks its SHA-256, renames it into the cache and then bundles it"></picture>

## Setting up each platform

### Android

To play from the network, add the permission to `android/app/src/main/AndroidManifest.xml`:

```xml
<uses-permission android:name="android.permission.INTERNET" />
```

Flutter adds it by itself to debug builds. If you forget it, everything works until you try a release build.

To play in the background you have nothing to declare, but you need to turn on the [media session](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Media%20session-topic.html). Without it, Android may freeze or stop the app once the user leaves it. From Android 17, the sound then stops without an error.

If your app targets Android 17 (API level 37) and plays from the local network, such as a NAS or a music server at home, it also needs a permission that the user grants. Declare it, and ask for it before you open the track:

```xml
<uses-permission android:name="android.permission.ACCESS_LOCAL_NETWORK" />
```

With a lower target, do not add it.

### iOS

Set the deployment target to iOS 15. To play in the background, open the project in Xcode, add the Background Modes capability and tick **Audio, AirPlay, and Picture in Picture**. Xcode then writes this to `Info.plist`:

```xml
<key>UIBackgroundModes</key>
<array>
  <string>audio</string>
</array>
```

### macOS

Set the deployment target to macOS 12. To play from the network, add this to both `DebugProfile.entitlements` and `Release.entitlements`:

```xml
<key>com.apple.security.network.client</key>
<true/>
```

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/manifest.svg" width="100%" alt="INTERNET on Android, UIBackgroundModes audio on iOS, the network client entitlement on macOS and KEEP_BACKGROUND_RUNNING on HarmonyOS. The package already declares its foreground service and notification permissions"></picture>

### Windows and Linux

Windows needs nothing. On Linux the user's system must have ALSA, which desktop distributions include. PipeWire and PulseAudio are used when they are there. Inside a container or WSL you may have to install them yourself:

```sh
sudo apt install libasound2 libpipewire-0.3-0 libpulse0
```

ALSA cannot reach the sound card from a container, so the sound goes through PipeWire or PulseAudio there. On WSL only PulseAudio works.

### tvOS

Flutter does not build for tvOS on its own. Use [flutter-tvos](https://fluttertv.dev), and set the deployment target to tvOS 15. The player then works as it does on iOS.

### The other platforms

| Platform | What it needs |
| :--- | :--- |
| [Web](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Web-topic.html) | Two response headers from your server |
| [Android TV](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Android%20TV-topic.html) | A few lines in the manifest, and a banner |
| [Wear OS](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Wear%20OS-topic.html) | A few lines in the manifest, and a check for headphones |
| [Tizen](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Tizen-topic.html) | flutter-tizen, for Samsung TVs |
| [webOS](https://pub.dev/documentation/mpv_audio_kit/latest/topics/webOS-topic.html) | flutter-webos, for LG TVs |
| [HarmonyOS](https://pub.dev/documentation/mpv_audio_kit/latest/topics/HarmonyOS-topic.html) | Flutter-OH, and a permission to play in the background |

## What each platform can do

Playlists, effects, tags, covers, the visualiser and live PCM work everywhere. The differences are in the parts that depend on the system:

| Platform | System media controls | Choice of output device | Passthrough |
| :--- | :--- | :--- | :--- |
| Android, Android TV | Yes | No | Yes |
| iOS, tvOS | Yes | No | Not tested |
| macOS | Yes | Yes | Yes |
| Windows | Yes | Yes | Yes |
| Linux | Yes | Yes | Yes |
| Web | Yes | No | No |
| Wear OS | Yes | No | No |
| Tizen | No | No | No |
| webOS | No | Yes | Not tested |
| HarmonyOS | Yes | No | No |

Where you cannot choose the device, the system does. It moves the sound to headphones or a Bluetooth speaker when they are connected.

Passthrough sends a compressed surround track, such as Dolby Digital, to a receiver that decodes it. The [Output](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Output-topic.html) guide explains when to use it.

### Outputs

Each system has one or more drivers, the ways to reach its sound. The player picks one for you, and you only need the names if you call `setAudioDriver`.

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/drivers.svg" width="100%" alt="Drivers by platform, null last. Android: audiotrack, aaudio, opensles. iOS, tvOS: audiounit, avfoundation. macOS: coreaudio, avfoundation. Windows: wasapi. Linux: pipewire, pulse, alsa. Web: webaudio. HarmonyOS: ohaudio. Tizen: tizen. webOS: alsa."></picture>

### Sources

Network addresses, HLS and DASH streams and the assets of your app play on every platform. These sources do not:

| Source | Where it works |
| :--- | :--- |
| `file://` and paths | Everywhere except the web |
| `smb2://` | Everywhere except the web |
| `content://` | Android, Android TV and Wear OS |
| `Media.fromBlob` | Web only |
