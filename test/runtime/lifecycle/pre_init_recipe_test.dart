// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

// Verifies the audio-only pre-init recipe is actually applied to the real
// libmpv after construction — reading each option back from the binary, not
// from Dart state. Guards against a future mpv version renaming/dropping one
// of these (the option read would return null and fail loudly).

@TestOn('mac-os || linux || windows')
library;

import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:mpv_audio_kit/src/backend/backend.dart';
import 'package:test/test.dart';

import '../../_helpers/setter_test_helpers.dart';

void main() {
  runtimeSuite(() {
    group('pre-init recipe applied to real libmpv', () {
      late Player player;
      setUpAll(() async => player = await buildPlayer());
      tearDownAll(() => player.dispose());

      test('audio-only hardening options took effect', () async {
        // The headline of fix #5: a failed audio-device open falls back to the
        // null AO instead of hard-failing. The whole point is that this is set
        // BEFORE the first (lazy) AO open, which only the pre-init recipe can do.
        expect(
          await player.getRawProperty('audio-fallback-to-null'),
          'yes',
          reason: 'audio-fallback-to-null must be enabled at init (#5)',
        );

        // A few other load-bearing recipe entries, as a recipe-wide guard.
        expect(await player.getRawProperty('vid'), 'no');
        expect(await player.getRawProperty('keep-open'), 'yes');
        expect(await player.getRawProperty('idle'), 'yes');
      }, timeout: const Timeout(Duration(seconds: 15)));
    });

    // The "music" media role is on by default on Android, as mpv-android
    // and mpv_studio set it: the output tags its content type as music.
    // The host is Android by dart:io, which the test stands in for.
    group('the media role', () {
      test('on at init on Android', () async {
        debugHostIsAndroidOverride = true;
        addTearDown(() => debugHostIsAndroidOverride = null);
        final player = await buildPlayer();
        addTearDown(player.dispose);
        expect(await player.getRawProperty('audio-set-media-role'), 'yes');
        await waitUntil(() => player.state.settings.audioMediaRole);
      }, timeout: const Timeout(Duration(seconds: 15)));

      test('the state says on from the start on Android', () async {
        debugHostIsAndroidOverride = true;
        addTearDown(() => debugHostIsAndroidOverride = null);
        final player = Player();
        addTearDown(player.dispose);
        // Before mpv reports: the state starts with mpv's value.
        expect(player.state.settings.audioMediaRole, isTrue);
        await player.initialized;
      }, timeout: const Timeout(Duration(seconds: 15)));

      test('off at init elsewhere', () async {
        debugHostIsAndroidOverride = false;
        addTearDown(() => debugHostIsAndroidOverride = null);
        final player = await buildPlayer();
        addTearDown(player.dispose);
        expect(await player.getRawProperty('audio-set-media-role'), 'no');
        expect(player.state.settings.audioMediaRole, isFalse);
      }, timeout: const Timeout(Duration(seconds: 15)));
    });

    // A phone, a tablet or a TV starts with a demuxer cache of 64 MiB
    // ahead and 16 MiB behind, as the web: with mpv's 150 and 50 an Android
    // app in the background holds about 326 MB, with 64 and 16 about 176
    // (_audit/r1-cache-ram-android.md). The desktop keeps mpv's values.
    group('the demuxer cache', () {
      const mib = 1024 * 1024;

      test('64 and 16 MiB at init on a phone or a TV', () async {
        debugHostIsPhoneOrTvOverride = true;
        addTearDown(() => debugHostIsPhoneOrTvOverride = null);
        final player = await buildPlayer();
        addTearDown(player.dispose);
        // Read from mpv: the state starts at these values anyway.
        expect(await player.getRawProperty('demuxer-max-bytes'), '${64 * mib}');
        expect(
          await player.getRawProperty('demuxer-max-back-bytes'),
          '${16 * mib}',
        );
      }, timeout: const Timeout(Duration(seconds: 15)));

      test(
        'the state says 64 and 16 MiB from the start on a phone or a TV',
        () async {
          debugHostIsPhoneOrTvOverride = true;
          addTearDown(() => debugHostIsPhoneOrTvOverride = null);
          final player = Player();
          addTearDown(player.dispose);
          // Before mpv reports: a copyWith of this state keeps the cache.
          expect(player.state.settings.demuxer.maxBytes, 64 * mib);
          expect(player.state.settings.demuxer.maxBackBytes, 16 * mib);
          await player.initialized;
        },
        timeout: const Timeout(Duration(seconds: 15)),
      );

      test('mpv\'s 150 and 50 MiB elsewhere', () async {
        debugHostIsPhoneOrTvOverride = false;
        addTearDown(() => debugHostIsPhoneOrTvOverride = null);
        final player = await buildPlayer();
        addTearDown(player.dispose);
        // Read from mpv: the state starts at these values anyway.
        expect(
          await player.getRawProperty('demuxer-max-bytes'),
          '${150 * mib}',
        );
        expect(
          await player.getRawProperty('demuxer-max-back-bytes'),
          '${50 * mib}',
        );
      }, timeout: const Timeout(Duration(seconds: 15)));

      test('setDemuxer still changes it on a phone or a TV', () async {
        debugHostIsPhoneOrTvOverride = true;
        addTearDown(() => debugHostIsPhoneOrTvOverride = null);
        final player = await buildPlayer();
        addTearDown(player.dispose);
        // Its defaults are mpv's 150 and 50 MiB. Read from mpv: the state
        // takes them before the write.
        await player.setDemuxer(const DemuxerSettings());
        expect(
          await player.getRawProperty('demuxer-max-bytes'),
          '${150 * mib}',
        );
        expect(
          await player.getRawProperty('demuxer-max-back-bytes'),
          '${50 * mib}',
        );
      }, timeout: const Timeout(Duration(seconds: 15)));
    });
  });
}
