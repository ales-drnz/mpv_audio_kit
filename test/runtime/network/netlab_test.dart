// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

// Network lab: a track cut by an outage, played to its end once the server
// is back, gives the same samples as a clean play of it. Two outages: a
// short one, that FFmpeg's own reconnect bridges, and a long one, past it,
// that the player waits out (two failed attempts). Long fixtures, so it
// runs only with MAK_NETLAB set to a folder of them (tool/netlab/
// fixtures.sh writes them); MAK_NETLAB_OUT keeps the PCM files there,
// MAK_NETLAB_LOG=<prefix> writes the log of mpv of each case to
// <prefix>-<file>-<outage>.log, at the levels of MAK_NETLAB_MSG (all=v).

@TestOn('linux')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';

import '../../_helpers/range_http_server.dart';
import '../../_helpers/setter_test_helpers.dart';

final _lab = Platform.environment['MAK_NETLAB'];

/// The samples of a WAV file ao_pcm wrote: the bytes after the data chunk.
Uint8List _samples(String path) {
  final b = File(path).readAsBytesSync();
  for (var i = 12; i + 8 <= b.length;) {
    final id = String.fromCharCodes(b.sublist(i, i + 4));
    final size = ByteData.sublistView(
      b,
      i + 4,
      i + 8,
    ).getUint32(0, Endian.little);
    if (id == 'data') return Uint8List.sublistView(b, i + 8);
    i += 8 + size;
  }
  throw StateError('no data chunk in $path');
}

enum _Outage { none, short, long }

void main() {
  if (_lab == null) {
    test('network lab', () {}, skip: 'set MAK_NETLAB to the fixtures folder');
    return;
  }
  runtimeSuite(() {
    final keep = Platform.environment['MAK_NETLAB_OUT'];
    final out = keep != null
        ? (Directory(keep)..createSync(recursive: true))
        : Directory.systemTemp.createTempSync('netlab');
    if (keep == null) tearDownAll(() => out.deleteSync(recursive: true));

    /// Plays [name] to its end into a WAV file, cut at 40 % for [outage].
    Future<({String pcm, String report})> play(
      String name,
      Uint8List bytes,
      _Outage outage, {
      ServeMode mode = ServeMode.ranges,
    }) async {
      final server = await RangeHttpServer.start({name: bytes}, mode: mode);
      final pcm = '${out.path}/${outage.name}_${mode.name}_$name.wav';
      final player = await buildPlayer(
        configuration: const PlayerConfiguration(),
      );
      final log = <String>[];
      final clock = Stopwatch()..start();
      final errors = <PlayerError>[];
      final subs = [
        player.stream.endFile.listen(
          (e) =>
              log.add('${clock.elapsedMilliseconds} end-file ${e.reason.name}'),
        ),
        player.stream.error.listen((e) {
          if (e is LogError) return;
          errors.add(e);
          log.add('${clock.elapsedMilliseconds} error $e');
        }),
        if (Platform.environment['MAK_NETLAB_LOG'] != null)
          player.stream.log.listen(
            (e) => log.add(
              '${clock.elapsedMilliseconds} ${e.prefix}: ${e.text.trim()}',
            ),
          ),
        player.stream.networkWait.listen(
          (w) => log.add(
            '${clock.elapsedMilliseconds} wait ${w.phase.name} ${w.attempt}',
          ),
        ),
      ];
      String report() =>
          '${log.join('\n')}\n${server.describeTimeline()}\nposition '
          '${player.state.playback.position}';
      await player.setRawProperty('ao-pcm-file', pcm);
      final logf = Platform.environment['MAK_NETLAB_LOG'];
      if (logf != null) {
        await player.setRawProperty(
          'log-file',
          '$logf-$name-${outage.name}.log',
        );
        await player.setRawProperty(
          'msg-level',
          Platform.environment['MAK_NETLAB_MSG'] ?? 'all=v',
        );
      }
      await player.setAudioDriver('pcm');
      if (outage != _Outage.none) {
        server.cutAtOffset = (bytes.length * 0.4).round();
        // So a GET the client left (the open of a WAV reads a block and
        // seeks back) does not run to the cut in the socket buffers.
        server.bytesPerSecond = 8 << 20;
        // Short: down 2 s from the cut, inside FFmpeg's own reconnect,
        // which waits 1, 2, 4 s between its tries. Long: until comeBack.
        if (outage == _Outage.short) {
          server.downAfterDrop = const Duration(seconds: 2);
        } else {
          server.outageAfterDrop = true;
        }
      }
      await player.open(Media(server.url(name)), play: true);
      switch (outage) {
        case _Outage.none:
          break;
        case _Outage.short:
          await waitUntil(
            () => server.refused > 0,
            timeout: const Duration(seconds: 60),
            reason: report(),
          );
        case _Outage.long:
          await waitUntil(
            () => errors.whereType<NetworkError>().length >= 2,
            timeout: const Duration(seconds: 60),
            reason: report(),
          );
          server.comeBack();
      }
      await waitUntil(
        () => player.state.playback.completed,
        timeout: const Duration(seconds: 120),
        reason: report(),
      );
      final text = report();
      for (final s in subs) {
        await s.cancel();
      }
      await player.dispose();
      await server.close();
      return (pcm: pcm, report: text);
    }

    const formats = [
      'n.flac',
      'n.mp3',
      'n.opus',
      'n.m4a',
      'n_frag.m4a',
      'n.aac',
      'n.mka',
      'n.webm',
      'n.ogg',
      'n.wav',
    ];
    // The size hidden, as a live radio serves (Icecast): the cut resumes
    // with a range, and the end of the body is its close.
    const unknownSize = ['n.aac', 'n.mp3'];
    for (final outage in [_Outage.short, _Outage.long]) {
      for (final (f, mode) in [
        for (final f in formats) (f, ServeMode.ranges),
        for (final f in unknownSize) (f, ServeMode.rangesUnknownSize),
      ]) {
        final served = mode == ServeMode.ranges ? '' : ', size unknown';
        test(
          '$f$served cut at 40 %, ${outage.name} outage: the clean samples',
          () async {
            final bytes = File('$_lab/$f').readAsBytesSync();
            // The clean play from the same server: an MP3 of unknown size keeps
            // its encoder padding at the end, as mpv cannot trim it there.
            final clean = await play(f, bytes, _Outage.none, mode: mode);
            final cut = await play(f, bytes, outage, mode: mode);
            final a = _samples(clean.pcm);
            final b = _samples(cut.pcm);
            var first = -1;
            for (var i = 0; i < a.length && i < b.length; i++) {
              if (a[i] != b[i]) {
                first = i;
                break;
              }
            }
            final line =
                '$f$served ${outage.name}: clean ${a.length} bytes, cut '
                '${b.length} bytes, first difference at byte $first';
            // ignore: avoid_print
            print(line);
            expect(first, -1, reason: '$line\n${cut.report}');
            expect(b.length, a.length, reason: '$line\n${cut.report}');
          },
          timeout: const Timeout(Duration(minutes: 4)),
        );
      }
    }
  });
}
