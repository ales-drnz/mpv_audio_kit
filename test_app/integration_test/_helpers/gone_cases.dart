// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

// A track whose source stops in the middle, against the servers of
// gone_server.dart: the cases that run on every platform. The desktop hosts
// have more of them in test/runtime/network/gone_source_test.dart. Used by
// gone_source_test.dart beside this directory (phones, tvOS), by
// test/web/web_gone_test.dart and by the apps of the Tizen, webOS and OHOS
// workflows, so it needs neither dart:io nor a test framework: a case that
// fails throws.

import 'dart:async';

import 'package:mpv_audio_kit/mpv_audio_kit.dart';

/// One case, run on a new [Player] against the server at a base URL.
final class GoneCase {
  const GoneCase(
    this.name,
    this.first, {
    this.fresh,
    this.isRetry = true,
    this.release = 38,
  });

  final String name;

  /// The path of the source the track starts from, and the one the resolver
  /// gives later: `null` for an app with no resolver.
  final String first;
  final String? fresh;

  /// Whether the resolver is told that the first one is refused. Otherwise it
  /// is asked for the address, and gives another one of the same server.
  final bool isRetry;

  /// The libmpv-scripts release the case needs.
  final int release;

  /// Plays the track, then a short one after it, on [player], and throws when
  /// the track did not go on from where it stopped or, with no other source,
  /// did not tell why it ended.
  Future<void> run(Player player, String base) async {
    final asked = <bool>[];
    final errors = <PlayerError>[];
    final positions = <Duration>[];
    MpvFileEndedEvent? end;
    var toldFirst = false;
    var waited = false;
    final next = Completer<void>();
    // Once it ended the position starts over, a moment before the index moves.
    bool onTrack() =>
        player.state.playback.playlist.index == 0 &&
        end?.reason != MpvEndFileReason.eof;
    final subs = [
      player.stream.error.listen((e) {
        if (e is! LogError) errors.add(e);
      }),
      player.stream.networkWait.listen((w) {
        if (w.phase == NetworkWaitPhase.waiting) waited = true;
      }),
      player.stream.position.listen((p) {
        if (onTrack()) positions.add(p);
      }),
      player.stream.endFile.listen((e) {
        if (e.media?.uri == 'track://1' || e.media?.uri == '$base$first') {
          end = e;
        }
      }),
      player.stream.playlist.listen((p) {
        if (p.index != 1 || next.isCompleted) return;
        toldFirst = errors.any((e) => e is EndFileError);
        next.complete();
      }),
    ];
    String describe() =>
        '$name\nasked: $asked\nerrors: $errors\nend: $end\n'
        'wait: ${player.state.network.wait}\npositions: $positions';
    void check(bool ok, String what) {
      if (!ok) throw StateError('$what\n${describe()}');
    }

    try {
      await player.setRawProperty('ao', 'null');
      if (fresh case final fresh?) {
        await player.setSourceResolver((r) {
          if (r.media.uri != 'track://1') return null;
          asked.add(r.isRetry);
          if (isRetry) return '$base${r.isRetry ? fresh : first}';
          // The same server under its other name, once the track waits.
          return waited
              ? '${base.replaceFirst('127.0.0.1', 'localhost')}$fresh'
              : '$base$first';
        });
      }
      await player.openAll([
        Media(fresh == null ? '$base$first' : 'track://1'),
        Media('$base/file/1/next.wav'),
      ], play: true);
      // As long as the slowest emulator needs: nothing is measured.
      await next.future.timeout(
        const Duration(minutes: 3),
        onTimeout: () => check(false, 'the next track never came'),
      );
      if (fresh == null) {
        check(toldFirst, 'the next track played in silence');
        check(end?.reason == MpvEndFileReason.error, 'no error at its end');
        return;
      }
      check(!errors.any((e) => e is EndFileError), 'the track failed');
      check(end?.reason == MpvEndFileReason.eof, 'not played to its end');
      check(end?.readError == false, 'cut short');
      check(end?.skippedSegments == 0, 'segments left out');
      if (isRetry) {
        check(asked.length == 2 && !asked[0] && asked[1], 'asked once');
      } else {
        check(asked.length > 1 && !asked.contains(true), 'not refused');
      }
      for (var n = 1; n < positions.length; n++) {
        check(positions[n] >= positions[n - 1], 'the position went back');
      }
      check(
        positions.isNotEmpty && positions.last > const Duration(seconds: 6),
        'the rest was not played',
      );
    } finally {
      for (final sub in subs) {
        await sub.cancel();
      }
    }
  }
}

const goneCases = [
  GoneCase(
    'an HLS session the server dropped goes on from a fresh URL',
    '/hls/3/a.m3u8',
    fresh: '/hls/8/a.m3u8',
  ),
  GoneCase(
    'a file refused with 404 goes on from a fresh URL',
    '/cut/404/a.wav',
    fresh: '/file/8/a.wav',
  ),
  GoneCase(
    'a file refused with 401 goes on from a fresh URL',
    '/cut/401/a.wav',
    fresh: '/file/8/a.wav',
  ),
  GoneCase(
    'with no other source the track ends with an error, not in silence',
    '/hls/3/a.m3u8',
  ),
  GoneCase(
    'a server at another address goes on with the track',
    '/cut/0/a.wav',
    fresh: '/file/8/a.wav',
    isRetry: false,
    release: 0,
  ),
];
