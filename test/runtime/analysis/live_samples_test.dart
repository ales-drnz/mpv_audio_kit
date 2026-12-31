// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

// The samples of a radio, on the real engine: they are those it sent, at the
// place its clock gives them, and the server is asked once.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:test/test.dart';

import '../../_helpers/range_http_server.dart';
import '../../_helpers/setter_test_helpers.dart';
import '../../_helpers/wait_until.dart';
import '../../_helpers/wav_builder.dart';

const _rate = 48000;

void main() {
  runtimeSuite(() {
    libmpvReleaseGroup(38, 'the samples of a radio', () {
      late Float32List sent;
      late Uint8List file;
      late Player player;
      late RangeHttpServer server;

      setUpAll(() {
        final random = math.Random(7);
        sent = Float32List.fromList([
          for (var i = 0; i < _rate * 20; i++) random.nextDouble() - 0.5,
        ]);
        file = wav([sent]);
        // A length no file has, as an encoder on the air writes it.
        ByteData.sublistView(file)
          ..setUint32(4, 0xFFFFFFFF, Endian.little)
          ..setUint32(40, 0xFFFFFFFF, Endian.little);
      });

      setUp(() async {
        server = await RangeHttpServer.start({
          'radio.wav': file,
        }, mode: ServeMode.chunked);
        server.bytesPerSecond = 2 * _rate * 4;
        player = await buildPlayer();
      });

      tearDown(() async {
        await player.dispose();
        await server.close();
      });

      void expectSent(TrackSamples track, SampleRange range) {
        final from = track.sampleAt(Duration.zero);
        for (var i = 0; i < range.count; i++) {
          if (range.samples[i] != sent[range.first - from + i]) {
            fail('sample ${range.first + i} is another one');
          }
        }
      }

      test('are read while it plays, and it is not measured', () async {
        await player.open(Media(server.url('radio.wav')), play: true);
        final track = await player.analysis.openTrack();
        expect(track.duration, isNull);
        expect(track.growth.growing, isTrue);
        expect(track.positionOf(0), Duration.zero);
        expectSent(track, await track.read(first: 0, count: _rate));
        // It waits for what the radio did not send yet.
        expectSent(track, await track.read(first: _rate * 5, count: 4000));
        final here = track.sampleAt(player.state.playback.position);
        expect(here, inInclusiveRange(0, track.growth.samples));
        await expectLater(
          player.analysis.analyze(0),
          emitsError(
            isA<SamplesUnavailableException>().having(
              (e) => e.reason,
              'reason',
              SamplesUnavailableReason.notReopenable,
            ),
          ),
        );
        expect(server.gets('/radio.wav'), hasLength(1));
      });

      test('begin at the first one the player keeps', () async {
        await player.setRawProperty('demuxer-donate-buffer', 'no');
        await player.setRawProperty('demuxer-max-back-bytes', '200000');
        await player.open(Media(server.url('radio.wav')), play: true);
        await waitUntil(
          () => player.state.playback.position > const Duration(seconds: 4),
          timeout: const Duration(seconds: 15),
          reason: 'it plays past what it keeps',
        );
        final track = await player.analysis.openTrack();
        expect(track.positionOf(0), greaterThan(Duration.zero));
        expect(track.positionOf(0), lessThan(player.state.playback.position));
        expectSent(
          track,
          await track.read(first: track.growth.samples - 9600, count: 9600),
        );
        expect(server.gets('/radio.wav'), hasLength(1));
      });
    });
  });
}
