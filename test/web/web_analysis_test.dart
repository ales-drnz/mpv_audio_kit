// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.
//
// player.analysis in the browser: the readers of the web module, on a file
// whose samples are known value by value.

@TestOn('browser')
library;

import 'dart:js_interop';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';

import '../_helpers/wav_builder.dart';
import 'web_module_helper.dart';

@JS('File')
extension type _File._(JSObject _) implements JSObject {
  external _File(JSArray<JSAny> parts, String name);
}

const _rate = 48000;

Media _file(String name, List<double> samples) => Media.fromBlob(
  _File(
    <JSAny>[
      Uint8List.fromList(wav([samples])).toJS,
    ].toJS,
    name,
  ),
);

Future<Player> _player() async {
  final player = Player();
  addTearDown(player.dispose);
  await player.ready;
  await player.setRawProperty('ao', 'null');
  return player;
}

void main() {
  late List<double> noise, tone;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadTestModule();
    MpvAudioKit.ensureInitialized(hotRestartCleanup: false);
    final random = math.Random(3);
    // 20 s of noise with a silence from 8 to 9.
    noise = Float32List.fromList([
      for (var i = 0; i < _rate * 20; i++)
        i >= _rate * 8 && i < _rate * 9 ? 0 : random.nextDouble() - 0.5,
    ]);
    tone = Float32List.fromList([
      for (var i = 0; i < _rate * 5; i++)
        0.25 * math.sin(2 * math.pi * 1000 * i / _rate),
    ]);
  });

  Future<void> openBoth(Player player) async {
    final loaded = player.stream.duration.firstWhere((d) => d > Duration.zero);
    await player.openAll([_file('a.wav', noise), _file('b.wav', tone)]);
    await loaded.timeout(const Duration(seconds: 10));
  }

  test('a read gives the samples, also while a waveform is drawn', () async {
    final player = await _player();
    await openBoth(player);
    final track = await player.analysis.openTrack();
    expect((track.sampleRate, track.channels, track.seeks), (_rate, 1, true));
    const perBin = 1280;
    var bin = 0;
    await for (final slice in track.waveform(
      first: 0,
      bins: noise.length ~/ perBin,
      samplesPerBin: perBin,
    )) {
      final first = noise.length - 500 - bin;
      final range = await track.read(first: first, count: 300);
      expect(range.samples, noise.sublist(first, first + 300));
      for (var b = 0; b < slice.bins; b++, bin++) {
        final part = noise.sublist(bin * perBin, (bin + 1) * perBin);
        expect(slice.min[b], part.reduce(math.min));
        expect(slice.max[b], part.reduce(math.max));
      }
    }
    expect(bin, noise.length ~/ perBin);
    await track.close();
  });

  test('an analysis of the track and of the next one', () async {
    final player = await _player();
    await openBoth(player);
    final own = await player.analysis.analyze(0).last;
    expect(own.duration, const Duration(seconds: 20));
    final silence = own.silences!.single;
    expect(silence.start.inMilliseconds, closeTo(8000, 10));
    expect(silence.end.inMilliseconds, closeTo(9000, 10));
    expect(own.energy!.values, hasLength(200));
    final next = await player.analysis.analyze(1).last;
    expect(next.duration, const Duration(seconds: 5));
    expect(next.loudness!.samplePeak, closeTo(0.25, 1e-3));
  });

  test('two players have the analysis of their own file', () async {
    final a = await _player();
    final b = await _player();
    Future<double> peak(Player p, Media media) async {
      final scan = p.stream.loudnessScan.firstWhere(
        (s) => s?.state == LoudnessScanState.ready,
      );
      await p.open(media);
      return (await scan.timeout(const Duration(seconds: 10)))!.samplePeak!;
    }

    final peaks = await Future.wait([
      peak(a, _file('a.wav', noise)),
      peak(b, _file('b.wav', tone)),
    ]);
    expect(peaks[0], closeTo(0.5, 1e-2));
    expect(peaks[1], closeTo(0.25, 1e-3));
  });

  test('a live source is live, and says why it is not read', () async {
    final player = await _player();
    final source = await player.openPcmStream(
      const PcmFormat(sampleRate: _rate, channels: 1),
      play: true,
    );
    source.add(Uint8List(_rate * 2));
    if (!player.state.playback.live) {
      await player.stream.live
          .firstWhere((live) => live)
          .timeout(const Duration(seconds: 10));
    }
    await expectLater(
      player.analysis.openTrack(),
      throwsA(
        isA<SamplesUnavailableException>().having(
          (e) => e.reason,
          'reason',
          SamplesUnavailableReason.notReopenable,
        ),
      ),
    );
    await source.close();
  });
}
