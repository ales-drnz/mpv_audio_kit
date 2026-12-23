An Android app with this package also runs on Wear OS watches, on its own and without a phone nearby. To ship it you need two lines in the manifest and a check for headphones before you play, because Google does not want media apps to use the speaker of the watch.

## Setting up

### The manifest

Make a separate build for the watch, for example a product flavor. In the manifest of your phone app these lines would hide it from phones on Google Play.

Tell Google Play that the app is for watches, and whether it works without a phone:

```xml
<manifest xmlns:android="http://schemas.android.com/apk/res/android">
    <uses-feature android:name="android.hardware.type.watch" />

    <application ...>
        <meta-data
            android:name="com.google.android.wearable.standalone"
            android:value="true" />
    </application>
</manifest>
```

Turn on the [media session](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Media%20session-topic.html) too. It keeps the music going when the screen turns off, and gives the watch its media controls.

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/wearapp.svg" width="100%" alt="The app declares the watch feature and standalone, and can post an ongoing activity. The package brings the Android libraries, the audiotrack output and the media session"></picture>

### Checking for headphones

Before you play, ask Android whether a Bluetooth headset or speaker is connected. If there is none, take the user to the Bluetooth settings instead of showing an error. The package cannot do this for you, so it takes a small platform channel in your `MainActivity`:

```kotlin
class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "my_app/output")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "hasBluetooth" -> result.success(hasBluetooth())
                    "openSettings" -> {
                        startActivity(Intent(Settings.ACTION_BLUETOOTH_SETTINGS))
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun hasBluetooth(): Boolean {
        val audio = getSystemService(AudioManager::class.java)
        return audio.getDevices(AudioManager.GET_DEVICES_OUTPUTS).any {
            it.type == AudioDeviceInfo.TYPE_BLUETOOTH_A2DP ||
                it.type == AudioDeviceInfo.TYPE_BLE_HEADSET ||
                it.type == AudioDeviceInfo.TYPE_BLE_SPEAKER
        }
    }
}
```

On the Dart side, go through this function wherever your app starts to play:

```dart
const output = MethodChannel('my_app/output');

Future<void> playOnHeadphones() async {
  final connected = await output.invokeMethod<bool>('hasBluetooth') ?? false;
  if (connected) {
    await player.play();
  } else {
    await output.invokeMethod<void>('openSettings');
  }
}
```

Nothing starts when the settings close. The user comes back and presses play again.

<picture><img src="https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/imgs/figures/wear.svg" width="100%" alt="Before playing, the app asks AudioManager for the outputs, plays to a Bluetooth headset or opens the Bluetooth settings. While playing, the package pauses when the headset goes away"></picture>

## What works differently

### Showing that music is playing

For playback that goes on for a while, Google asks for an ongoing activity, the small icon on the watch face that leads back to the app. The media session does not add one. If you want it, post a notification of your own with the `androidx.wear:wear-ongoing` library.

### Listening without the phone

A watch away from its phone often has no connection. The player's cache does not survive the track, so download the files and play them from the watch. The [Network and cache](https://pub.dev/documentation/mpv_audio_kit/latest/topics/Network%20and%20cache-topic.html) guide has an example.

### Battery

The spectrum, the waveform and the other analyses cost power while they run. Listen to them only while a screen shows them, and cancel the subscription when it closes.

## What has been tested

Each release is tested on the Wear OS emulator with Android 14 and a round screen: playback, pauses, the media session and the media keys. The emulator has no Bluetooth headset, so try the check for headphones on a real watch.
