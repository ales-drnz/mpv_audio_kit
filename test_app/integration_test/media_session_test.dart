// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.
//
// End-to-end media-session test on the REAL OS. Runs the full path —
// Dart `Player` → `MediaSessionController` → method channel → native
// plugin → the OS media session — then reads the OS-facing state back
// through a native debug probe. A green run means the running app
// publishes exactly this state to the OS — there is no "different world"
// between the tests and the app.
//
// Two platform-gated groups share this file:
//  - Apple (iOS / macOS): `MediaSessionPlugin` → `MPNowPlayingInfoCenter`,
//    read back via `debugNowPlayingInfo`.
//  - Android, Windows and Linux, read back via `debugMediaSessionState`:
//    `MediaSessionManager` → Media3 `MediaSession` / `SimpleBasePlayer`,
//    the SMTC renderer and the MPRIS server. linux_mpris_test and
//    windows_smtc_test read what the OS itself holds.
//
// Embedded cover art is not asserted (except on macOS): it depends on the
// platform's libmpv build, while title, artist, album, duration and state
// come from standard mpv properties. The file:// cover of extras['art'] is
// asserted on Android, Windows and Linux.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';

import '_helpers/asset_fixture.dart';
import '_helpers/cover_file.dart';
import '_helpers/session_probe.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    MpvAudioKit.ensureInitialized(hotRestartCleanup: false);
  });

  // The probe (`debugNowPlayingInfo`) and MPNowPlayingInfoCenter only
  // exist in the Apple plugin; `debugMediaSessionState` + the Media3
  // session live in the Android plugin.
  final isApple = Platform.isIOS || Platform.isMacOS;
  // Android (Media3), Windows (SMTC), and Linux (MPRIS2) expose an identical
  // `debugMediaSessionState` probe and assert the same way, so they share one
  // group below.
  final isProbePlatform =
      Platform.isAndroid || Platform.isWindows || Platform.isLinux;

  group('media session — real OS Now Playing', () {
    late Player player;
    late String fixture;

    setUp(() async {
      // ~3s, seekable — long enough for a real seek that doesn't race EOF.
      fixture = await materializeFixture('with_chapters.mka');
      player = Player(
        configuration: const PlayerConfiguration(logLevel: LogLevel.off),
      );
      // Null audio output — simulators expose no real device.
      await player.setRawProperty('ao', 'null');
    });

    tearDown(() async {
      await player.setMediaSession(null);
      await player.stop();
      await player.dispose();
    });

    testWidgets('enable publishes overridden metadata to the OS', (_) async {
      await player.open(Media(fixture), play: false);
      await player.stream.duration
          .firstWhere((d) => d.inMilliseconds > 2500)
          .timeout(const Duration(seconds: 10));

      await player.setMediaSession(
        const MediaSession(
          title: 'E2E Title',
          artist: 'E2E Artist',
          album: 'E2E Album',
        ),
      );

      final np = await pumpUntil((s) => s['title'] == 'E2E Title');
      expect(np['artist'], 'E2E Artist');
      expect(np['album'], 'E2E Album');
      expect(
        (np['duration'] as num?)?.toDouble(),
        greaterThan(2.5),
        reason: 'duration must reach the OS, got ${np['duration']}',
      );
      // autoPlay:false + opened paused → core-idle true → paused.
      expect(np['playbackState'], 'paused');
    }, skip: !isApple);

    testWidgets('example flow: setMediaSession BEFORE play, derive from file', (
      _,
    ) async {
      // Mirrors the example app EXACTLY: enable the session at startup
      // (no media yet), THEN open + autoplay a real tagged m4a
      // (title/artist/album tags + embedded cover + 2s).
      final tagged = await materializeFixture('tagged.m4a');
      // The track lasts 2 s: looped, so that a slow machine does not find it
      // ended.
      await player.setLoop(Loop.file);
      await player.setMediaSession(const MediaSession()); // enable FIRST
      await player.open(Media(tagged), play: true); // then autoplay
      await player.stream.playing
          .firstWhere((p) => p)
          .timeout(const Duration(seconds: 10));
      // The title, the duration and the cover come in pushes of their own.
      final np = await pumpUntil(
        (s) =>
            s['title'] == 'Tagged Title' &&
            ((s['duration'] as num?) ?? 0) > 1.5 &&
            s['playbackState'] == 'playing' &&
            (!Platform.isMacOS || s['hasArtwork'] == true),
        timeout: const Duration(seconds: 10),
      );
      expect(np['title'], 'Tagged Title', reason: 'snapshot=$np');
      expect(
        (np['duration'] as num?)?.toDouble() ?? 0,
        greaterThan(1.5),
        reason: 'snapshot=$np',
      );
      expect(np['playbackState'], 'playing', reason: 'snapshot=$np');
      // Embedded cover art reaches the OS now-playing info on every
      // shipped platform; this suite asserts it on macOS only.
      if (Platform.isMacOS) {
        expect(np['hasArtwork'], true, reason: 'snapshot=$np');
      }
    }, skip: !isApple);

    testWidgets('play / pause round-trips to the OS playbackState + rate', (
      _,
    ) async {
      await player.open(Media(fixture), play: false);
      await player.stream.duration
          .firstWhere((d) => d.inMilliseconds > 2500)
          .timeout(const Duration(seconds: 10));
      await player.setMediaSession(const MediaSession(title: 'E2E'));
      await pumpUntil((s) => s['title'] == 'E2E');

      await player.play();
      await player.stream.playing
          .firstWhere((p) => p)
          .timeout(const Duration(seconds: 5));
      var np = await pumpUntil((s) => s['playbackState'] == 'playing');
      expect(
        (np['rate'] as num?)?.toDouble(),
        1.0,
        reason: 'playing must publish rate 1, got ${np['rate']}',
      );

      await player.pause();
      await player.stream.playing
          .firstWhere((p) => !p)
          .timeout(const Duration(seconds: 5));
      np = await pumpUntil((s) => s['playbackState'] == 'paused');
      expect(
        (np['rate'] as num?)?.toDouble(),
        0.0,
        reason: 'paused must publish rate 0, got ${np['rate']}',
      );
    }, skip: !isApple);

    testWidgets('seek moves the OS elapsed and keeps the play state', (
      _,
    ) async {
      await player.open(Media(fixture), play: false);
      await player.stream.duration
          .firstWhere((d) => d.inMilliseconds > 2500)
          .timeout(const Duration(seconds: 10));
      await player.setMediaSession(const MediaSession(title: 'E2E'));
      await pumpUntil((s) => s['title'] == 'E2E');

      await player.play();
      await player.stream.playing
          .firstWhere((p) => p)
          .timeout(const Duration(seconds: 5));
      await pumpUntil((s) => s['playbackState'] == 'playing');

      // seekCompleted is an event stream: subscribed before the seek, it
      // fires for this seek only. A position wait could be met by the
      // playback alone on a slow device.
      final landed = player.stream.seekCompleted.first.timeout(
        const Duration(seconds: 5),
      );
      await player.seek(const Duration(milliseconds: 1500));
      await landed;
      expect(
        player.state.playback.position.inMilliseconds,
        greaterThanOrEqualTo(1400),
      );

      // The settled OS state: elapsed moved to ~1.5s, and the play
      // state stayed playing — i.e. mpv's transient pause during the
      // seek did NOT leak to the OS — the published play state binds to
      // the playWhenReady intent axis, stable across seeks. The frame-level
      // proof of no-flicker is the Dart controller unit test; here we
      // assert the real settled end-to-end state.
      final np = await pumpUntil(
        (s) => ((s['elapsed'] as num?)?.toDouble() ?? 0) >= 1.4,
      );
      expect(
        np['playbackState'],
        'playing',
        reason: 'seek must not leave the OS paused, got ${np['playbackState']}',
      );
    }, skip: !isApple);

    testWidgets('disable clears the OS Now Playing entry', (_) async {
      await player.open(Media(fixture), play: false);
      await player.stream.duration
          .firstWhere((d) => d.inMilliseconds > 2500)
          .timeout(const Duration(seconds: 10));
      await player.setMediaSession(const MediaSession(title: 'E2E'));
      await pumpUntil((s) => s['title'] == 'E2E');

      await player.setMediaSession(null);
      final np = await pumpUntil((s) => s['playbackState'] == 'stopped');
      expect(
        np['title'],
        isNull,
        reason: 'disable must clear the title, got ${np['title']}',
      );
    }, skip: !isApple);
  });

  // Android (Media3 SimpleBasePlayer) + Windows (SMTC) + Linux (MPRIS2) share
  // this group: all read the real published state via `debugMediaSessionState`.
  // A green run proves the Dart Player → controller → channel → native session
  // path publishes exactly this. The Apple group above is separate (rate-0 on
  // pause, artwork specifics differ).
  group('media session — real OS session (Android / Windows / Linux)', () {
    late Player player;
    late String fixture;

    setUp(() async {
      fixture = await materializeFixture('with_chapters.mka');
      player = Player(
        configuration: const PlayerConfiguration(logLevel: LogLevel.off),
      );
      await player.setRawProperty('ao', 'null');
    });

    tearDown(() async {
      await player.setMediaSession(null);
      await player.stop();
      await player.dispose();
    });

    testWidgets('enable publishes overridden metadata to the session', (
      _,
    ) async {
      await player.open(Media(fixture), play: false);
      await player.stream.duration
          .firstWhere((d) => d.inMilliseconds > 2500)
          .timeout(const Duration(seconds: 10));

      await player.setMediaSession(
        const MediaSession(
          title: 'E2E Title',
          artist: 'E2E Artist',
          album: 'E2E Album',
        ),
      );

      final np = await pumpUntil(
        (s) => s['title'] == 'E2E Title',
        reader: readMediaSession,
      );
      expect(np['artist'], 'E2E Artist');
      expect(np['album'], 'E2E Album');
      expect(
        (np['durationMs'] as num?)?.toDouble(),
        greaterThan(2500),
        reason: 'duration must reach the session, got ${np['durationMs']}',
      );
      // open(play:false) → playWhenReady false → paused.
      expect(np['playbackState'], 'paused');
    }, skip: !isProbePlatform);

    testWidgets('example flow: setMediaSession BEFORE play, derive from file', (
      _,
    ) async {
      final tagged = await materializeFixture('tagged.m4a');
      // The track lasts 2 s: looped, so that a slow machine does not find it
      // ended.
      await player.setLoop(Loop.file);
      await player.setMediaSession(const MediaSession()); // enable FIRST
      await player.open(Media(tagged), play: true); // then autoplay
      await player.stream.playing
          .firstWhere((p) => p)
          .timeout(const Duration(seconds: 10));

      // The title and the duration come in pushes of their own.
      final np = await pumpUntil(
        (s) =>
            s['title'] == 'Tagged Title' &&
            ((s['durationMs'] as num?) ?? 0) > 1500 &&
            s['playbackState'] == 'playing',
        reader: readMediaSession,
      );
      expect(
        (np['durationMs'] as num?)?.toDouble() ?? 0,
        greaterThan(1500),
        reason: 'snapshot=$np',
      );
      expect(np['playbackState'], 'playing', reason: 'snapshot=$np');
    }, skip: !isProbePlatform);

    testWidgets('play / pause round-trips to the session playbackState', (
      _,
    ) async {
      await player.open(Media(fixture), play: false);
      await player.stream.duration
          .firstWhere((d) => d.inMilliseconds > 2500)
          .timeout(const Duration(seconds: 10));
      await player.setMediaSession(const MediaSession(title: 'E2E'));
      await pumpUntil((s) => s['title'] == 'E2E', reader: readMediaSession);

      await player.play();
      await player.stream.playing
          .firstWhere((p) => p)
          .timeout(const Duration(seconds: 5));
      final np = await pumpUntil(
        (s) => s['playbackState'] == 'playing',
        reader: readMediaSession,
      );
      expect(
        (np['rate'] as num?)?.toDouble(),
        1.0,
        reason: 'playing must publish rate 1, got ${np['rate']}',
      );

      await player.pause();
      await player.stream.playing
          .firstWhere((p) => !p)
          .timeout(const Duration(seconds: 5));
      // Android binds the OS button to the INTENT axis (playWhenReady);
      // playbackState flips to paused while the configured speed stays 1.
      await pumpUntil(
        (s) => s['playbackState'] == 'paused',
        reader: readMediaSession,
      );
    }, skip: !isProbePlatform);

    testWidgets('seek moves the session position and keeps the play state', (
      _,
    ) async {
      await player.open(Media(fixture), play: false);
      await player.stream.duration
          .firstWhere((d) => d.inMilliseconds > 2500)
          .timeout(const Duration(seconds: 10));
      await player.setMediaSession(const MediaSession(title: 'E2E'));
      await pumpUntil((s) => s['title'] == 'E2E', reader: readMediaSession);

      await player.play();
      await player.stream.playing
          .firstWhere((p) => p)
          .timeout(const Duration(seconds: 5));
      await pumpUntil(
        (s) => s['playbackState'] == 'playing',
        reader: readMediaSession,
      );

      // seekCompleted is an event stream: subscribed before the seek, it
      // fires for this seek only. A position wait could be met by the
      // playback alone on a slow device.
      final landed = player.stream.seekCompleted.first.timeout(
        const Duration(seconds: 5),
      );
      await player.seek(const Duration(milliseconds: 1500));
      await landed;
      expect(
        player.state.playback.position.inMilliseconds,
        greaterThanOrEqualTo(1400),
      );

      // The settled session: position moved to ~1.5s and the play state
      // stayed playing — mpv's transient seek-pause did NOT leak (intent axis).
      final np = await pumpUntil(
        (s) => ((s['positionMs'] as num?)?.toDouble() ?? 0) >= 1400,
        reader: readMediaSession,
      );
      expect(
        np['playbackState'],
        'playing',
        reason:
            'seek must not leave the session paused, '
            'got ${np['playbackState']}',
      );
    }, skip: !isProbePlatform);

    testWidgets('a file:// cover whose path is not ASCII reaches the session', (
      _,
    ) async {
      // with_chapters.mka has no cover of its own: the one shown is the
      // file of extras['art'], read by the package and sent as bytes.
      final fixture = await materializeFixture('with_chapters.mka');
      await player.setMediaSession(const MediaSession());
      await player.open(
        Media(fixture, extras: {'art': await coverFileUrl()}),
        play: false,
      );
      await pumpUntil((s) => s['hasArtwork'] == true, reader: readMediaSession);
    }, skip: !isProbePlatform);

    testWidgets('an android.resource:// cover is read by the ContentResolver', (
      _,
    ) async {
      // The launcher icon of the test app, a PNG: the package reads it
      // through the ContentResolver, as it reads a content:// cover, and
      // the session gets the bytes.
      final fixture = await materializeFixture('with_chapters.mka');
      await player.setMediaSession(
        MediaSession(
          artwork: MediaSessionArtwork.uri(
            Uri.parse(
              'android.resource://com.alesdrnz.mpv_audio_kit_test_app'
              '/mipmap/ic_launcher',
            ),
          ),
        ),
      );
      await player.open(Media(fixture), play: false);
      await pumpUntil((s) => s['hasArtwork'] == true, reader: readMediaSession);
    }, skip: !Platform.isAndroid);

    testWidgets('disable clears the session entry', (_) async {
      await player.open(Media(fixture), play: false);
      await player.stream.duration
          .firstWhere((d) => d.inMilliseconds > 2500)
          .timeout(const Duration(seconds: 10));
      await player.setMediaSession(const MediaSession(title: 'E2E'));
      await pumpUntil((s) => s['title'] == 'E2E', reader: readMediaSession);

      await player.setMediaSession(null);
      final np = await pumpUntil(
        (s) => s['playbackState'] == 'stopped',
        reader: readMediaSession,
      );
      expect(
        np['title'],
        isNull,
        reason: 'disable must clear the title, got ${np['title']}',
      );
    }, skip: !isProbePlatform);
  });
}
