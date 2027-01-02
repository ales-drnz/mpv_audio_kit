## [0.11.1] - 02-01-2027

**Added**
- `openTrack()` reads the exact samples of a live stream, from what the player still keeps of it, instead of throwing `notReopenable`.
- `AsetrateEffect` has its `sampleRate`.
- On Android, `MpvMediaLibrary` lets Android Auto browse the lists of your app and play from them, also by voice and with the app closed.

**Changed**
- Effects work in floating point, so an equaliser no longer distorts a loud FLAC or WAV before the limiter.
- More of the treble is kept when the sample rate has to be converted.
- On iOS, a mono or stereo track that opens paused no longer stops the audio of another app.
- A source resolver is asked with `isRetry` at once when an entry opens again after its server refused it (401 or 403).
- While a track waits for the network or a busy server the source resolver is asked too, and a server at another address takes over where the track stopped.
- A track that its server keeps refusing (401, 403), with none after it, is opened again after 15, 30 and then every 60 seconds, instead of every 5.
- libmpv is now [libmpv-r38](https://github.com/ales-drnz/mpv_audio_kit/releases/tag/libmpv-r38).

**Fixed**
- A track whose server no longer has it while it plays, such as a converted stream dropped after a long pause, opens again where it stopped.
- A track that waited for the network while the phone slept is tried for another 30 seconds on waking, instead of being given up at once.
- A track that opens again where it stopped no longer shows its start in between.
- A track opened for the first time gets all its attempts from a busy server after an outage.
- A server that answers with a `Retry-After` while a track plays is never asked again sooner.
- `skippedSegments` counts the segments missing since the track started, also when the player opened it again.
- An HLS or DASH track whose server refuses more than five segments in a row opens again where it stopped, and plays what comes after them if they are still missing.
- With a source resolver, an HLS or DASH track no longer loses a segment without asking for a fresh URL first.
- The player pauses when the wait for the network is given up while an `open()` that then fails is running.
- A track that opens again goes on from where it stopped, with no instant played twice.
- A track that opened again no longer shows as waiting while it plays, nor jumps back a little every few seconds.
- A track that opens again keeps its A-B loop, its chapters and the audio tracks you added.
- Opening a track while the one before it fails no longer shows the player as paused while it plays.
- An `EqualizerEffect`, `BassEffect` or `TrebleEffect` with a frequency the track does not have no longer crashes the app when it is changed.
- A `DynaudnormEffect.curve` that is not valid no longer crashes the app when it is changed.
- Two DASH tracks open at the same time no longer crash the app.
- A seek close to the end of a FLAC without a seek table no longer ends the track.
- A seek back in a DASH track that was downloaded to its end no longer ends it.
- Closing the player during a seek in a live DASH stream no longer hangs.
- A seek while paused to the last instants of a track no longer ends it before you resume.
- A seek in an HLS track with AAC goes where you asked, not to the start of the segment.
- A web page sent in place of a part of an HLS or DASH track no longer ends the track.
- An HLS or DASH track whose first segments are missing starts at the right position, not at 0.
- An MP3 with a large tag at its end no longer shows a longer duration.
- The position no longer jumps by up to half a second when the speed changes.
- The position and the duration of a track that ends no longer show 0 just before its `endFile` event.
- `stop()` completes once the state has let go of the track, and no longer with its name, path and duration still there.
- The first track a player opens has its duration, tracks and tags in the state when it is loaded, as the later ones do.
- A seek a little past the download no longer waits for it on a slow connection, on Android, iOS and macOS.
- A pause at the same point as the pause before, with a seek in between, no longer leaves the position where the seek went.
- `AsoftclipTypes.hard`, the `listen` mode of `AdynamicequalizerEffect` and `HdcdEffect(processStereo: false)` are applied.
- `BiquadEffect` is exact at low frequencies too.
- `AfftdnEffect.withBandNoiseLevels` is applied.
- The typed delays of an `AdelayEffect` read `2s` as two seconds, and the typed points of a `CompandEffect` can be separated by `|`.
- On Android, a car shows the cover of the playing track.

## [0.11.0] - 31-12-2026

**Breaking**
- A class of yours that implements `PlayerStream` needs `exclusiveOutput`.
- [MIGRATION.md](MIGRATION.md) shows what to change.

**Added**
- `player.analysis` works with HLS, DASH and the tracks a music server converts while it sends them, with exact samples.
- `TrackSamples.growth` tells how much of an HLS, DASH or converted track can be read without waiting, and whether more is on its way.
- `SamplesUnavailableReason.notKept` says that the player no longer has that part of a stream.
- `stream.exclusiveOutput` tells when exclusive mode is gained or lost.

**Changed**
- `player.analysis` reads the track that plays from what the player downloads, where it downloaded the track once more.
- With `setPrefetchPlaylist(true)`, the next track is analysed from its one download too.
- `stream.waveform` and `stream.loudnessScan` cover the whole of an HLS or DASH track once it has downloaded.
- `stream.loudnessScan` gives at once the loudness that `player.analysis` has measured.
- libmpv is now [libmpv-r37](https://github.com/ales-drnz/mpv_audio_kit/releases/tag/libmpv-r37).

**Fixed**
- The first two segments of an HLS or DASH track are no longer asked for twice.
- The first samples of an M4A file, and of an MP3 at 8 kHz, are heard as the file has them.
- `openTrack(exact: false)` finds the right place in an M4A joined from several files.
- `openTrack()` finds the right place in an MP4 with MP3, FLAC or ALAC whose times are a little off.
- The first seek in an HLS track with AAC no longer downloads again what the player already had.
- An HLS track that its server is still converting starts from its beginning when `setPrefetchPlaylist(true)` opened it ahead.

## [0.10.1] - 28-12-2026

**Added**
- `state.output.exclusive` tells whether the player has the audio device for itself, and why not.

**Changed**
- A seek in an MP3 of constant bitrate or in a FLAC with a seek table downloads a small part of the file, where it downloaded megabytes.
- With `setPrefetchPlaylist(true)`, a track with a `start` or an `end` is opened ahead as the others are.
- libmpv is now [libmpv-r36](https://github.com/ales-drnz/mpv_audio_kit/releases/tag/libmpv-r36).

**Fixed**
- `stream.error` tells when exclusive mode was asked for and the player does not have it.
- On macOS, two players in exclusive mode no longer take the device from each other.
- On Windows, the music goes on when exclusive mode is refused, where it went silent.
- On Linux with PipeWire, exclusive mode no longer goes silent when another app is playing.
- A volume below 18 sounds right with 16-bit and 24-bit files, where up to 12 it was silent.
- With `setPrefetchPlaylist(true)`, the next track is opened ahead also after a change of the queue.
- After a seek in an MP3, the sound matches the position shown.
- After a seek while paused, the position is the one you asked for.
- In an A-B loop, the position no longer goes below A.
- A server that asks to wait with `Retry-After` just after a cut connection is no longer asked again too early.
- With a limiter on, a change from a 16-bit to a 24-bit track no longer adds 5 ms of silence.
- `SampleRange.isLast` is true for a read that stops on the last sample.

## [0.10.0] - 27-12-2026

**Breaking**
- `SamplesUnavailableException` is a new kind of `PlayerException`, so a `switch` over all of them needs a case for it.
- A class of yours that implements `PlayerApi` needs `analysis`, and one that implements `PlayerStream` needs `live`.
- [MIGRATION.md](MIGRATION.md) shows what to change.

**Added**
- `player.analysis` reads the exact samples of a track at any point, with `openTrack()`.
- `TrackSamples.waveform()` gives the waveform of any part of a track at any zoom.
- `player.analysis.analyze()` measures the loudness, the silences and the energy of any entry of the playlist before it plays.
- `player.analysis.watch()` does the same for the track that plays.
- `state.playback.live` and `stream.live` tell a radio or another live stream from a track with an end.

**Changed**
- The spectrum, the samples, the taps, the waveform and the loudness scan belong to each player, where several players shared one.
- libmpv is now [libmpv-r35](https://github.com/ales-drnz/mpv_audio_kit/releases/tag/libmpv-r35).

**Removed**
- `AiirEffect.response`, `AnequalizerEffect.curves` and `Ebur128Effect.video`, which did nothing since 0.9.3.

**Fixed**
- `next()` or `previous()` right after `play()`, `retry()` or `seek()` during a network wait no longer goes back to the first track.
- The waveform and the loudness of AC-3 and E-AC-3 files are those of the sound you hear.
- On the web, a new `Player` no longer freezes the page when other players keep every worker busy.

## [0.9.6] - 27-12-2026

**Changed**
- libmpv is now [libmpv-r34](https://github.com/ales-drnz/mpv_audio_kit/releases/tag/libmpv-r34).

**Fixed**
- Most effects go on without a break between tracks cut from one file with `start` and `end`.
- A short track cut with `end` is no longer skipped with effects that look ahead, such as `superequalizer`.
- A track cut with `end` keeps its last sample when an effect is on.
- An MP3, AAC or Opus track with a `start` sounds right from its first sample, where up to 0.35 seconds were wrong.
- Turning off a limiter during playback no longer makes a click.
- The waveform and the loudness of a file longer than it declares reach its end over HTTP when the server supports range requests.
- A file that a server compresses with gzip and sends in ranges or in several parts plays to its end.
- The state no longer keeps the A-B loop points of the track before after a track change.
- `stream.loop` no longer shows the mode before for a moment, and of two `setLoop()` calls without `await` the last one holds.
- `nextPlaylist()` and `previousPlaylist()` leave a track that waits for the network and never opened.
- Two `next()` calls without `await` during a network wait move by two tracks.
- ReplayGain, cache and demuxer settings changed twice in a row no longer show the first values in the state.
- The `arnndn` effect reads no memory past the end of a track.

## [0.9.5] - 25-12-2026

**Changed**
- `stream.error`, `stream.log` and `stream.internalLog` show `REDACTED` in place of passwords, tokens and the parameter values of an address.
- libmpv is now [libmpv-r33](https://github.com/ales-drnz/mpv_audio_kit/releases/tag/libmpv-r33).

**Fixed**
- The end of a track is no longer cut by up to 0.35 seconds when the next one has a `start` or fails to open.
- A track cut with `end` after a fraction of a second starts up to a quarter of a second sooner.
- The waveform and the loudness of a track reach its last samples.
- They also cover a file longer than it declares, over HTTP when it plays from its start and fits in the cache.
- The waveform of a radio, or of a stream of unknown length, rolls when it is turned on during playback.
- `next()` and `previous()` during a network wait always leave the track that waits.
- `next()` no longer skips a track while the player leaves one that its server refused.
- `nextPlaylist()` and `previousPlaylist()` end the network wait of a track that had started.
- A server that answers HTTP 408 or 425 is tried again, as after a 5xx.
- A compressed reply with invalid data gives an error, where the track never finished opening.
- An `https` address whose host ends with a dot opens.
- The `adrc`, `apsyclip` and `vibrato` effects no longer play random samples.

## [0.9.4] - 24-12-2026

**Changed**
- The native libraries are smaller: by about 20% on Android, 15% on Windows, HarmonyOS and Tizen, 13% on iOS, tvOS, macOS and webOS, 11 to 14% on Linux, and 6% on the web.
- libmpv is now [libmpv-r32](https://github.com/ales-drnz/mpv_audio_kit/releases/tag/libmpv-r32).

**Fixed**
- The spectrum, `stream.pcm` and `stream.tap` go on to the end of the last track, where they stopped up to 0.4 seconds before it.
- `stream.tap` misses far fewer samples when playback is faster than normal.
- `stream.audioParams` no longer goes back to the format of the previous track for a moment after a track change.
- `setMediaSession` no longer fails on Android when the system recreates the activity just as the app starts.

## [0.9.3] - 23-12-2026

**Deprecated**
- `AiirEffect.response`, `AnequalizerEffect.curves` and `Ebur128Effect.video` do nothing now and will be removed in 0.10.0.

**Fixed**
- `stream.tap` misses no samples of audio above 96 kHz, up to 384 kHz.
- Setting one of the three deprecated options no longer makes mpv refuse the whole effects chain.

## [0.9.2] - 23-12-2026

- New README, guides, images and logo.

## [0.9.1] - 23-12-2026

**Changed**
- libmpv is now [libmpv-r31](https://github.com/ales-drnz/mpv_audio_kit/releases/tag/libmpv-r31).

**Fixed**
- The end of a track is no longer missed when a seek or a `play` at the end reaches the end again at once.
- At the end of the last track, the position is the final one at once.

## [0.9.0] - 22-12-2026

**Breaking**
- When the network drops, the track stays where it is and goes on by itself once the network is back, instead of giving way to the next one.
- `NetworkError` is a new kind of `PlayerError`, so a `switch` over `PlayerError` needs a case for it.
- Flutter 3.41 is the minimum. See [MIGRATION.md](MIGRATION.md).

**Added**
- `state.network.wait` and `stream.networkWait` tell whether the player is waiting, and when it will try again.
- `retry()` tries again at once.
- `setNetworkRecovery()` sets how long the player waits, or turns the waiting off.

**Changed**
- Phones and TVs use less memory for the cache: 64 MiB ahead instead of 150.
- The network timeout is 15 seconds instead of 60.
- `seek()` works while a track is still opening.
- On Android, `audioMediaRole` is on by default.
- libmpv is now [libmpv-r30](https://github.com/ales-drnz/mpv_audio_kit/releases/tag/libmpv-r30).

**Fixed**
- HLS and DASH streams no longer skip audio when the connection drops.
- A file whose size the server hides goes on after a dropped connection.
- A malicious SMB server can no longer crash the app.

## [0.8.4] - 21-12-2026

**Contributions**
- [@jpangestu](https://github.com/jpangestu) reported the crash on Windows and sent the fix ([#34](https://github.com/ales-drnz/mpv_audio_kit/issues/34)).

**Fixed**
- On Windows, apps no longer crash as they close.

## [0.8.3] - 15-12-2026

**Added**
- `ConvolutionEffect` plays the audio through an impulse response, a recording of how a room or a speaker changes the sound. Its gain and mix change live.
- `HeadphoneEffect` places the speakers of a recording around the head of whoever listens with headphones.
- `ImpulseResponse.load` reads a WAV or FLAC response for these two effects, which are not available on the web.

**Changed**
- libmpv is now [libmpv-r29](https://github.com/ales-drnz/mpv_audio_kit/releases/tag/libmpv-r29).

**Fixed**
- Effects no longer click between two gapless tracks.
- WAV files in IMA ADPCM, common in voice memos, play.

## [0.8.2] - 14-12-2026

**Added**
- On iOS and tvOS, `MediaSession.mixWithOthers` lets the player play along with the audio of other apps.

**Changed**
- `AlimiterEffect.release` and `ascLevel` update live.
- `DynaudnormEffect.overlap` stops at 0.99, because 1.0 played slower than real time.
- libmpv is now [libmpv-r28](https://github.com/ales-drnz/mpv_audio_kit/releases/tag/libmpv-r28).

**Fixed**
- `AnlmdnEffect` no longer crashes the player at the end of a stream.

## [0.8.1] - 29-11-2026

**Contributions**
- [@sthrnilshaaa](https://github.com/sthrnilshaaa) reported four problems with audio focus on Android and sent the fixes ([#32](https://github.com/ales-drnz/mpv_audio_kit/issues/32)).

**Added**
- On Android, `MediaSession.mixWithOthers` lets the player play along with the audio of other apps.

**Changed**
- A `.lrc` or `.srt` file next to a local track is no longer loaded as one of its tracks.

**Fixed**
- On Android, `keepPlaying` no longer plays muted after another app took the audio focus.
- On Android, playback resumes after a call that began as the Bluetooth headset dropped.
- On Android, the player no longer takes the audio focus back from a call or from another app.
- `setAbLoopA` and `setAbLoopB` right after `open`, `next` or `stop` apply to the right track.

## [0.8.0] - 24-11-2026

**Breaking**
- TLS certificates are verified by default, so a server with a self-signed certificate fails to open until you trust it.
- The flat fields of `PlayerState`, deprecated in 0.7.0, are gone.
- `openPcmStream` follows `PlayerConfiguration.autoPlay` instead of always playing at once.
- `setMediaSession` throws `MediaSessionException` instead of `StateError`.
- Setters throw `RangeError` for a value out of range.
- The value classes are `final`, and `PlayerApi` has new members and signatures. See [MIGRATION.md](MIGRATION.md).

**Added**
- HarmonyOS and OpenHarmony, through Flutter-OH 3.41.9 or later, with the system media controls and playback in the background.
- `setTlsExtraCaFile` trusts the certificate of your own server, while every other server is checked as usual.
- `stop(keepPlaylist: true)` stops the track and keeps the queue.
- `state.playbackState` gives the last value of `stream.playbackState`.
- `initialized` completes when the player has started, or fails with the reason why it could not.

**Changed**
- libmpv is now [libmpv-r27](https://github.com/ales-drnz/mpv_audio_kit/releases/tag/libmpv-r27).

**Fixed**
- The next and previous buttons of the system follow a change of the queue at once.
- `nextPlaylist` and `previousPlaylist` no longer end the app when no track is current.
- On Linux, the media controls show that the player has stopped, instead of paused.

## [0.7.2] - 16-11-2026

**Changed**
- The player runs on mpv 0.42 and FFmpeg 9.
- `state.file.path` of a local file is always its full path, with backslashes on Windows.
- A playlist can no longer read the environment variables of the app.
- libmpv is now [libmpv-r26](https://github.com/ales-drnz/mpv_audio_kit/releases/tag/libmpv-r26).

**Fixed**
- A track added while another one loads keeps its `Media` and `extras`.
- A file opened paused shows its audio parameters.
- On Linux, an app in a Flatpak shows its cover in the media controls.
- On Windows, a cover can no longer freeze the app.
- On Tizen, a seek no longer plays a moment of audio from before it.

## [0.7.1] - 15-11-2026

**Breaking**
- On Linux, the desktop controls offer only the actions in `MediaSession.actions`, as on the other platforms.
- `sendRawCommand` refuses `quit` and `quit-watch-later`. Use `dispose`.
- Lists and maps in the state cannot be changed in place. See [MIGRATION.md](MIGRATION.md).

**Added**
- `Playlist.current` is the active track, or `null`.
- `PlayerInitException.cause` tells why a player could not start.

**Changed**
- The bands of the spectrum rise and fall more slowly with the same smoothing, and cost about 60% less to compute.
- `toString` of a `Media` hides the values in the query of its URL.
- libmpv is now [libmpv-r25](https://github.com/ales-drnz/mpv_audio_kit/releases/tag/libmpv-r25).

**Fixed**
- `play`, `openAll` and the source resolver no longer throw when the player is disposed while they run.
- The loudness scan no longer gives a result from part of a file.
- On iOS, tvOS and macOS, Now Playing no longer shows a stopped track as playing.
- On Tizen and webOS, `setMediaSession` no longer reports a missing plugin.
- On the web, a new player tries again to load libmpv if the first time failed.

## [0.7.0] - 10-11-2026

**Breaking**
- `PlayerState` holds its values in six groups, such as `state.playback` and `state.settings`. The old fields still work, marked as deprecated.
- The `PlayerState` constructor takes the groups instead of single values. See [MIGRATION.md](MIGRATION.md).

**Added**
- Samsung TVs with Tizen, through [flutter-tizen](https://github.com/flutter-tizen/flutter-tizen).
- LG TVs with webOS, through [flutter-webos](https://github.com/lg-flutter-webos/flutter-webos).
- `durationEstimated`, in the state and as a stream, tells that the duration is a guess from the bitrate.

**Changed**
- Flutter 3.38.10 is the minimum, instead of 3.41.
- The duration comes from `Media.waveformDurationHint` when the file only allows a guess.
- A track that repeats keeps its waveform and its loudness scan.
- On the web, a pause from the browser or from a call follows `MediaSession.interruptionPolicy`.
- libmpv is now [libmpv-r24](https://github.com/ales-drnz/mpv_audio_kit/releases/tag/libmpv-r24).

## [0.6.4] - 8-11-2026

**Added**
- Android TV, Google TV and Fire TV are supported, with the media keys of the remote.
- `MpvAudioKit.passthroughCodecs()` tells which of AC3, E-AC3 and DTS the HDMI output takes.

**Changed**
- libmpv is now [libmpv-r23](https://github.com/ales-drnz/mpv_audio_kit/releases/tag/libmpv-r23).

**Fixed**
- `openAll` with an index shows the right playlist at once, without the track that played before.
- On Android 7 and 8, the media keys of a remote or headset reach the player.
- On Android, E-AC3 passthrough opens the output at the right rate.
- On the web, disposing a player no longer holds the page for a moment.

## [0.6.3] - 5-11-2026

**Contributions**
- [@erikjara](https://github.com/erikjara) asked for tvOS and added it, here and in the libmpv build ([#30](https://github.com/ales-drnz/mpv_audio_kit/issues/30), [#31](https://github.com/ales-drnz/mpv_audio_kit/pull/31), [libmpv-scripts#3](https://github.com/ales-drnz/libmpv-scripts/pull/3)).

**Added**
- tvOS, through [flutter-tvos](https://fluttertv.dev).

**Changed**
- libmpv is now [libmpv-r22](https://github.com/ales-drnz/mpv_audio_kit/releases/tag/libmpv-r22).

**Fixed**
- A pause in the last moment of a track keeps the rest, and `play()` goes on instead of starting the track again.

## [0.6.2] - 5-11-2026

**Changed**
- On the web, the cache starts at 64 MiB ahead and 16 MiB behind, instead of 150 and 50.
- On the web, `setAudioSampleRate` throws when the browser refuses the rate.
- `withTaps`, `withVoices` and `withTransferPoints` throw `ArgumentError` for an empty list. See [MIGRATION.md](MIGRATION.md).
- libmpv is now [libmpv-r21](https://github.com/ales-drnz/mpv_audio_kit/releases/tag/libmpv-r21).

**Fixed**
- A slow audio output no longer freezes the UI while the next track opens.
- Header values and passwords in a URL stay out of logs and errors.
- On the web, a page without the needed headers fails with an error that names them.
- On the web, the sound survives a Hot Restart, a refused sample rate and a pause from the browser.
- On Android, a pause during a call stays a pause when the call ends.

## [0.6.1] - 2-11-2026

**Changed**
- Only the documentation changed.

## [0.6.0] - 2-11-2026

**Contributions**
- [@2697a](https://github.com/2697a) asked for Flutter Web ([#26](https://github.com/ales-drnz/mpv_audio_kit/issues/26)).
- [@erikjara](https://github.com/erikjara) reported that the waveform of some HTTP streams never filled ([#29](https://github.com/ales-drnz/mpv_audio_kit/issues/29)).

**Breaking**
- `RubberbandEffect` and its enums are gone, because the bundled libmpv is now LGPL instead of GPL.
- `Hook` has a new case, `prefetch`, which runs when the next track opens ahead of time.
- Only one Flutter engine of an app can hold the media session, and `setMediaSession` throws in the others.
- Flutter 3.41 is the minimum. See [MIGRATION.md](MIGRATION.md).

**Added**
- The player runs in the browser, with effects, waveform and media session.
- `MpvAudioKit.unsupportedReason` tells what a page lacks, and `needsUserGesture` whether the browser waits for a tap before it plays.
- `Media.fromBlob` plays a file that the user picks in the browser.
- `Media.waveformDurationHint` gives the length of a stream that does not tell its own.
- `endFile` carries the track that ended, where it stopped, and whether a read error cut it short.
- `showLicensePage` lists the licences of the bundled libmpv.

**Changed**
- libmpv is now [libmpv-r20](https://github.com/ales-drnz/mpv_audio_kit/releases/tag/libmpv-r20).

**Fixed**
- HTTP tracks recover from a dropped connection instead of ending early.
- `playing` and the media session no longer stay idle after a gapless change of track.
- Effects changed live keep their values through a seek, a loop and the next track.
- On Android, playback resumes when a call ends, and covers from `content://` show again.

## [0.5.3] - 22-10-2026

**Contributions**
- [@erikjara](https://github.com/erikjara) reported that the waveform of an HTTP file was not marked as partial, and fixed it ([#28](https://github.com/ales-drnz/mpv_audio_kit/issues/28), [libmpv-scripts#1](https://github.com/ales-drnz/libmpv-scripts/pull/1)).

**Changed**
- libmpv is now [libmpv-r19](https://github.com/ales-drnz/mpv_audio_kit/releases/tag/libmpv-r19).

**Fixed**
- The waveform of an HTTP file says that it is still being decoded until it is complete, like the one of a local file.

## [0.5.2] - 19-10-2026

**Contributions**
- [@erikjara](https://github.com/erikjara) reported that the cleanup after a Hot Restart failed on iOS ([#24](https://github.com/ales-drnz/mpv_audio_kit/issues/24)).

**Breaking**
- `setSystemVolume`, `addAudioTrack`, `removeAudioTrack` and effects throw for a value that is refused.
- `openAll` adds nothing if one of its tracks is refused.
- An A-B loop ends with the track it was set on.
- A resume point no longer saves the effects.
- On Android, playback stops when its Flutter engine is destroyed.
- `PlayerApi` has a new member, `insert`. See [MIGRATION.md](MIGRATION.md).

**Added**
- `Media.start` and `Media.end` play a part of a file.
- `insert` puts a track at any position of the queue.
- `clearPlaylist(keepCurrent: true)` empties the queue and keeps the current track playing.

**Changed**
- A paused or stopped player no longer does work for `stream.fft`, `stream.pcm` and the taps.
- libmpv is now [libmpv-r18](https://github.com/ales-drnz/mpv_audio_kit/releases/tag/libmpv-r18).

**Fixed**
- `openAll` with thousands of tracks no longer loses some on a busy device.
- A `pause()` right after `play()` or `jump()` is no longer undone.
- A source resolver that gives a new URL each time no longer breaks gapless playback.
- `setAudioSpdif` passthrough works, and https tracks play through `setHttpProxy`.
- `dispose()` no longer blocks the UI.
- On Android, a call no longer restarts a track that the user had paused.

## [0.5.1] - 15-10-2026

**Added**
- The variants of `MediaSessionArtwork`, `Track` and `Channels` are exported, so you can `switch` over them.

**Changed**
- `openAll` loads 5000 tracks in about 0.2 seconds instead of 40.
- `completed` turns true when the end of the last track is heard, not a moment before.
- A finished waveform or loudness scan is reused when you come back to the track.
- libmpv is now [libmpv-r17](https://github.com/ales-drnz/mpv_audio_kit/releases/tag/libmpv-r17).

**Fixed**
- `playbackState` no longer flashes `idle` while a track loads.
- `playWhenReady` is right after a load that fails, and after a `play()` with nothing loaded.
- `stop()` after a failed load empties the playlist.
- A ReplayGain tag of 0 dB is no longer read as missing.

## [0.5.0] - 14-10-2026

**Contributions**
- [@erikjara](https://github.com/erikjara) reported that the waveform downloaded a remote file a second time ([#22](https://github.com/ales-drnz/mpv_audio_kit/issues/22)).
- [@jacoplane](https://github.com/jacoplane) reported that a file without tags kept the `metadata` of the previous one ([#25](https://github.com/ales-drnz/mpv_audio_kit/issues/25)).
- [@2697a](https://github.com/2697a) asked for a way to play raw PCM while it arrives, such as generated speech ([#27](https://github.com/ales-drnz/mpv_audio_kit/issues/27)).

**Breaking**
- Audio effects are a `List<AudioEffect>` that you order as you like, instead of the `AudioEffects` bundle.
- Calls that fail throw a `PlayerException`, and an index or a value out of range throws `RangeError`.
- `next()` and `previous()` return `false` when there is no track to go to.
- State streams give the current value first, then the changes.
- Several types and streams have new names.
- `setSpectrum`, `updateSpectrum` and `setLogLevel` are synchronous.
- Dart 3.10 and Flutter 3.38 are the minimum, with Flutter 3.47.4 to build for iOS. See [MIGRATION.md](MIGRATION.md).

**Added**
- `openPcmStream` plays raw PCM as it arrives, with no file or local server.
- A Dart build hook downloads and bundles libmpv.

**Changed**
- On Linux, the package needs only ALSA and glibc 2.31, and no longer uses the libmpv of the system.
- On Linux and Android, an app can use media_kit and this package together.
- libmpv is now [libmpv-r16](https://github.com/ales-drnz/mpv_audio_kit/releases/tag/libmpv-r16).

**Fixed**
- The state no longer keeps the values of the previous file after a stop, or when a track has no tags.
- `play()` at the end of the queue starts the last track again, instead of playing silence.
- The waveform of an HTTP file played from its start no longer downloads it twice.
- Tracks with the same URL keep their own `Media` and `extras`.
- Changing the effects near the end of a track no longer stops it.

## [0.4.9] - 10-10-2026

**Contributions**
- [@erikjara](https://github.com/erikjara) reported that the cover and the waveform of the next track arrived before `state.playlist` moved to it ([#21](https://github.com/ales-drnz/mpv_audio_kit/issues/21)).
- [@doodlezucc](https://github.com/doodlezucc) reported that a `Media` opened from a `file://` URL lost its `extras` ([#23](https://github.com/ales-drnz/mpv_audio_kit/issues/23)).

**Changed**
- On Android, the build stops if libmpv cannot be downloaded, instead of making an app that cannot play.
- libmpv is now [libmpv-r15](https://github.com/ales-drnz/mpv_audio_kit/releases/tag/libmpv-r15).

**Fixed**
- `state.playlist` names the new track before its cover and waveform arrive.
- A `Media` opened from a `file://` URL keeps its `extras`.
- A remote cover that fails to download is tried again.
- Small effect values, such as `0.0014`, are no longer rounded.
- On Android, next and previous work from headsets and from the notification.
- On Windows, `dispose()` no longer crashes the app.

## [0.4.8] - 24-09-2026

**Contributions**
- [@erikjara](https://github.com/erikjara) reported that the waveform ignored the TLS and header options of the player ([#19](https://github.com/ales-drnz/mpv_audio_kit/issues/19)), and asked for the RMS ([#20](https://github.com/ales-drnz/mpv_audio_kit/issues/20)).

**Added**
- `WaveformData.rms` gives the average level of each bin, for masters so loud that every peak is at the top.

**Changed**
- libmpv is now [libmpv-r14](https://github.com/ales-drnz/mpv_audio_kit/releases/tag/libmpv-r14).

**Fixed**
- The waveform and the loudness scan open a remote file with the same headers and certificate checks as playback.
- Changing track while the waveform is decoding no longer crashes the app.
- On Android and Windows, the system no longer sees the URL of a remote cover.
- On Android, a headset key pressed with the app closed no longer gets the app killed.
- On iOS, the sound comes back after an interruption.

## [0.4.7] - 23-09-2026

**Contributions**
- [@erikjara](https://github.com/erikjara) reported that URLs with credentials reached the media session ([#18](https://github.com/ales-drnz/mpv_audio_kit/issues/18)).

**Fixed**
- The system media controls no longer show the credentials of a stream URL.
- On Linux, network URLs are no longer published to the desktop.

## [0.4.6] - 18-09-2026

**Contributions**
- [@xiaobaimc](https://github.com/xiaobaimc) found the cause of the crash on Windows and fixed it ([#17](https://github.com/ales-drnz/mpv_audio_kit/pull/17)).

**Fixed**
- On Windows, apps no longer crash now and then as they close.

## [0.4.5] - 22-08-2026

**Contributions**
- [@visionxStudio](https://github.com/visionxStudio) reported the crash on Android 10 ([#16](https://github.com/ales-drnz/mpv_audio_kit/issues/16)).

**Changed**
- libmpv is now [libmpv-r13](https://github.com/ales-drnz/mpv_audio_kit/releases/tag/libmpv-r13).

**Fixed**
- On Android 7 to 10, apps no longer crash as they start.

## [0.4.4] - 3-08-2026

**Changed**
- `openAll` starts at the track you ask for, without loading the first one for a moment.
- `Playlist.index` can be `-1` while no track is active yet.

**Fixed**
- The playlist index stays on the current track when you move it.

## [0.4.3] - 3-08-2026

**Contributions**
- [@yhsj0919](https://github.com/yhsj0919) asked for a way to resolve URLs at the moment they play ([#15](https://github.com/ales-drnz/mpv_audio_kit/issues/15)).

**Added**
- `setSourceResolver` gives each track a fresh URL right before it opens, for links that expire.

**Fixed**
- A track opened right after the previous one finished no longer starts paused.

## [0.4.2] - 18-06-2026

**Contributions**
- [@xiaobaimc](https://github.com/xiaobaimc) reported the stutter on Windows and helped to find its cause ([#12](https://github.com/ales-drnz/mpv_audio_kit/issues/12)).

**Changed**
- libmpv is now [libmpv-r12](https://github.com/ales-drnz/mpv_audio_kit/releases/tag/libmpv-r12).

**Fixed**
- On Windows, the UI no longer stutters or drops frames.

## [0.4.1] - 17-06-2026

**Fixed**
- After a Hot Restart, the player of the previous run no longer keeps playing.
- A `Player` that is dropped without `dispose()` releases its audio engine.

## [0.4.0] - 16-06-2026

**Breaking**
- The effects of `AudioEffects` are `null` until you set them.
- `setDemuxer` replaces three separate setters for the buffer.

**Added**
- `stream.loudness` measures a whole track, so that you can play every track at the same volume.
- `stream.loudnessMeter` measures the loudness of what is playing.
- `setHlsBitrate`, `setCookies` and `setHttpProxy` can be changed while the player runs.
- `getRawPropertyNode` reads a structured mpv property as Dart maps and lists.

**Changed**
- Moving an equaliser or compressor slider no longer interrupts the sound.
- `seek`, `jump`, `move`, `remove` and `open` throw when mpv refuses them.
- Among calls to `open`, `stop` and `clearPlaylist` in quick succession, the last one wins.
- libmpv is now [libmpv-r11](https://github.com/ales-drnz/mpv_audio_kit/releases/tag/libmpv-r11).

**Fixed**
- The UI no longer freezes while a Bluetooth speaker or a receiver wakes up.
- Radio stations with badly encoded names no longer freeze the state.
- `completed` no longer turns true for a moment between gapless tracks.
- Disposing a player while it starts no longer leaks it or risks a crash.

## [0.3.6] - 9-06-2026

**Changed**
- libmpv is now [libmpv-r10](https://github.com/ales-drnz/mpv_audio_kit/releases/tag/libmpv-r10).

**Fixed**
- On iOS and macOS, the bundled libmpv is signed with the right identifier.

## [0.3.5] - 9-06-2026

**Breaking**
- The `headphone` effect is gone, because it could not work.
- `chorus`, `pan`, `channelmap`, `aeval` and `arnndn` require the values they cannot do without.

**Added**
- The `aintegral` and `asetrate` effects.

**Changed**
- The bundled libmpv is 50 to 65% smaller.
- libmpv is now [libmpv-r9](https://github.com/ales-drnz/mpv_audio_kit/releases/tag/libmpv-r9).

## [0.3.4] - 8-06-2026

**Fixed**
- The app no longer hangs as it closes when a `Player` was not disposed.
- `dispose()` is faster, and no longer risks a crash.

## [0.3.3] - 7-06-2026

**Contributions**
- [@ketanchoyal](https://github.com/ketanchoyal) added `MediaSession.autoApplyPlaylistNavigation`, to handle the next and previous buttons yourself ([#11](https://github.com/ales-drnz/mpv_audio_kit/pull/11)).

**Breaking**
- `MpvTrack.demuxDuration`, `Spdif.aac` and `Spdif.mp3`, which never worked, are gone.

**Added**
- `openPlaylistFile` opens `.m3u`, `.m3u8`, `.pls` and `.cue` playlists.
- `writeResumeConfig` saves the position in a file, so that an audiobook goes on from there.
- `addAudioTrack` and `removeAudioTrack` add a dub or a commentary from another file.
- `seekToPercent` and `revertSeek`, and an `exact` option for `seek`.
- `stream.demuxerCacheState` tells which parts of a stream are buffered.
- `setSystemVolume` and `setSystemMute` control the app in the mixer of the system.
- `nextPlaylist`, `previousPlaylist`, and a `force` option for `next` and `previous`.
- `CacheSettings.pauseInitial` fills the cache before playback starts.

**Fixed**
- Playback goes on in silence when the audio device cannot be opened, instead of failing.

## [0.3.2] - 5-06-2026

**Fixed**
- On Windows, the media controls show covers from `file://` URLs.

## [0.3.1] - 5-06-2026

**Fixed**
- On macOS, the podspec points at the right libmpv.

## [0.3.0] - 5-06-2026

**Added**
- `setMediaSession` shows the current track in the media controls of the system, such as the lock screen, and handles their buttons.
- `stream.mediaSessionCommands` tells your app which buttons were pressed.
- `playWhenReady` tells what the user asked for, play or pause, even while a track loads.
- `setChapters` gives a track its own chapters.
- `setLogLevel` changes how much the engine logs.
- `stream.waveform` fills in as playback goes on, for streams that cannot be decoded ahead.
- `stream.prefetchCacheDuration` tells how much of the next track is ready.
- `Media.httpChunkSize` asks for a file in pieces, for servers that slow down a long request.
- `Media.demuxerLavfOptions` sets FFmpeg options for one track.

**Changed**
- `setRawProperty` refuses `pause`. Use `play()` and `pause()`.
- libmpv is now [libmpv-r8](https://github.com/ales-drnz/mpv_audio_kit/releases/tag/libmpv-r8).

**Fixed**
- The play button goes back to "play" when the last track ends, or when a track fails to open.
- `audioOutputState` reports `failed` when the audio output cannot start.
- `setAudioDriver('auto')` works.

## [0.2.3] - 25-05-2026

**Changed**
- Only the documentation changed.

## [0.2.2] - 23-05-2026

**Breaking**
- Six measurements of `Ebur128Settings`, such as `integrated` and `true_peak`, are no longer settings, because FFmpeg only lets you read them.

**Added**
- `AevalSettings` and `AformatSettings` have typed parameters.
- About 116 more effect parameters have a minimum and a maximum.

**Fixed**
- `compand`, `aiir`, `firequalizer` and similar effects start from the defaults of FFmpeg instead of empty values.

## [0.2.1] - 21-05-2026

**Changed**
- Only the README changed.

## [0.2.0] - 21-05-2026

**Breaking**
- The frames for visualisers moved from `stream.spectrum` to `stream.fft`, and `stream.spectrum` now gives the settings.

**Added**
- `stream.waveform` gives the shape of a whole track, to draw it at once.
- `stream.tap` gives the audio before or after a single effect.
- `BandProcessor` turns that audio into the bands of a spectrum.
- Every effect parameter has its minimum, maximum and default as constants.
- Typed models for effects with complex settings, such as `compand` and `anequalizer`.
- `SpectrumSettings.overlapFactor` makes a visualiser smoother.

**Changed**
- The default range of the spectrum is -100 to -30 dB.
- 32-bit Android, Intel Macs and the Intel iOS Simulator are supported again.
- libmpv is now [libmpv-r7](https://github.com/ales-drnz/mpv_audio_kit/releases/tag/libmpv-r7).

**Fixed**
- Effect values that contain `:`, `=`, `,` or `|` are accepted.

## [0.1.3] - 9-05-2026

**Fixed**
- Hot Restart no longer hangs while a `Player` is alive.

## [0.1.2] - 7-05-2026

**Changed**
- `Player()` returns at once, and does its heavy work in the background.
- An idle player uses less of the processor.

**Fixed**
- `Media.httpHeaders` refuses values that would corrupt the request.
- The first HTTPS track added to a new player no longer starts before the certificates are ready.
- A `Player` that is dropped without `dispose()` can no longer crash the app.

## [0.1.1] - 6-05-2026

**Changed**
- `setVolume`, `setRate`, `setPitch`, `setVolumeMax` and `SpectrumSettings` refuse invalid values at once.
- libmpv is now [libmpv-r6](https://github.com/ales-drnz/mpv_audio_kit/releases/tag/libmpv-r6).

**Fixed**
- `Media.httpHeaders` are sent for every track, the first one included.
- `replace()` on the current track no longer interrupts playback.
- `setNetworkTimeout` accepts less than a second.
- `setTlsCaFile('')` goes back to the built-in certificates instead of turning the checks off.
- The position and the chapters of the previous track no longer show on the next one.
- On iOS and macOS, HTTPS works as on the other platforms.

## [0.1.0] - 5-05-2026

**Breaking**
- Effects, ReplayGain and the cache are each set with one object instead of many setters.
- Modes, formats, tracks and hooks are enums and classes instead of strings.
- `openPlaylist` is now `openAll`.
- Setters throw `MpvException` when mpv refuses a value.
- `setAudioDisplay` and `setImageDisplayDuration` are gone.
- iOS 15 and macOS 12 are the minimum.

**Added**
- `AudioEffects`, with an equaliser, a compressor, loudness, pitch, tempo and many more.
- A-B loops and chapters.
- `stream.playbackState` tells in one value whether the player is loading, playing, paused or done.
- `stream.spectrum` and `stream.pcm` for visualisers.
- `setTlsCaFile` sets your own certificates.
- `state.coverArt` holds the cover inside the file.
- Linux and Windows on arm64.

**Changed**
- The bundled libmpv is about 55% smaller.
- libmpv is now [libmpv-r5](https://github.com/ales-drnz/mpv_audio_kit/releases/tag/libmpv-r5).

**Fixed**
- HTTPS works on Android.
- HTTP headers of one track are no longer sent for the next.
- `dispose()` takes milliseconds instead of two seconds.

## [0.0.9] - 27-04-2026

**Fixed**
- `stream.playing`, `stream.buffering` and `stream.completed` always agree with `state`.
- `openPlaylist` with an index past the end starts at the last track instead of doing nothing.
- Disposing the player while a track opens no longer crashes on Android.

## [0.0.8] - 24-04-2026

**Added**
- `stream.prefetchState` tells whether the next track is ready.
- `stream.seekCompleted` fires when a seek has finished.

**Changed**
- The `on_load` hook also runs for a track that opens ahead of time.
- libmpv is now [libmpv-r4](https://github.com/ales-drnz/mpv_audio_kit/releases/tag/libmpv-r4).

**Fixed**
- The position no longer jumps to zero during a seek.
- DASH and fragmented MP4 streams no longer click between segments.

## [0.0.7] - 12-04-2026

**Changed**
- `setAudioFormat` goes back to the default with `"no"` or `""`, without restarting the player.
- libmpv is now [libmpv-r3](https://github.com/ales-drnz/mpv_audio_kit/releases/tag/libmpv-r3).

## [0.0.6] - 8-04-2026

**Breaking**
- `stream.error` gives typed errors instead of strings.

**Added**
- `smb2://` plays files from Samba and Windows shares.
- `stream.endFile` tells how each file ended.
- `stream.pausedForCache` and `stream.demuxerViaNetwork` follow the network.
- `registerHook` has a `timeout`.

**Changed**
- libmpv is now [libmpv-r2](https://github.com/ales-drnz/mpv_audio_kit/releases/tag/libmpv-r2).

## [0.0.5+1] - 30-03-2026

**Changed**
- Only the README changed.

## [0.0.5] - 24-03-2026

**Added**
- `registerHook`, `continueHook` and `stream.hook` let your app step in while mpv opens a file.

## [0.0.4] - 23-03-2026

**Added**
- `setAudioDisplay`, `setCoverArtAuto` and `setImageDisplayDuration` configure cover art.

**Changed**
- Jumping to a track of the playlist starts it.

## [0.0.3+2] - 21-03-2026

**Fixed**
- Small fixes.

## [0.0.3+1] - 21-03-2026

**Changed**
- The libmpv releases have version numbers of their own, starting from [libmpv-r1](https://github.com/ales-drnz/mpv_audio_kit/releases/tag/libmpv-r1).

## [0.0.3] - 21-03-2026

**Changed**
- On Linux, Ubuntu 24.04 is the minimum.

## [0.0.2+3] - 20-03-2026

**Fixed**
- On Linux, ALSA, PipeWire and PulseAudio work without anything else to install.

## [0.0.2+2] - 18-03-2026

**Changed**
- Only internal files changed.

## [0.0.2+1] - 17-03-2026

**Fixed**
- Small fixes.

## [0.0.2] - 17-03-2026

**Fixed**
- Minor fixes to the audio engine.

## [0.0.1+9] - 16-03-2026

**Changed**
- On iOS, the `audiounit` driver is back next to `avfoundation`, and both work with `audio_service`.

## [0.0.1+8] - 16-03-2026

**Changed**
- On iOS, the `audiounit` driver is gone, so that the system controls work with `audio_service`.

## [0.0.1+7] - 16-03-2026

**Fixed**
- The macOS libraries build again.

## [0.0.1+6] - 15-03-2026

**Fixed**
- A bug in shuffle.

## [0.0.1+5] - 15-03-2026

**Fixed**
- Small fixes.

## [0.0.1+4] - 15-03-2026

**Fixed**
- Small fixes.

## [0.0.1+3] - 15-03-2026

**Fixed**
- Small fixes.

## [0.0.1+2] - 15-03-2026

**Fixed**
- Small fixes.

## [0.0.1+1] - 15-03-2026

**Added**
- Swift Package Manager support for iOS and macOS.

## [0.0.1] - 15-03-2026

**Added**
- Initial release, on mpv 0.41, for iOS, Android, macOS, Windows and Linux.
