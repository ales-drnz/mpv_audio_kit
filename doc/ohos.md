The package plays on HarmonyOS 5.0 or later and on OpenHarmony from API 12. You build the app with [Flutter-OH](https://gitcode.com/CPF-Flutter/flutter_flutter), the version of Flutter for these systems, from 3.41.9 on. Playback in the foreground needs no setup. To play in the background, your app declares a permission.

## Setting up

### Building

Build your app with Flutter-OH as you would without the package. The first build downloads the library for the device or the emulator, so it needs a network connection.

The build recognises HarmonyOS by the compiler that Flutter-OH uses. If the app starts but says that it cannot load libmpv, the build has taken it for Linux. Say what you mean in your app's `pubspec.yaml`:

```yaml
hooks:
  user_defines:
    mpv_audio_kit:
      ohos: true
```

Remove the line before you build the same app for a Linux desktop.

### Playing in the background

Without permission, the system silences your app as soon as the user leaves it. Add the permission and the background mode to the `module.json5` of your app:

```json5
{
  "module": {
    "requestPermissions": [
      { "name": "ohos.permission.KEEP_BACKGROUND_RUNNING" }
    ],
    "abilities": [
      {
        "name": "EntryAbility",
        "backgroundModes": ["audioPlayback"]
      }
    ]
  }
}
```

Then turn on the [media session](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Media%20session-topic.html), which puts the player in the system's media controls and asks for the background time:

```dart
await player.setMediaSession(const MediaSession());
```

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/ohos.svg" width="100%" alt="The app declares ohos.permission.KEEP_BACKGROUND_RUNNING and the background mode audioPlayback. The player starts the background task while it plays and while it buffers, stops it at a pause and starts it again at the next play"></picture>

If the music stops when you leave the app, look in the system log, hilog, for lines marked `mpv_audio_kit`. A refused request is reported there.

## What works differently

### Calls and headphones

On Android and iOS the package decides what to do when a call comes in or the headphones are unplugged. Here the system does, and `interruptionPolicy` has no effect. A call pauses the sound and its end brings it back, without any code.

Two cases need your attention:

- **Unplugged headphones.** The music goes on through the speaker. To pause instead, listen for the change with the audio API of ArkTS, the native language of the platform, and call `player.pause()`.
- **Another app takes the sound for good.** The player still says that it is playing, but the position no longer moves. It starts again after a pause and a play.

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/ohaudio.svg" width="100%" alt="A log axis with the 14 rates from 8 to 192 kHz: a file at 37.8 kHz plays at 44.1, 96 at 96, 352.8 at 192. Below, four interruptions: a forced pause and a forced stop silence the output, a shared request to pause and unplugged headphones only write to stream.log."></picture>

### Sound output

The system chooses the device, and there is no list to pick from. The sound is always stereo or mono: the player mixes surround tracks down, and passthrough to a receiver is not available.

### Repeat and shuffle

HarmonyOS has a single button for both. If you offer them in the media session, a press reaches your app as either `MediaSessionCommandSetShuffle` or `MediaSessionCommandSetRepeatMode`. The player applies both by itself.

## What has been tested

An app built with Flutter-OH is tested on an emulator with OpenHarmony 7.0. It plays a file, shows its title in the system controls and obeys their commands. Two things have not been tested: playback in the background, which that emulator refuses to every app, and a real HarmonyOS device. Check both before you ship.
