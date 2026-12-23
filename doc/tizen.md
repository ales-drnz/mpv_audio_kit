The package plays on Samsung TVs with Tizen 6.0 or later, which means models from 2021 on. You build the app with [flutter-tizen](https://github.com/flutter-tizen/flutter-tizen). A build for a TV needs no setup, while the emulator needs one line. The main difference from other platforms is that there is no media session, so the remote is up to your app.

## Setting up

### Building for a TV

Build your app with flutter-tizen as you would without the package. The first build downloads the library for the TV, so it needs a network connection.

### Building for the emulator

The TV emulator runs on the same kind of processor as a Linux computer, and the build cannot tell the two apart. Say that you mean Tizen in your app's `pubspec.yaml`:

```yaml
hooks:
  user_defines:
    mpv_audio_kit:
      tizen: true
```

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/tizen.svg" width="100%" alt="An arm build takes libmpv_tizen-armv7l.so for the TVs with nothing to set. An x64 build takes the emulator library with the user define tizen: true, and the Linux desktop library without it"></picture>

Remove the line before you build the same app for a Linux desktop. Builds for a TV do not need it, but it does no harm there.

## What works differently

### No media session

Tizen has no system controls that the package could use. `setMediaSession` gives no error, but nothing appears on the TV and the keys of the remote do not reach the player. Handle the play and pause keys in your app, and call the player from there.

For the same reason the player does not notice when another app wants to play. If you need that, take the playback focus yourself with Tizen's sound manager.

### Sound output

The sound goes to the output that the TV has chosen. It is always stereo or mono: the player mixes surround tracks down, and passthrough to a receiver is not available.

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/tizenaudio.svg" width="100%" alt="mpv writes to audio_out through ao_tizen: five writes of 20 ms, 100 ms ahead of the sound, and the next waits for room. A device that refuses is tried every 100 ms and opened again, once, after 1 s. 8 to 192 kHz, mono or stereo, 16 or 32 bit. No media session."></picture>

## What has been tested

An app built with flutter-tizen has played a file on the standard Tizen 10.0 emulator. It has not been tested in Samsung's own TV emulator, which only takes apps signed with a Samsung certificate, so try your app on a real TV before you ship it.
