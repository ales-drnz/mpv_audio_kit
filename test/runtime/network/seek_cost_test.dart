// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

// What an open and a seek cost on the network: the requests and the bytes
// the server saw, never the time, which a busy machine changes. Each track
// lasts ten minutes and the seek goes to the eighth, right after the start.
// The least of three rounds is compared with [_expected]. The server is held
// to 20 Mbit/s with a small send buffer, so what it sent is what mpv asked.
//
// Runs with MAK_SEEK_COST set to the folder tool/netlab/
// seek_cost_fixtures.sh writes. A change that makes a number better lowers it
// here in the same commit.

@TestOn('linux')
@Timeout(Duration(minutes: 5))
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';

import '../../_helpers/range_http_server.dart';
import '../../_helpers/seek_cost.dart';
import '../../_helpers/setter_test_helpers.dart';

final _tracks = Platform.environment['MAK_SEEK_COST'];

/// The cost of the open and of the seek of each track.
const _expected = <String, ({NetworkCost open, NetworkCost seek})>{
  'cbr.mp3': (open: (requests: 1, kib: 32), seek: (requests: 1, kib: 48)),
  'vbr.mp3': (open: (requests: 1, kib: 32), seek: (requests: 0, kib: 5280)),
  'table.flac': (open: (requests: 1, kib: 80), seek: (requests: 1, kib: 96)),
  'no_table.flac': (
    open: (requests: 1, kib: 80),
    seek: (requests: 23, kib: 1433),
  ),
  // The index is asked for at the first seek, not at the open.
  'flac.mka': (open: (requests: 1, kib: 32), seek: (requests: 2, kib: 210)),
  'opus.opus': (open: (requests: 4, kib: 159), seek: (requests: 7, kib: 112)),
  'vorbis.ogg': (open: (requests: 4, kib: 159), seek: (requests: 16, kib: 535)),
  'index_first.m4a': (
    open: (requests: 1, kib: 112),
    seek: (requests: 1, kib: 48),
  ),
  'index_last.m4a': (
    open: (requests: 3, kib: 165),
    seek: (requests: 1, kib: 48),
  ),
  'adts.aac': (open: (requests: 5, kib: 96), seek: (requests: 0, kib: 7616)),
  'plain.wav': (open: (requests: 1, kib: 416), seek: (requests: 1, kib: 48)),
};

const _target = Duration(minutes: 8);

void main() {
  if (_tracks == null) {
    test('seek cost', () {}, skip: 'set MAK_SEEK_COST to the tracks folder');
    return;
  }
  runtimeSuite(() {
    Future<({NetworkCost open, NetworkCost seek})> round(
      String name,
      Uint8List bytes,
    ) async {
      final server = await RangeHttpServer.start({name: bytes})
        ..bytesPerSecond = 20000000 ~/ 8
        ..sendBuffer = 16 * 1024;
      final player = await buildPlayer();
      var requests = 0;
      var sent = 0;
      NetworkCost since() {
        final r = server.gets('/$name').length;
        final b = server.bytesSent('/$name');
        final cost = (requests: r - requests, kib: (b - sent) ~/ 1024);
        requests = r;
        sent = b;
        return cost;
      }

      Future<NetworkCost> step(Future<void> Function() go) async {
        final done = player.stream.seekCompleted.first;
        await go();
        await done.timeout(const Duration(seconds: 60));
        return since();
      }

      try {
        final open = await step(
          () => player.open(Media(server.url(name)), play: true),
        );
        final seek = await step(() => player.seek(_target));
        expect(
          player.state.playback.position,
          greaterThanOrEqualTo(_target - const Duration(milliseconds: 5)),
        );
        return (open: open, seek: seek);
      } finally {
        await player.dispose();
        await server.close();
      }
    }

    for (final name in _expected.keys) {
      test(name, () async {
        final bytes = File('$_tracks/$name').readAsBytesSync();
        final rounds = [for (var i = 0; i < 3; i++) await round(name, bytes)];
        final open = leastOf([for (final r in rounds) r.open]);
        final seek = leastOf([for (final r in rounds) r.seek]);
        // ignore: avoid_print
        print('$name: open $open, seek $seek, rounds $rounds');
        final expected = _expected[name]!;
        expect(worseThan(expected.open, open), isNull, reason: 'the open');
        expect(worseThan(expected.seek, seek), isNull, reason: 'the seek');
      });
    }

    test('a track that costs more than its row fails', () async {
      // The same audio without what the quick seek needs: an M4A whose
      // index comes first against a stream that has none.
      final bytes = File('$_tracks/adts.aac').readAsBytesSync();
      final cost = await round('adts.aac', bytes);
      final row = _expected['index_first.m4a']!;
      expect(worseThan(row.open, cost.open), contains('requests'));
      expect(worseThan(row.seek, cost.seek), contains('KiB'));
    });
  });
}
