// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

// A source whose server no longer has it. A media server drops the session
// of a transcode after a pause and answers 404 to each segment that is left:
// up to 0.11.0 the demuxer skipped them all, and the next entry played with
// no error. The core now stops at the first one it cannot have, and the
// player opens the entry again from a fresh URL, where it stopped. Only a
// segment two sources do not have is left out.

@TestOn('mac-os || linux || windows')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';

import '../../_helpers/range_http_server.dart';
import '../../_helpers/setter_test_helpers.dart';

const _segments = 8;

/// The initialization part and the one-second fragments of an MP4 file, each
/// fragment a `moof` box and what follows it.
List<Uint8List> _fragments(Uint8List file) {
  final cuts = <int>[0];
  for (var i = 0; i < file.length;) {
    final size = ByteData.sublistView(file, i).getUint32(0);
    if (String.fromCharCodes(file, i + 4, i + 8) == 'moof') cuts.add(i);
    i += size;
  }
  cuts.add(file.length);
  return [
    for (var i = 0; i + 1 < cuts.length; i++)
      Uint8List.sublistView(file, cuts[i], cuts[i + 1]),
  ];
}

const _hls =
    '#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:2\n'
    '#EXT-X-MEDIA-SEQUENCE:0\n';

String _playlist({bool ended = true, String type = 'VOD'}) =>
    '$_hls#EXT-X-PLAYLIST-TYPE:$type\n#EXT-X-MAP:URI="init.mp4"\n'
    '${[for (var i = 0; i < _segments; i++) '#EXTINF:1.0,\n$i.m4s\n'].join()}'
    '${ended ? '#EXT-X-ENDLIST\n' : ''}';

const _manifest =
    '<?xml version="1.0" encoding="utf-8"?>\n'
    '<MPD xmlns="urn:mpeg:dash:schema:mpd:2011" type="static" '
    'profiles="urn:mpeg:dash:profile:isoff-live:2011" '
    'mediaPresentationDuration="PT8.0S" minBufferTime="PT1.0S">\n'
    '<Period id="0" start="PT0.0S"><AdaptationSet contentType="audio">'
    '<Representation id="0" mimeType="audio/mp4" codecs="mp4a.40.2" '
    'bandwidth="32000" audioSamplingRate="48000">'
    '<SegmentTemplate timescale="1" startNumber="0" '
    r'initialization="init.mp4" media="$Number$.m4s">'
    '<SegmentTimeline><S t="0" d="1" r="7"/></SegmentTimeline>'
    '</SegmentTemplate>'
    '</Representation></AdaptationSet></Period></MPD>\n';

void main() {
  final dir = '${Directory.current.path}/test/fixtures';
  final fragmentsPath = '$dir/fragments_8s.mp4';
  final flacPath = '$dir/sine_5s.flac';
  final shortPath = '$dir/sine_440hz_1s.wav';

  runtimeSuite(
    fixturePath: fragmentsPath,
    extraFixtures: [flacPath, shortPath],
    () => libmpvReleaseGroup(38, 'a source that is gone', () {
      late Map<String, Uint8List> files;
      late RangeHttpServer server;
      late Player player;
      late List<bool> asked;
      late List<PlayerError> errors;
      late List<MpvFileEndedEvent> ended;

      String describe() =>
          'asked: $asked\nerrors: $errors\nended: $ended\n'
          'wait: ${player.state.network.wait}\n${server.describe()}';

      /// Puts source [s] on the server, without the segments [missing].
      void put(int s, {Set<int> missing = const {}, String? playlist}) {
        final parts = _fragments(File(fragmentsPath).readAsBytesSync());
        Uint8List text(String t) => Uint8List.fromList(t.codeUnits);
        files.addAll({
          's$s/a.m3u8': text(playlist ?? _playlist()),
          's$s/a.mpd': text(_manifest),
          's$s/init.mp4': parts.first,
          for (var i = 0; i < _segments; i++)
            if (!missing.contains(i)) 's$s/$i.m4s': parts[i + 1],
        });
      }

      setUp(() async {
        files = {};
        server = await RangeHttpServer.start(files);
        player = await buildPlayer(configuration: const PlayerConfiguration());
        await player.setAudioNullUntimed(true);
        asked = [];
        errors = [];
        ended = [];
        final subs = [
          player.stream.error.listen((e) {
            if (e is! LogError) errors.add(e);
          }),
          player.stream.endFile.listen(ended.add),
        ];
        addTearDown(() async {
          for (final sub in subs) {
            await sub.cancel();
          }
          await player.dispose();
          await server.close();
        });
      });

      /// Plays `track://1`, whose resolver gives source 0, and the next one
      /// each time it is told that the last is no good.
      Future<void> play(String name) async {
        var source = 0;
        await player.setSourceResolver((r) {
          if (r.media.uri != 'track://1') return null;
          asked.add(r.isRetry);
          if (r.isRetry) source++;
          return server.url('s$source/$name');
        });
        await player.openAll([
          const Media('track://1'),
          Media(shortPath),
        ], play: true);
      }

      Future<MpvFileEndedEvent> firstEnd({int seconds = 30}) async {
        await waitUntil(
          () => player.state.playback.playlist.index == 1 && ended.isNotEmpty,
          timeout: Duration(seconds: seconds),
          reason: () => describe(),
        );
        return ended.lastWhere((e) => e.media?.uri != Media(shortPath).uri);
      }

      Set<int> from(int i) => {for (var n = i; n < _segments; n++) n};

      for (final name in ['a.m3u8', 'a.mpd']) {
        group(name == 'a.mpd' ? 'DASH' : 'HLS', () {
          test('a lost session opens again from a fresh URL, and all of the '
              'track is read', () async {
            put(0, missing: from(3));
            put(1);
            await play(name);
            final end = await firstEnd();
            expect(end.reason, MpvEndFileReason.eof, reason: describe());
            expect(end.skippedSegments, 0, reason: describe());
            expect(asked, [false, true], reason: describe());
            expect(server.gets('/s0/3.m4s'), hasLength(4), reason: describe());
            expect(server.gets('/s0/5.m4s'), isEmpty, reason: describe());
            expect(server.gets('/s1/3.m4s'), isNotEmpty, reason: describe());
            expect(errors, isEmpty, reason: describe());
          }, timeout: const Timeout(Duration(seconds: 60)));

          test('a segment no source has is left out alone', () async {
            put(0, missing: {3});
            put(1, missing: {3});
            await play(name);
            final end = await firstEnd();
            expect(end.reason, MpvEndFileReason.eof, reason: describe());
            expect(end.skippedSegments, 1, reason: describe());
            expect(asked, [false, true], reason: describe());
            expect(server.gets('/s1/7.m4s'), isNotEmpty, reason: describe());
            expect(errors, isEmpty, reason: describe());
          }, timeout: const Timeout(Duration(seconds: 60)));

          test('the last segment asks for no fresh source', () async {
            put(0, missing: {_segments - 1});
            await play(name);
            final end = await firstEnd();
            expect(end.reason, MpvEndFileReason.eof, reason: describe());
            expect(end.skippedSegments, 1, reason: describe());
            expect(asked, [false], reason: describe());
          }, timeout: const Timeout(Duration(seconds: 60)));

          test('sources that all stop there end the entry with an error, '
              'after three of them', () async {
            for (var s = 0; s < 6; s++) {
              put(s, missing: from(3));
            }
            await play(name);
            final end = await firstEnd(seconds: 70);
            expect(end.reason, MpvEndFileReason.error, reason: describe());
            expect(asked, [false, true, true, true], reason: describe());
            expect(errors.whereType<NetworkError>(), hasLength(3));
            expect(errors.whereType<EndFileError>(), hasLength(1));
          }, timeout: const Timeout(Duration(seconds: 100)));

          for (final resolver in [true, false]) {
            test('without its first segment a track still plays, '
                '${resolver ? 'with' : 'without'} a resolver', () async {
              put(0, missing: {0});
              put(1, missing: {0});
              if (resolver) {
                await play(name);
              } else {
                await player.openAll([
                  Media(server.url('s0/$name')),
                  Media(shortPath),
                ], play: true);
              }
              final end = await firstEnd();
              expect(end.reason, MpvEndFileReason.eof, reason: describe());
              expect(end.skippedSegments, 1, reason: describe());
              expect(asked, resolver ? [false, true] : isEmpty);
            }, timeout: const Timeout(Duration(seconds: 60)));
          }

          test('a server that comes back without the session', () async {
            put(0);
            put(1);
            server.cutOnce['s0/3.m4s'] = 500;
            server.outageAfterDrop = true;
            await play(name);
            await waitUntil(
              () => player.state.network.wait.phase == NetworkWaitPhase.waiting,
              timeout: const Duration(seconds: 30),
              reason: () => describe(),
            );
            files.removeWhere((path, _) => path.startsWith('s0/'));
            server.comeBack();
            final end = await firstEnd();
            expect(end.reason, MpvEndFileReason.eof, reason: describe());
            expect(asked, [false, true], reason: describe());
            expect(server.gets('/s1/7.m4s'), isNotEmpty, reason: describe());
          }, timeout: const Timeout(Duration(seconds: 90)));
        });
      }

      test(
        'the last segment of a list that still grows is waited for',
        () async {
          put(
            0,
            missing: {_segments - 1},
            playlist: _playlist(ended: false, type: 'EVENT'),
          );
          await player.openAll([
            Media(server.url('s0/a.m3u8')),
            Media(shortPath),
          ], play: true);
          await waitUntil(
            () => server.gets('/s0/${_segments - 1}.m4s').length >= 2,
            timeout: const Duration(seconds: 30),
            reason: () => describe(),
          );
          put(0);
          final end = await firstEnd();
          expect(end.reason, MpvEndFileReason.eof, reason: describe());
          expect(end.skippedSegments, 0, reason: describe());
        },
        timeout: const Timeout(Duration(seconds: 60)),
      );

      for (final (status, fresh) in [
        (404, true),
        (410, true),
        (401, true),
        (416, false),
      ]) {
        test(
          'a file refused with $status while it is read '
          '${fresh ? 'opens again from a fresh URL' : 'is not gone'}',
          () async {
            final flac = File(flacPath).readAsBytesSync();
            files['s0/a.flac'] = flac;
            server.dropAfterBytes = flac.length ~/ 2;
            server.statusAfterDrop = status;
            final other = await RangeHttpServer.start({'a.flac': flac});
            addTearDown(other.close);
            await player.setSourceResolver((r) {
              if (r.media.uri != 'track://1') return null;
              asked.add(r.isRetry);
              return r.isRetry ? other.url('a.flac') : server.url('s0/a.flac');
            });
            final positions = <Duration>[];
            player.stream.position.listen((p) {
              if (player.state.playback.playlist.index == 0) positions.add(p);
            });
            await player.openAll([
              const Media('track://1'),
              Media(shortPath),
            ], play: true);
            final end = await firstEnd();
            expect(asked, fresh ? [false, true] : [false], reason: describe());
            if (!fresh) return;
            expect(end.reason, MpvEndFileReason.eof, reason: describe());
            expect(end.readError, isFalse, reason: describe());
            expect(other.gets('/a.flac'), isNotEmpty, reason: describe());
            for (var n = 1; n < positions.length; n++) {
              expect(
                positions[n],
                greaterThanOrEqualTo(positions[n - 1]),
                reason: 'goes on from where it stopped: $positions',
              );
            }
          },
          timeout: const Timeout(Duration(seconds: 60)),
        );
      }
    }),
  );
}
