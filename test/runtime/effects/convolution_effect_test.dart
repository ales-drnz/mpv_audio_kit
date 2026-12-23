// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

// ConvolutionEffect through libmpv-r29 (amovie, afir, asplit, amix in a
// lavfi graph). The output is written by ao=pcm to a float WAV, played
// without real time, and compared sample by sample with what the response
// must give: a Dirac gives the input back, a delayed one delays it, the
// level holds at every rate of the input, a mono response reaches every
// channel, and the live gain survives a seek.

@TestOn('mac-os || linux || windows')
library;

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:test/test.dart';

import '../../_helpers/pcm_render.dart';
import '../../_helpers/setter_test_helpers.dart';
import '../../_helpers/wav_builder.dart';

void main() {
  runtimeSuite(() {
    libmpvReleaseGroup(29, 'ConvolutionEffect', () {
      late Directory dir;
      late Player player;

      setUp(() async {
        dir = Directory.systemTemp.createTempSync('mak_conv');
        player = await buildPlayer();
      });

      tearDown(() async {
        await player.dispose();
        dir.deleteSync(recursive: true);
      });

      late PcmRig rig;

      setUp(() => rig = PcmRig(player, dir));

      File write(String name, Uint8List bytes) => rig.write(name, bytes);

      Future<ImpulseResponse> irOf(
        List<List<double>> channels, {
        int rate = 48000,
        String name = 'ir.wav',
        int? mask,
      }) => rig.irOf(channels, rate: rate, name: name, mask: mask);

      Future<({int rate, List<Float64List> channels})> render(
        List<List<double>> input,
        List<AudioEffect> effects, {
        int rate = 48000,
      }) => rig.render(input, effects, rate: rate);

      test('a Dirac gives the input back', () async {
        final x = noise(48000);
        final ir = await irOf([dirac(256)]);
        final y = await render([x], [ConvolutionEffect(ir)]);
        expect(y.rate, 48000);
        final out = y.channels.single;
        var worst = 0.0;
        for (var i = 0; i < x.length; i++) {
          worst = math.max(worst, (out[i] - x[i]).abs());
        }
        expect(worst, lessThan(1e-5));
      }, timeout: const Timeout(Duration(seconds: 60)));

      test('a delayed Dirac delays by exactly its position', () async {
        final x = noise(48000);
        final ir = await irOf([dirac(1024, at: 480)]);
        expect(ir.analysis?.latencySamples, 480);
        final out = (await render(
          [x],
          [ConvolutionEffect(ir)],
        )).channels.single;
        for (var i = 0; i < 480; i++) {
          expect(out[i].abs(), lessThan(1e-5), reason: 'sample $i before');
        }
        var worst = 0.0;
        for (var i = 0; i < x.length - 480; i++) {
          worst = math.max(worst, (out[i + 480] - x[i]).abs());
        }
        expect(worst, lessThan(1e-5));
      }, timeout: const Timeout(Duration(seconds: 60)));

      // The response of 44.1 kHz on audio of other rates: the audio is
      // resampled to it, so the level holds (resampling the response
      // instead, afir's irfmt=input on its own, gave up to +8.6 dB).
      for (final rate in [44100, 48000, 96000, 192000]) {
        test('the level holds for audio at $rate Hz', () async {
          final x = sine(rate, rate, 997);
          final ir = await irOf([dirac(512, gain: 0.5)], rate: 44100);
          final y = await render([x], [ConvolutionEffect(ir)], rate: rate);
          expect(y.rate, 44100);
          final out = y.channels.single;
          // A second of the middle, past the resampler's edges.
          final level = rms(out, 4410, out.length - 4410);
          expect(db(level / rms(x)), closeTo(db(0.5), 0.05));
        }, timeout: const Timeout(Duration(seconds: 60)));
      }

      test('gainDb scales the convolved signal', () async {
        final x = sine(48000, 48000, 997);
        final ir = await irOf([dirac(64)]);
        final out = (await render(
          [x],
          [ConvolutionEffect(ir, gainDb: -6)],
        )).channels.single;
        expect(db(rms(out, 4800) / rms(x, 4800)), closeTo(-6, 0.01));
      }, timeout: const Timeout(Duration(seconds: 60)));

      test('a mono response reaches every channel of 5.1', () async {
        final x = [
          for (var c = 0; c < 6; c++) sine(48000, 48000, 200.0 + 100 * c),
        ];
        final ir = await irOf([dirac(64, gain: 0.5)]);
        final y = await render(x, [ConvolutionEffect(ir)]);
        expect(y.channels, hasLength(6));
        for (var c = 0; c < 6; c++) {
          expect(
            db(rms(y.channels[c], 4800) / rms(x[c], 4800)),
            closeTo(db(0.5), 0.05),
            reason: 'channel $c',
          );
        }
      }, timeout: const Timeout(Duration(seconds: 60)));

      test('a true stereo response crosses the channels', () async {
        final l = sine(48000, 48000, 300);
        final r = sine(48000, 48000, 700, level: 0.25);
        // LL 1, LR 0, RL 0.5, RR 0: out L = L + 0.5 R, out R = 0.
        final ir = await irOf([
          dirac(64),
          List<double>.filled(64, 0),
          dirac(64, gain: 0.5),
          List<double>.filled(64, 0),
        ]);
        final y = await render([l, r], [ConvolutionEffect(ir)]);
        expect(y.channels, hasLength(2));
        var worst = 0.0;
        for (var i = 0; i < 48000; i++) {
          worst = math.max(
            worst,
            (y.channels[0][i] - (l[i] + 0.5 * r[i])).abs(),
          );
        }
        expect(worst, lessThan(1e-4));
        expect(rms(y.channels[1]), lessThan(1e-5));
      }, timeout: const Timeout(Duration(seconds: 60)));

      test('a true stereo response with a mix keeps the dry stereo', () async {
        final l = sine(48000, 48000, 300);
        final r = sine(48000, 48000, 700, level: 0.25);
        // LL 1, LR 0, RL 0.5, RR 0, at half the mix: out L is half the
        // input plus half of L + 0.5 R, out R half the input alone.
        final silent = List<double>.filled(64, 0);
        final ir = await irOf([
          dirac(64),
          silent,
          dirac(64, gain: 0.5),
          silent,
        ]);
        final y = await render([l, r], [ConvolutionEffect(ir, mix: 0.5)]);
        expect(y.channels, hasLength(2));
        final wantL = [for (var i = 0; i < l.length; i++) l[i] + 0.25 * r[i]];
        expect(worstError(y.channels[0], wantL), lessThan(1e-4));
        expect(worstError(y.channels[1], r, gain: 0.5), lessThan(1e-4));
      }, timeout: const Timeout(Duration(seconds: 60)));

      test('mix blends the input with the convolved signal', () async {
        final x = noise(48000);
        final ir = await irOf([dirac(64, gain: 2)]);
        final out = (await render(
          [x],
          [ConvolutionEffect(ir, mix: 0.25)],
        )).channels.single;
        // 0.75 of the input and 0.25 of twice the input.
        var worst = 0.0;
        for (var i = 0; i < x.length; i++) {
          worst = math.max(worst, (out[i] - 1.25 * x[i]).abs());
        }
        expect(worst, lessThan(1e-4));
      }, timeout: const Timeout(Duration(seconds: 60)));

      test('a path with spaces, quotes, colons and brackets plays', () async {
        final x = noise(4800);
        // Windows forbids a colon in a name: there the drive (C:) is the
        // colon of the path.
        final name = Platform.isWindows ? "a b'cd[e],f;g" : "a b'c:d[e],f;g";
        final odd = Directory('${dir.path}/$name')..createSync();
        final file = File('${odd.path}/ir.wav')
          ..writeAsBytesSync(wav([dirac(64, at: 10)]));
        final ir = await ImpulseResponse.load(file.path);
        final out = (await render(
          [x],
          [ConvolutionEffect(ir)],
        )).channels.single;
        expect((out[10 + 100] - x[100]).abs(), lessThan(1e-5));
      }, timeout: const Timeout(Duration(seconds: 60)));

      test(
        'a backslash and a space at the end stay in the name',
        () async {
          // Outside Windows both are characters of a file name: the graph
          // opens this file, not a/b.wav nor ir.wav.
          final x = noise(4800);
          File('${dir.path}/a/b.wav')
            ..createSync(recursive: true)
            ..writeAsBytesSync(wav([dirac(64, at: 40)]));
          for (final name in [r'a\b.wav', 'ir.wav ']) {
            final file = File('${dir.path}/$name')
              ..writeAsBytesSync(wav([dirac(64, at: 10)]));
            final ir = await ImpulseResponse.load(file.path);
            final out = (await render(
              [x],
              [ConvolutionEffect(ir)],
            )).channels.single;
            expect(
              (out[10 + 100] - x[100]).abs(),
              lessThan(1e-5),
              reason: name,
            );
          }
        },
        skip: Platform.isWindows ? 'a separator on Windows' : null,
        timeout: const Timeout(Duration(seconds: 60)),
      );

      // af-command on a graph is kept by af_command_args V2 and played
      // again when lavfi rebuilds the graph (at a seek).
      test('a live gain survives a seek', () async {
        final src = write('long.wav', wav([sine(48000 * 8, 48000, 997)]));
        final ir = await irOf([dirac(64)]);
        await player.setRawProperty('ao-null-buffer', '0.05');
        final effect = ConvolutionEffect(ir, mix: 0.999);
        await player.setAudioEffects([effect]);
        await openAndWaitForLoad(player, src.path);
        await player.play();
        await player.updateAudioEffects((l) => [effect.copyWith(gainDb: -12)]);
        await player.seek(const Duration(seconds: 4));
        await player.stream.seekCompleted.first.timeout(
          const Duration(seconds: 5),
        );
        final levels = <double>[];
        final sub = player.stream.pcm.listen((f) {
          levels.add(rms(f.samples.map((s) => s.toDouble()).toList()));
        });
        await waitUntil(() => levels.length >= 10);
        await sub.cancel();
        expect(levels, isNotEmpty);
        // 0.5 · (0.001 + 0.999 · 10^(-12/20)) / √2 of the sine.
        final want = 0.5 / math.sqrt(2) * (0.001 + 0.999 * 0.251189);
        final got = levels.reduce(math.max);
        expect(db(got / want), closeTo(0, 0.5));
      }, timeout: const Timeout(Duration(seconds: 60)));

      /// The `af-command`s mpv ran during [body], as `option value`, from
      /// its debug log, once [count] of them arrived.
      Future<List<String>> commands(
        int count,
        Future<void> Function() body,
      ) async {
        final seen = <String>[];
        player.setLogLevel(LogLevel.debug);
        final sub = player.stream.log.listen((e) {
          final m = RegExp(
            r'^Run command: af-command, .*args=\[label="[^"]*", '
            r'command="([^"]*)", argument="([^"]*)"',
          ).firstMatch(e.text);
          if (m != null) seen.add('${m[1]} ${m[2]}');
        });
        try {
          await body();
          await waitUntil(() => seen.length >= count, reason: () => '$seen');
        } finally {
          await sub.cancel();
          player.setLogLevel(LogLevel.off);
        }
        return seen;
      }

      Future<ConvolutionEffect> playing() async {
        final src = write('long.wav', wav([sine(48000 * 8, 48000, 997)]));
        final effect = ConvolutionEffect(await irOf([dirac(64)]), mix: 0.5);
        await player.setAudioEffects([effect]);
        await openAndWaitForLoad(player, src.path);
        await player.play();
        return effect;
      }

      test('a file that starts during a ramp keeps its target', () async {
        // The ramp moves the graph step by step; the check of a new file
        // must not take that for a chain someone else wrote and rebuild
        // the graph (opening the response again), and the new file plays
        // at the target.
        final src = write('long.wav', wav([sine(48000 * 8, 48000, 997)]));
        final next = write('next.wav', wav([sine(48000 * 8, 48000, 997)]));
        await player.setRawProperty('ao-null-buffer', '0.05');
        final effect = ConvolutionEffect(await irOf([dirac(64)]), mix: 0.999);
        await player.setAudioEffects([effect]);
        await openAndWaitForLoad(player, src.path);
        await player.play();
        final sets = <String>[];
        player.setLogLevel(LogLevel.debug);
        final sub = player.stream.log.listen((e) {
          if (e.text.startsWith('Run command: af, ')) sets.add(e.text);
        });
        final levels = <double>[];
        StreamSubscription<PcmFrame>? pcm;
        try {
          final change = player.setAudioEffects([effect.copyWith(gainDb: -12)]);
          await player.open(Media(next.path), play: true);
          await change;
          await waitUntil(
            () =>
                player.state.playback.position >
                const Duration(milliseconds: 500),
          );
          pcm = player.stream.pcm.listen((f) {
            levels.add(rms(f.samples.map((s) => s.toDouble()).toList()));
          });
          await waitUntil(() => levels.length >= 10);
        } finally {
          await pcm?.cancel();
          await sub.cancel();
          player.setLogLevel(LogLevel.off);
        }
        expect(sets, isEmpty, reason: 'no rebuild');
        final want = 0.5 / math.sqrt(2) * (0.001 + 0.999 * 0.251189);
        expect(db(levels.reduce(math.max) / want), closeTo(0, 0.5));
      }, timeout: const Timeout(Duration(seconds: 60)));

      test('a live change ramps, then lands on its target', () async {
        final effect = await playing();
        final seen = await commands(5, () async {
          await player.setAudioEffects([effect.copyWith(mix: 0.6)]);
        });
        expect(seen, [
          'weights 0.48 0.52',
          'weights 0.46 0.54',
          'weights 0.44 0.56',
          'weights 0.42 0.58',
          'weights 0.4 0.6',
        ]);
      }, timeout: const Timeout(Duration(seconds: 30)));

      test('a write during a ramp lands it first, then ramps on', () async {
        final effect = await playing();
        final seen = await commands(7, () async {
          final first = player.setAudioEffects([effect.copyWith(gainDb: -60)]);
          await player.setAudioEffects([
            effect.copyWith(gainDb: -60, mix: 0.6),
          ]);
          await first;
        });
        expect(seen, [
          'wet 0.8',
          'wet 0',
          'weights 0.48 0.52',
          'weights 0.46 0.54',
          'weights 0.44 0.56',
          'weights 0.42 0.58',
          'weights 0.4 0.6',
        ]);
        expect(player.state.settings.audioEffects, [
          effect.copyWith(gainDb: -60, mix: 0.6),
        ]);
      }, timeout: const Timeout(Duration(seconds: 30)));

      test('a dispose during a ramp ends the write', () async {
        final effect = await playing();
        final write = player.setAudioEffects([effect.copyWith(mix: 0)]);
        await player.dispose();
        // The ramp sends its target to a closed client, which answers at
        // once: the write ends instead of waiting for steps never sent.
        await write.timeout(const Duration(seconds: 5));
        // tearDown disposes again, which is a no-op.
      }, timeout: const Timeout(Duration(seconds: 30)));

      test('a ramp of both values lands both targets', () async {
        final effect = await playing();
        final seen = await commands(10, () async {
          await player.setAudioEffects([
            effect.copyWith(gainDb: -60, mix: 0.6),
          ]);
        });
        expect(seen.where((c) => c.startsWith('wet ')), [
          'wet 0.8',
          'wet 0.6',
          'wet 0.4',
          'wet 0.2',
          'wet 0',
        ]);
        expect(seen.last, 'weights 0.4 0.6');
        expect(
          await player.getRawProperty('af'),
          contains('aek_convolution_0'),
          reason: 'the stage stays in the chain, changed in place',
        );
      }, timeout: const Timeout(Duration(seconds: 30)));

      test(
        'a response file gone before the write keeps the old chain',
        () async {
          final f = write('gone.wav', wav([dirac(64)]));
          final ir = await ImpulseResponse.load(f.path);
          f.deleteSync();
          final src = write('in.wav', wav([noise(48000)]));
          await openAndWaitForLoad(player, src.path);
          await expectLater(
            player.setAudioEffects([ConvolutionEffect(ir)]),
            throwsA(
              isA<ImpulseResponseException>().having(
                (e) => e.reason,
                'reason',
                ImpulseResponseError.unreadable,
              ),
            ),
          );
          expect(player.state.settings.audioEffects, isEmpty);
        },
        timeout: const Timeout(Duration(seconds: 30)),
      );

      test(
        'a response file gone is refused with nothing playing too',
        () async {
          // mpv only stores a chain while idle, and the next load would
          // fail on it: the write refuses it first.
          final f = write('gone_idle.wav', wav([dirac(64)]));
          final ir = await ImpulseResponse.load(f.path);
          final hrir = await ImpulseResponse.load(
            write('h.wav', wav([dirac(64), dirac(64)])).path,
          );
          f.deleteSync();
          await expectLater(
            player.setAudioEffects([ConvolutionEffect(ir)]),
            throwsA(isA<ImpulseResponseException>()),
          );
          File(hrir.path).deleteSync();
          await expectLater(
            player.setAudioEffects([
              HeadphoneEffect(
                map: const [
                  HeadphoneSpeaker.frontLeft,
                  HeadphoneSpeaker.frontRight,
                ],
                hrirs: [hrir, hrir],
              ),
            ]),
            throwsA(isA<ImpulseResponseException>()),
          );
          // A disabled stage opens no file.
          await player.setAudioEffects([ConvolutionEffect(ir, enabled: false)]);
          expect(player.state.settings.audioEffects, hasLength(1));
        },
        timeout: const Timeout(Duration(seconds: 30)),
      );
    });
  });
}
