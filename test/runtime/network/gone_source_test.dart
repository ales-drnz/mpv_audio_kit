// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

// A source whose server no longer has it. A media server drops the session
// of a transcode after a pause and answers 404 to each segment that is left:
// up to 0.11.0 the demuxer skipped them all, and the next entry played with
// no error. The core now stops at the first one it cannot have, and the
// player opens the entry again from a fresh URL, where it stopped, and leaves
// out a segment that two sources do not have. Without a resolver it leaves one
// out first, and up to five in a row, and opens the entry again for more.

@TestOn('mac-os || linux || windows')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';

import '../../_helpers/cases/case_server.dart';
import '../../_helpers/range_http_server.dart';
import '../../_helpers/setter_test_helpers.dart';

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
        final parts = mp4Fragments(File(fragmentsPath).readAsBytesSync());
        Uint8List text(String t) => Uint8List.fromList(t.codeUnits);
        files.addAll({
          's$s/a.m3u8': text(playlist ?? hlsPlaylist()),
          's$s/a.mpd': text(_manifest),
          's$s/init.mp4': parts.first,
          for (var i = 0; i < goneSegments; i++)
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

      /// The end of the first track. A stop is the player that opens it
      /// again, and the index can move before the end is told.
      Future<MpvFileEndedEvent> firstEnd({int seconds = 30}) async {
        await waitUntil(
          () =>
              player.state.playback.playlist.index == 1 &&
              ended.any((e) => e.reason != MpvEndFileReason.stop),
          timeout: Duration(seconds: seconds),
          reason: () => describe(),
        );
        return ended.lastWhere((e) => e.media?.uri != Media(shortPath).uri);
      }

      Set<int> from(int i) => {for (var n = i; n < goneSegments; n++) n};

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
            // It plays with no clock here, so nothing is left to play while
            // the server is asked again.
            expect(
              server.gets('/s0/3.m4s').length,
              inInclusiveRange(1, 4),
              reason: describe(),
            );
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
            put(0, missing: {goneSegments - 1});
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

          for (final hole in [0, 1]) {
            test('segment $hole missing counts once, however often the track '
                'opens again', () async {
              // Each source is gone further on, and none has the hole. The
              // first two meet it: at the open, or where it is.
              put(0, missing: {hole, ...from(3)});
              put(1, missing: {hole, ...from(3)});
              put(2, missing: {hole, ...from(5)});
              put(3, missing: {hole});
              await play(name);
              final end = await firstEnd();
              expect(end.reason, MpvEndFileReason.eof, reason: describe());
              expect(asked, hasLength(4), reason: describe());
              expect(end.skippedSegments, 1, reason: describe());
            }, timeout: const Timeout(Duration(seconds: 60)));
          }

          test('a seek back into a missing beginning plays the rest', () async {
            for (var s = 0; s < 6; s++) {
              put(s, missing: {0, 1});
            }
            await player.setAudioNullUntimed(false);
            await play(name);
            await waitUntil(
              () =>
                  server.gets('/s1/${goneSegments - 1}.m4s').isNotEmpty &&
                  player.state.playback.position > const Duration(seconds: 2),
              timeout: const Duration(seconds: 20),
              reason: () => describe(),
            );
            await player.seek(const Duration(milliseconds: 1500));
            final end = await firstEnd();
            expect(end.reason, MpvEndFileReason.eof, reason: describe());
            expect(errors, isEmpty, reason: describe());
          }, timeout: const Timeout(Duration(seconds: 60)));

          test('without a resolver a segment missing alone is passed over in '
              'place, and the rest is kept', () async {
            const hole = 5;
            const rate = 48000;
            put(0, missing: {hole});
            put(1);
            // At its own pace: the reading goes on while the cache plays.
            await player.setAudioNullUntimed(false);
            final positions = <Duration>[];
            final sub = player.stream.position.listen((p) {
              if (ended.isEmpty) positions.add(p);
            });
            addTearDown(sub.cancel);
            await player.openAll([
              Media(server.url('s0/$name')),
              Media(shortPath),
            ], play: true);
            await waitUntil(
              () => server.gets('/s0/${goneSegments - 1}.m4s').isNotEmpty,
              timeout: const Duration(seconds: 20),
              reason: () => describe(),
            );

            final whole = await buildPlayer(
              configuration: const PlayerConfiguration(),
            );
            addTearDown(whole.dispose);
            await whole.openAll([Media(server.url('s1/$name'))]);
            await waitUntil(
              () => server.gets('/s1/${goneSegments - 1}.m4s').isNotEmpty,
              timeout: const Duration(seconds: 20),
              reason: () => describe(),
            );
            final kept = await player.analysis.openTrack();
            final all = await whole.analysis.openTrack();
            addTearDown(kept.close);
            addTearDown(all.close);
            // All that came before the hole, and nothing from it on.
            const first = rate ~/ 5;
            const count = hole * rate - rate ~/ 10 - first;
            final one = await kept.read(first: first, count: count);
            final other = await all.read(first: first, count: count);
            expect(one.count, count, reason: describe());
            expect(one.silent, 0, reason: describe());
            expect(one.samples, other.samples, reason: describe());
            await expectLater(
              kept.read(first: (hole + 2) * rate, count: rate),
              throwsA(
                isA<SamplesUnavailableException>().having(
                  (e) => e.reason,
                  'reason',
                  SamplesUnavailableReason.notKept,
                ),
              ),
            );

            final end = await firstEnd();
            expect(end.reason, MpvEndFileReason.eof, reason: describe());
            expect(end.skippedSegments, 1, reason: describe());
            expect(server.gets('/s0/$name'), hasLength(1), reason: describe());
            expect(
              server.gets('/s0/$hole.m4s'),
              hasLength(4),
              reason: describe(),
            );
            expect(errors, isEmpty, reason: describe());
            final jumps = [
              for (var n = 1; n < positions.length; n++)
                positions[n] - positions[n - 1],
            ];
            expect(jumps, everyElement(greaterThanOrEqualTo(Duration.zero)));
            expect(
              jumps.where((j) => j > const Duration(milliseconds: 700)),
              hasLength(1),
              reason: 'the hole and nothing else: $positions',
            );
          }, timeout: const Timeout(Duration(seconds: 60)));

          test('without a resolver a list that has another session when it '
              'is opened again plays whole', () async {
            put(0, missing: from(3));
            put(1);
            // No later than the first refusal: untimed, the player is soon
            // back for the list.
            server.onceAsked['/s0/3.m4s'] = () {
              files['s0/$name'] = Uint8List.fromList(
                String.fromCharCodes(files['s0/$name']!)
                    .replaceAll('init.mp4', '../s1/init.mp4')
                    .replaceAll(r'media="', r'media="../s1/')
                    .replaceAllMapped(
                      RegExp(r'^\d\.m4s', multiLine: true),
                      (m) => '../s1/${m[0]}',
                    )
                    .codeUnits,
              );
            };
            await player.openAll([
              Media(server.url('s0/$name')),
              Media(shortPath),
            ], play: true);
            final end = await firstEnd();
            expect(end.reason, MpvEndFileReason.eof, reason: describe());
            expect(end.skippedSegments, 0, reason: describe());
            expect(server.gets('/s0/$name'), hasLength(2), reason: describe());
            expect(server.gets('/s1/3.m4s'), isNotEmpty, reason: describe());
            expect(errors, isEmpty, reason: describe());
          }, timeout: const Timeout(Duration(seconds: 60)));

          for (final missing in [
            {3, 4},
            {1, 2, 3, 4, 5},
          ]) {
            test('without a resolver ${missing.length} segments in a row are '
                'left out where they are', () async {
              put(0, missing: missing);
              await player.openAll([
                Media(server.url('s0/$name')),
                Media(shortPath),
              ], play: true);
              final end = await firstEnd();
              expect(end.reason, MpvEndFileReason.eof, reason: describe());
              expect(end.skippedSegments, missing.length, reason: describe());
              expect(server.gets('/s0/$name'), hasLength(1));
              expect(errors, isEmpty, reason: describe());
            }, timeout: const Timeout(Duration(seconds: 60)));
          }

          test('without a resolver six segments in a row are left out by one '
              'more source, and the rest plays', () async {
            put(0, missing: {1, 2, 3, 4, 5, 6});
            await player.openAll([
              Media(server.url('s0/$name')),
              Media(shortPath),
            ], play: true);
            final end = await firstEnd();
            expect(end.reason, MpvEndFileReason.eof, reason: describe());
            expect(end.skippedSegments, 6, reason: describe());
            expect(server.gets('/s0/$name'), hasLength(2));
            expect(errors, isEmpty, reason: describe());
          }, timeout: const Timeout(Duration(seconds: 60)));

          test('without a resolver the rest of the track ends the entry with '
              'an error, after one more source', () async {
            put(0, missing: from(5));
            await player.openAll([
              Media(server.url('s0/$name')),
              Media(shortPath),
            ], play: true);
            final end = await firstEnd();
            expect(end.reason, MpvEndFileReason.error, reason: describe());
            expect(server.gets('/s0/$name'), hasLength(2));
            expect(errors.whereType<NetworkError>().map((e) => e.media), [
              Media(server.url('s0/$name')),
            ]);
            expect(errors.whereType<EndFileError>(), hasLength(1));
          }, timeout: const Timeout(Duration(seconds: 60)));

          for (final loop in [Loop.off, Loop.playlist]) {
            test('the last entry without its rest, with ${loop.name}, '
                '${loop == Loop.off ? 'ends' : 'goes round'}', () async {
              put(0, missing: from(5));
              await player.setLoop(loop);
              await player.openAll([
                Media(shortPath),
                Media(server.url('s0/$name')),
              ], play: true);
              bool failed() => errors.any((e) => e is EndFileError);
              await waitUntil(
                () =>
                    failed() &&
                    (loop == Loop.off
                        ? player.state.playback.completed
                        : ended
                                  .where((e) => e.media?.uri == shortPath)
                                  .length >=
                              2),
                timeout: const Duration(seconds: 20),
                reason: () => describe(),
              );
              if (loop == Loop.off) {
                expect(player.state.network.wait, NetworkWait.none);
                expect(player.state.playback.playWhenReady, isFalse);
                expect(errors.whereType<EndFileError>(), hasLength(1));
              }
            }, timeout: const Timeout(Duration(seconds: 60)));
          }

          test('the last entry in an A-B loop past its end still waits for '
              'the network', () async {
            put(0, missing: from(5));
            await player.setAudioNullUntimed(false);
            await player.setAbLoopA(const Duration(seconds: 4));
            await player.setAbLoopB(const Duration(seconds: 7));
            await player.openAll([Media(server.url('s0/$name'))], play: true);
            var loops = 0;
            var last = Duration.zero;
            player.stream.position.listen((p) {
              if (p < last - const Duration(milliseconds: 300)) loops++;
              last = p;
            });
            await waitUntil(
              () => player.state.playback.duration > Duration.zero,
              reason: () => describe(),
            );
            await player.seek(const Duration(milliseconds: 4200));
            await waitUntil(
              () => loops > 0 && errors.any((e) => e is NetworkError),
              timeout: const Duration(seconds: 20),
              reason: () => describe(),
            );
            await Future<void>.delayed(const Duration(seconds: 1));
            expect(await player.getRawProperty('network-hold'), 'yes');
          }, timeout: const Timeout(Duration(seconds: 60)));

          test('the last entry tells its error when one is added at its '
              'end', () async {
            put(0, missing: from(5));
            await player.setAudioNullUntimed(false);
            await player.openAll([Media(server.url('s0/$name'))], play: true);
            await waitUntil(
              () => player.state.playback.duration > Duration.zero,
              reason: () => describe(),
            );
            await player.seek(const Duration(milliseconds: 4200));
            await waitUntil(
              () => errors.any((e) => e is NetworkError),
              timeout: const Duration(seconds: 20),
              reason: () => describe(),
            );
            await player.pause();
            await Future<void>.delayed(const Duration(milliseconds: 800));
            await player.add(Media(shortPath));
            await player.play();
            await waitUntil(
              () => player.state.playback.playlist.index == 1,
              reason: () => describe(),
            );
            expect(errors.whereType<EndFileError>(), hasLength(1));
          }, timeout: const Timeout(Duration(seconds: 60)));

          group('the last entry, once it ended,', () {
            setUp(() async {
              put(0, missing: from(5));
              await player.setAudioNullUntimed(false);
              await player.openAll(
                [Media(shortPath), Media(server.url('s0/$name'))],
                index: 1,
                play: true,
              );
              await waitUntil(
                () => player.state.playback.duration > Duration.zero,
                reason: () => describe(),
              );
              await player.seek(const Duration(milliseconds: 4200));
              await waitUntil(
                () =>
                    errors.any((e) => e is EndFileError) &&
                    player.state.playback.completed,
                timeout: const Duration(seconds: 20),
                reason: () => describe(),
              );
              put(0);
            });

            Future<void> isAt(int from, int to) => waitUntil(
              () =>
                  player.state.playback.position.inMilliseconds >= from &&
                  player.state.playback.position.inMilliseconds < to,
              reason: () => describe(),
            );

            test('starts again with play()', () async {
              await player.play();
              await isAt(200, 3000);
              expect(player.state.playback.playlist.index, 1);
              expect(player.state.playback.playing, isTrue);
              expect(player.state.playback.playWhenReady, isTrue);
            });

            for (final (what, seek) in [
              ('seek()', () => player.seek(const Duration(seconds: 2))),
              (
                'a relative seek()',
                () => player.seek(const Duration(seconds: -3), relative: true),
              ),
              ('seekToPercent()', () => player.seekToPercent(25)),
            ]) {
              test('goes back in pause with $what', () async {
                await seek();
                await isAt(1900, 2200);
                expect(player.state.playback.playlist.index, 1);
                expect(player.state.playback.playWhenReady, isFalse);
                await Future<void>.delayed(const Duration(milliseconds: 300));
                expect(player.state.playback.playing, isFalse);
                await isAt(1900, 2200);
                await player.play();
                await isAt(2300, 4000);
                expect(player.state.playback.playing, isTrue);
              });
            }

            test('goes to the last of three seeks in a row', () async {
              await Future.wait([
                for (final s in [1, 4, 2]) player.seek(Duration(seconds: s)),
              ]);
              await isAt(1900, 2200);
              await Future<void>.delayed(const Duration(milliseconds: 300));
              await isAt(1900, 2200);
              expect(player.state.playback.playing, isFalse);
            });

            test('gives way to an open() with a seek() beside it', () async {
              await Future.wait([
                player.open(Media(shortPath), play: false),
                player.seek(const Duration(seconds: 1)),
              ]);
              await waitUntil(
                () =>
                    player.state.file.path == shortPath &&
                    player.state.playback.duration > Duration.zero,
                reason: () => describe(),
              );
              expect(player.state.playback.playWhenReady, isFalse);
            });

            test('leaves previous() silent', () async {
              await player.previous();
              await Future<void>.delayed(const Duration(milliseconds: 500));
              expect(player.state.playback.playlist.index, 0);
              expect(player.state.playback.playing, isFalse);
              expect(player.state.playback.playWhenReady, isFalse);
            });
          });

          test('a seek into a missing segment goes on at once', () async {
            put(0, missing: {5});
            await player.setAudioNullUntimed(false);
            await player.openAll([Media(server.url('s0/$name'))], play: true);
            await waitUntil(
              () =>
                  player.state.playback.position >
                  const Duration(milliseconds: 200),
              reason: () => describe(),
            );
            await player.seek(const Duration(milliseconds: 5300));
            final clock = Stopwatch()..start();
            await waitUntil(
              () =>
                  player.state.playback.position >
                  const Duration(milliseconds: 6100),
              reason: () => describe(),
            );
            // It took 2.5 s more to ask for the segment again.
            expect(clock.elapsedMilliseconds, lessThan(2000));
            expect(errors, isEmpty, reason: describe());
          }, timeout: const Timeout(Duration(seconds: 60)));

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
            missing: {goneSegments - 1},
            playlist: hlsPlaylist(ended: false, type: 'EVENT'),
          );
          // At its own pace: it is waited for while the rest plays.
          await player.setAudioNullUntimed(false);
          await player.openAll([
            Media(server.url('s0/a.m3u8')),
            Media(shortPath),
          ], play: true);
          await waitUntil(
            () => server.gets('/s0/${goneSegments - 1}.m4s').length >= 2,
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

      test('the last entry, a file its server lost, plays with play() once it '
          'is back', () async {
        final flac = File(flacPath).readAsBytesSync();
        files['s0/a.flac'] = flac;
        server.dropAfterBytes = flac.length ~/ 2;
        server.statusAfterDrop = 404;
        await player.setAudioNullUntimed(false);
        await player.openAll([Media(server.url('s0/a.flac'))], play: true);
        await waitUntil(
          () =>
              errors.any((e) => e is EndFileError) &&
              !player.state.playback.playWhenReady,
          timeout: const Duration(seconds: 20),
          reason: () => describe(),
        );
        server
          ..dropAfterBytes = null
          ..statusAfterDrop = null
          ..comeBack();
        await player.play();
        await waitUntil(
          () =>
              player.state.playback.position >
              const Duration(milliseconds: 300),
          reason: () => describe(),
        );
        expect(player.state.playback.playing, isTrue);
      }, timeout: const Timeout(Duration(seconds: 60)));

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
              // Once it ended the position starts over, before the index moves.
              final over = ended.any((e) => e.reason == MpvEndFileReason.eof);
              if (player.state.playback.playlist.index == 0 && !over) {
                positions.add(p);
              }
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
