The package plays on LG TVs with webOS 26 or later. You build the app with [flutter-webos](https://github.com/lg-flutter-webos/flutter-webos), LG's version of Flutter, from 3.47.9 on. The package needs no setup of its own, but there is no media session, so the remote is up to your app.

## Setting up

Install flutter-webos and LG's development kit, the webOS NDK, as LG's guide explains. Then build:

```sh
flutter-webos build webos --release
```

The first build downloads the library for the TV, so it needs a network connection. TVs run 32-bit apps, which is what flutter-webos builds by default. Do not pass `--target-arch arm64`, because there is no library for it.

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/webos.svg" width="100%" alt="webos/CMakeLists.txt downloads libmpv for webOS, checks its SHA-256 with EXPECTED_HASH and bundles it in lib. webOS 26 or later, 32-bit ARM, ALSA, no media session"></picture>

## What works differently

### No media session

webOS has no system controls that the package could use. `setMediaSession` gives no error, but nothing appears on the TV and the keys of the remote do not reach the player. Handle the play and pause keys in your app, and call the player from there.

For the same reason the player does not pause by itself when another app wants to play.

### Sound output

The player uses ALSA, the sound interface that LG offers to native apps. It is the only driver, so there is no reason to call `setAudioDriver`.

## What has been tested

LG has no emulator for native apps. The package is tested on a computer that imitates the TV's processor and uses LG's system libraries: an app built with flutter-webos starts there, and the sound it plays is the right one. It has not been tested on a real TV yet, where the app also depends on LG's app permissions and sound server. Try it on one before you ship.
