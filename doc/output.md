The player finds the audio output by itself, and most apps never touch it. You need this page if your app lets the user choose a device, sends the sound untouched to a DAC or a receiver, or plays files with more than one audio track.

## Choosing a device

On a computer, users often have several outputs: speakers, a headset, a DAC. `audioDevices` lists them, and sends a new list when one is connected or removed:

```dart
StreamBuilder<List<Device>>(
  stream: player.stream.audioDevices,
  builder: (context, snapshot) => ListView(
    children: [
      for (final device in snapshot.data ?? const <Device>[])
        ListTile(
          title: Text(device.description),
          onTap: () => player.setAudioDevice(device),
        ),
    ],
  ),
);
```

`Device.auto` goes back to the default of the system. To remember the choice, save `device.name` and look for it at the next start, since the device may no longer be there:

```dart
final device = player.state.output.audioDevices
    .where((device) => device.name == savedName)
    .firstOrNull;

await player.setAudioDevice(device ?? Device.auto);
```

Do not build this screen for phones. Android and iOS decide on their own between speaker, headphones and Bluetooth, and the list there does not show them.

## Choosing a driver

A driver is the part of the system that the player hands the sound to, such as PipeWire on Linux or WASAPI on Windows. The player tries the ones of the platform in order and takes the first that works.

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/driver.svg" width="100%" alt="The drivers setAudioDriver(auto) tries. Android: audiotrack, aaudio, opensles. iOS, tvOS: audiounit, avfoundation. macOS: coreaudio, avfoundation. Linux: pipewire, pulse, alsa. One each on Windows, webOS, Tizen, HarmonyOS, web. macOS, Linux, Windows, webOS list devices."></picture>

You rarely need to choose. If one of them gives trouble on some devices, you can offer another as a setting:

```dart
await player.setAudioDriver('aaudio'); // on Android 8 or later
await player.setAudioDriver('auto'); // back to the automatic choice
```

`state.output.currentAo` tells which driver is in use.

### When no output opens

If no driver works, the player does not stop. It goes on in silence, which looks to the user like a track that plays without sound. Tell them, by listening to `stream.error`. The [Errors and logs](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Errors%20and%20logs-topic.html) guide has an example.

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/fallback.svg" width="100%" alt="On Linux pipewire, pulse, alsa and then null are tried. On null audioOutputState is active, nothing is heard and stream.error gets a LogError, unless the app chose null. If not even null opens the state is failed, with a LogError and an EndFileError a file."></picture>

When the cause is gone, `reloadAudio()` closes the output and opens it again.

## Sending the sound untouched to a DAC

Normally the system mixes your sound with that of the other apps, and may convert its sample rate. In exclusive mode the player asks for the device for itself, and on Windows and macOS it also switches the device to the sample rate of the track, if the device supports it:

```dart
await player.setAudioExclusive(true);
```

Offer it as an option, off by default, because other apps go silent. The player keeps the device even while paused. To give it back, call `setAudioExclusive(false)` or `stop()`.

The player does not always get it: another app may have the device already, or another player of your own app. The music then goes on through the system, `stream.error` gets a `LogError`, and `state.output.exclusive` says why. `stream.exclusiveOutput` sends the same value each time it changes:

| `state.output.exclusive` | What happened |
| --- | --- |
| `off` | You did not ask for it, or no output is open. |
| `active` | The player has the device for itself. |
| `inUse` | Another app or another player has it. Once it is free, `reloadAudio()` asks for it again. |
| `lost` | The player had it, and something in your app released it. `reloadAudio()` asks for it again. |
| `refused` | The device or the system does not allow it. On Windows the user can turn it off for each device. |
| `unsupported` | The driver ignores the setting. |

Show the user this value rather than the setting itself, which only says what was asked for.

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/exclusive.svg" width="100%" alt="wasapi asks for exclusive mode and coreaudio for hog mode: other apps go silent. pipewire asks for PW_STREAM_FLAG_EXCLUSIVE and takes them off the sink. aaudio asks for exclusive sharing and the others keep playing. Every other driver ignores the setting."></picture>

Exclusive mode only takes the system out of the way. For samples that arrive exactly as they are in the file, also leave the volume and the speed of the player at their defaults, with no effects and no ReplayGain.

On iOS the setting does nothing. On Android it needs a different driver and a low-latency mode, and some devices refuse it all the same:

```dart
await player.setAudioDriver('aaudio');
await player.setRawProperty('aaudio-performance-mode', 'low-latency');
await player.setAudioExclusive(true);
```

[setAudioExclusive](https://pub.dev/documentation/mpv_audio_kit/latest/mpv_audio_kit/Player/setAudioExclusive.html) describes what each driver does.

## Setting the format

By default the output follows the file as far as the device allows. You can ask for a fixed format instead, for a DAC that accepts only one:

```dart
await player.setAudioSampleRate(96000); // 0 follows the file
await player.setAudioFormat(Format.s32); // Format.auto follows the file
await player.setAudioChannels(Channels.stereo); // Channels.auto follows the file
```

A change while a track plays makes a short gap. The system can still convert the sound after that, and `state.output.audioOutParams` shows what the device really gets.

On Android, set `Format.float32` if your users play 24-bit files. The usual driver there has no 24-bit or 32-bit integer format, and would reduce them to 16 bits.

### Surround files on two speakers

When a 5.1 track plays in stereo, six channels are added into two, and loud passages can distort. This option lowers the sound enough to avoid it:

```dart
final player = Player(
  configuration: const PlayerConfiguration(normalizeDownmix: true),
);
```

It is off by default because those tracks then sound quieter than the rest.

## Letting a receiver decode Dolby and DTS

A home cinema receiver can decode Dolby and DTS tracks itself. For this the player has to send the compressed audio as it is, which is called passthrough. Name the formats that the receiver supports:

```dart
await player.setAudioSpdif({Spdif.ac3, Spdif.eac3, Spdif.dts});
await player.setAudioSpdif({}); // off, the default
```

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/spdif.svg" width="100%" alt="An AC3 track takes one of two paths. If the output takes it, each frame goes out as an IEC 61937 burst of 6144 bytes every 32 ms, 2560 of AC3 at 640 kbit/s and then zeros, and the receiver decodes it. If not, the player decodes it to PCM, with effects and volume."></picture>

A track that passes through never becomes samples in your app. Volume, mute, effects, ReplayGain and pitch have no effect on it, a different speed makes it skip, and the visualiser stays empty. The user sets the volume on the receiver.

On Android you can ask which formats the connected TV or receiver takes:

```dart
await player.setAudioSpdif(await MpvAudioKit.passthroughCodecs());
```

The answer can include AC3, E-AC3 and DTS. TrueHD and DTS-HD do not pass through on Android. On the other platforms the answer is always empty, so let the user choose there.

To show whether a track is passing through, read the format of the output. It starts with `spdif-` when it is:

```dart
final format = await player.getRawProperty('audio-out-params/format');
final passesThrough = format?.startsWith('spdif-') ?? false;
```

## Files with several audio tracks

A concert or a film can hold one track for each language, or a commentary. List them for the user and select one:

```dart
final tracks = player.state.file.tracks.where((t) => t.type == 'audio');
for (final track in tracks) {
  print('${track.id}: ${track.title ?? track.lang ?? 'Track ${track.id}'}');
}

await player.setAudioTrack(const Track.id(2));
await player.setAudioTrack(Track.auto); // the default track of the file
```

`stream.currentAudioTrack` follows the one that plays.

If the other track is in a file of its own, add it to the one that is playing. It is selected at once, unless you pass `select: false`:

```dart
await player.addAudioTrack(
  Media('file:///music/film/commentary.mka'),
  title: 'Commentary',
);
```

## Other settings

| Method | Default | Change it when |
| :--- | :--- | :--- |
| `setAudioClientName` | `mpv_audio_kit` | Your app runs on Linux, where the volume control of the system shows this name |
| `setAudioBuffer` | 200 ms | The sound breaks up on a slow device or over Bluetooth (raise it), or must react sooner (lower it) |
| `setAudioMediaRole` | on for Android only | On Linux, the system should treat your sound as music |
| `setAudioStreamSilence` | off | The device clicks when playback resumes. mpv advises against it otherwise |
| `setAudioNullUntimed` | off | You process audio on a machine without a sound card, faster than it plays |

In a browser all the players of a page share one output and one sample rate. The [Web](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Web-topic.html) guide has the details.
