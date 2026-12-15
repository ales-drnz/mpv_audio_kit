// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mpv_audio_kit/src/effects/impulse_response.dart';

import '../../_helpers/wav_builder.dart';

/// A FLAC file of its STREAMINFO only.
Uint8List flac({
  required int rate,
  required int channels,
  required int bits,
  required int samples,
}) {
  final b = ByteData(8 + 34);
  'fLaC'.codeUnits.asMap().forEach(b.setUint8);
  b
    ..setUint8(4, 0x80) // last block, STREAMINFO
    ..setUint8(7, 34);
  const i = 8;
  b
    ..setUint8(i + 10, rate >> 12)
    ..setUint8(i + 11, (rate >> 4) & 0xFF)
    ..setUint8(
      i + 12,
      ((rate & 0x0F) << 4) | ((channels - 1) << 1) | ((bits - 1) >> 4),
    )
    ..setUint8(i + 13, (((bits - 1) & 0x0F) << 4) | ((samples >> 32) & 0x0F))
    ..setUint32(i + 14, samples & 0xFFFFFFFF);
  return b.buffer.asUint8List();
}

List<double> dirac(int length, {int at = 0, double gain = 1}) =>
    List<double>.filled(length, 0)..[at] = gain;

IrHeader header(Uint8List bytes) => parseImpulseResponseHeader('t', bytes);

ImpulseResponseAnalysis analyse(Uint8List bytes) =>
    analyseWav(bytes, header(bytes));

Matcher throwsIr(ImpulseResponseError reason) => throwsA(
  isA<ImpulseResponseException>().having((e) => e.reason, 'reason', reason),
);

void main() {
  group('header', () {
    test('a float WAV gives its rate, channels and frames', () {
      final h = header(wav([dirac(4800), dirac(4800)], rate: 96000));
      expect(
        (h.format, h.sampleRate, h.channels, h.frames, h.channelMask),
        (ImpulseResponseFormat.wav, 96000, 2, 4800, null),
      );
    });

    test('WAVE_FORMAT_EXTENSIBLE gives its speaker mask', () {
      final h = header(wav([dirac(100)], mask: 0x4));
      expect((h.channelMask, h.isFloat), (0x4, true));
    });

    test('every PCM and float width reads the same Dirac', () {
      for (final (bits, isFloat) in [
        (8, false),
        (16, false),
        (24, false),
        (32, false),
        (32, true),
        (64, true),
      ]) {
        final bytes = wav(
          [dirac(64, at: 3, gain: 0.5)],
          bits: bits,
          isFloat: isFloat,
        );
        final s = wavChannels(bytes, header(bytes)).single;
        expect(s[3], closeTo(0.5, 1 / 64), reason: '$bits bits');
        expect(s.where((v) => v.abs() > 1 / 64), hasLength(1));
      }
    });

    test('a FLAC gives its STREAMINFO', () {
      final h = header(flac(rate: 44100, channels: 2, bits: 24, samples: 9000));
      expect(
        (h.format, h.sampleRate, h.channels, h.frames, h.bitsPerSample),
        (ImpulseResponseFormat.flac, 44100, 2, 9000, 24),
      );
    });

    test('anything else is refused with its reason', () {
      expect(
        () => header(Uint8List.fromList('OggS0000000000'.codeUnits)),
        throwsIr(ImpulseResponseError.unsupportedFormat),
      );
      expect(
        () => header(wav([dirac(8)], bits: 16)),
        throwsIr(ImpulseResponseError.unsupportedFormat),
      );
      expect(
        () => header(wav([for (var c = 0; c < 19; c++) dirac(8)])),
        throwsIr(ImpulseResponseError.unsupportedChannels),
      );
      expect(
        () => header(wav([<double>[]])),
        throwsIr(ImpulseResponseError.empty),
      );
      expect(
        () => header(
          flac(rate: 48000, channels: 1, bits: 16, samples: 48000 * 61),
        ),
        throwsIr(ImpulseResponseError.tooLong),
      );
    });

    test('an odd chunk before fmt is skipped with its pad byte', () {
      // A LIST chunk of 3 bytes, padded to 4, as DAWs write them.
      final plain = wav([dirac(16, at: 5)]);
      final list = Uint8List.fromList([
        ...'LIST'.codeUnits,
        3,
        0,
        0,
        0,
        ...'abc'.codeUnits,
        0,
      ]);
      final bytes = Uint8List.fromList([
        ...plain.sublist(0, 12),
        ...list,
        ...plain.sublist(12),
      ]);
      ByteData.sublistView(bytes).setUint32(4, bytes.length - 8, Endian.little);
      final h = header(bytes);
      expect((h.sampleRate, h.channels, h.frames), (48000, 1, 16));
      expect(analyse(bytes).latencySamples, 5);
    });

    test('a data size past the end holds the whole frames there', () {
      // Streamed, without its length; and cut in the middle of a frame.
      final bytes = wav([dirac(16, at: 3), dirac(16, at: 9, gain: 0.5)]);
      ByteData.sublistView(bytes).setUint32(40, 0xFFFFFFFF, Endian.little);
      expect(header(bytes).frames, 16);
      final cut = bytes.sublist(0, bytes.length - 5);
      expect(header(cut).frames, 15);
      expect(analyse(cut).latencySamples, 3);
    });

    test('a WAV without a rate, a fmt or a data chunk is refused', () {
      final noRate = wav([dirac(8)], rate: 0);
      expect(
        () => header(noRate),
        throwsIr(ImpulseResponseError.unsupportedFormat),
      );
      // The chunks renamed, so the reader skips them as unknown ones.
      final noFmt = wav([dirac(8)])..setAll(12, 'junk'.codeUnits);
      expect(
        () => header(noFmt),
        throwsIr(ImpulseResponseError.unsupportedFormat),
      );
      final noData = wav([dirac(8)])..setAll(36, 'junk'.codeUnits);
      expect(() => header(noData), throwsIr(ImpulseResponseError.empty));
    });

    test('an extensible fmt chunk cut short is refused, not read past', () {
      // The fmt chunk says 40 bytes, the file ends 2 bytes into its
      // extension.
      final full = wav([dirac(8)], mask: 0x4);
      final cut = full.sublist(0, 20 + 18);
      // An ImpulseResponseException (no data chunk follows), not a
      // RangeError from reading the extension.
      expect(() => header(cut), throwsA(isA<ImpulseResponseException>()));
    });

    test('a block align that is not the size of a frame is refused', () {
      for (final align in [1, 12]) {
        final bytes = wav([dirac(8), dirac(8)], bits: 16, isFloat: false);
        ByteData.sublistView(bytes).setUint16(32, align, Endian.little);
        expect(
          () => header(bytes),
          throwsIr(ImpulseResponseError.unsupportedFormat),
          reason: 'align $align',
        );
      }
    });

    test('a mask that does not name the channels is left out', () {
      // As FFmpeg's WAV reader: the default layout of the count instead.
      expect(header(wav([dirac(8), dirac(8)], mask: 0x7)).channelMask, null);
      expect(header(wav([dirac(8), dirac(8)], mask: 0x3)).channelMask, 0x3);
      // A speaker past the 18 of the WAV spec (SPEAKER_ALL among them).
      expect(
        header(wav([dirac(8), dirac(8)], mask: 0x80000001)).channelMask,
        null,
      );
    });

    test('a fmt chunk after the data is read', () {
      final plain = wav([dirac(16, at: 2)]);
      // RIFF header, then data, then fmt.
      final fmt = plain.sublist(12, 12 + 24);
      final data = plain.sublist(36);
      final bytes = Uint8List.fromList([
        ...plain.sublist(0, 12),
        ...data,
        ...fmt,
      ]);
      final h = header(bytes);
      expect((h.sampleRate, h.channels, h.frames), (48000, 1, 16));
      expect(analyse(bytes).latencySamples, 2);
    });

    test('a multichannel HRIR set of up to 9 speakers loads', () {
      final h = header(wav([for (var c = 0; c < 18; c++) dirac(8)]));
      expect(h.channels, 18);
      expect(
        () => header(wav([for (var c = 0; c < 19; c++) dirac(8)])),
        throwsIr(ImpulseResponseError.unsupportedChannels),
      );
    });

    test('a FLAC whose first block is not STREAMINFO is refused', () {
      final b = flac(rate: 48000, channels: 1, bits: 16, samples: 8);
      b[4] = 0x81; // last block, PADDING
      expect(() => header(b), throwsIr(ImpulseResponseError.unsupportedFormat));
      expect(
        () => header(b.sublist(0, 20)),
        throwsIr(ImpulseResponseError.unsupportedFormat),
      );
    });
  });

  group('values', () {
    const a = ImpulseResponseAnalysis(
      latencySamples: 24,
      phase: ImpulseResponsePhase.minimum,
      peakGainDb: 1.5,
      dcGainDb: 0,
      l1GainDb: 2,
    );
    const r = ImpulseResponse(
      path: '/ir/room.wav',
      format: ImpulseResponseFormat.wav,
      sampleRate: 48000,
      channels: 2,
      frames: 480,
      analysis: a,
    );

    test('two equal responses are equal and hash alike', () {
      const b = ImpulseResponse(
        path: '/ir/room.wav',
        format: ImpulseResponseFormat.wav,
        sampleRate: 48000,
        channels: 2,
        frames: 480,
        analysis: ImpulseResponseAnalysis(
          latencySamples: 24,
          phase: ImpulseResponsePhase.minimum,
          peakGainDb: 1.5,
          dcGainDb: 0,
          l1GainDb: 2,
        ),
      );
      expect(b, r);
      expect(b.hashCode, r.hashCode);
      expect(b.analysis.hashCode, a.hashCode);
      expect(
        r,
        isNot(
          const ImpulseResponse(
            path: '/ir/room.wav',
            format: ImpulseResponseFormat.wav,
            sampleRate: 48000,
            channels: 2,
            frames: 480,
            channelMask: 3,
            analysis: a,
          ),
        ),
      );
    });

    test('toString names every field', () {
      expect(
        '$a',
        'ImpulseResponseAnalysis(latencySamples: 24, '
            'phase: ImpulseResponsePhase.minimum, peakGainDb: 1.5, '
            'dcGainDb: 0.0, l1GainDb: 2.0)',
      );
      expect('$r', allOf(contains('/ir/room.wav'), contains('48000')));
      expect(
        '${const ImpulseResponseException('x.wav', ImpulseResponseError.empty, 'no data')}',
        'ImpulseResponseException(x.wav, ImpulseResponseError.empty): no data',
      );
    });
  });

  group('analysis', () {
    test('a Dirac at the start is 0 dB everywhere, minimum phase, no '
        'latency', () {
      final a = analyse(wav([dirac(4096)]));
      expect(a.latencySamples, 0);
      expect(a.phase, ImpulseResponsePhase.minimum);
      expect(a.peakGainDb, closeTo(0, 1e-9));
      expect(a.dcGainDb, closeTo(0, 1e-9));
      expect(a.l1GainDb, closeTo(0, 1e-9));
      expect(a.suggestedPreampDb, 0);
    });

    test('a delayed Dirac says where its peak is', () {
      final a = analyse(wav([dirac(48000, at: 3000)]));
      expect(a.latencySamples, 3000);
      expect(a.phase, ImpulseResponsePhase.mixed);
    });

    test('a peak in the middle without symmetry is mixed phase', () {
      // A tail after the peak only, as a reverb with a long pre-delay.
      final h = Float64List(1001);
      for (var i = 500; i < 1001; i++) {
        h[i] = math.pow(0.99, i - 500).toDouble();
      }
      final a = analyseChannels([h], 48000);
      expect(a.latencySamples, 500);
      expect(a.phase, ImpulseResponsePhase.mixed);
    });

    test('the peak of the spectrum is read between two bins', () {
      // A resonance at 1001.3 Hz, off every bin of the padded transform.
      const n = 2048;
      final h = Float64List(n);
      for (var i = 0; i < n; i++) {
        h[i] = math.pow(0.995, i) * math.cos(2 * math.pi * 1001.3 * i / 48000);
      }
      // The magnitude of the response on a grid 64 times finer.
      var top = 0.0;
      for (var k = 0; k < n * 64; k++) {
        final w = math.pi * k / (n * 64);
        var re = 0.0;
        var im = 0.0;
        for (var i = 0; i < n; i += 1) {
          re += h[i] * math.cos(w * i);
          im -= h[i] * math.sin(w * i);
        }
        top = math.max(top, math.sqrt(re * re + im * im));
        // The resonance is near 1001 Hz: the rest of the grid is lower.
        if (k > n * 64 * 1100 / 24000) break;
      }
      final a = analyseChannels([h], 48000);
      expect(a.peakGainDb, closeTo(20 * math.log(top) / math.ln10, 0.1));
      expect(a.suggestedPreampDb, closeTo(-a.peakGainDb!, 1e-12));
    });

    test('past the largest transform there is no peak, the L1 bound '
        'stands in', () {
      final h = Float64List((1 << 22) + 1)
        ..[0] = 1
        ..[1] = 1;
      final a = analyseChannels([h], 48000);
      expect(a.peakGainDb, isNull);
      expect(a.l1GainDb, closeTo(6.0206, 1e-3));
      expect(a.suggestedPreampDb, closeTo(-6.0206, 1e-3));
    });

    test('a silent response has no level, and nothing to lower', () {
      final a = analyseChannels([Float64List(64)], 48000);
      expect(a.peakGainDb, double.negativeInfinity);
      expect(a.l1GainDb, double.negativeInfinity);
      expect(a.suggestedPreampDb, 0);
    });

    test('a symmetric response peaking in the middle is linear phase', () {
      const n = 1025;
      final h = [
        for (var i = 0; i < n; i++)
          // A windowed sinc centred on sample 512.
          (i == 512 ? 1.0 : math.sin(0.3 * (i - 512)) / (0.3 * (i - 512))) *
              (0.5 - 0.5 * math.cos(2 * math.pi * i / (n - 1))),
      ];
      final a = analyse(wav([h]));
      expect(a.latencySamples, 512);
      expect(a.phase, ImpulseResponsePhase.linear);
    });

    test('the levels of a response with gain', () {
      // Two taps of 1: 6 dB at DC and at the peak of |H|, 6 dB of L1.
      final h = List<double>.filled(64, 0)
        ..[0] = 1
        ..[1] = 1;
      final a = analyse(wav([h]));
      expect(a.dcGainDb, closeTo(6.0206, 1e-3));
      expect(a.l1GainDb, closeTo(6.0206, 1e-3));
      expect(a.peakGainDb, closeTo(6.0206, 1e-3));
      expect(a.suggestedPreampDb, closeTo(-6.0206, 1e-3));
    });

    test('a response of opposite taps has no DC and a peak at Nyquist', () {
      final h = List<double>.filled(64, 0)
        ..[0] = 0.5
        ..[1] = -0.5;
      final a = analyse(wav([h]));
      expect(a.dcGainDb, double.negativeInfinity);
      expect(a.peakGainDb, closeTo(0, 1e-3));
      expect(a.l1GainDb, closeTo(0, 1e-9));
    });

    test('several channels give the largest of their levels', () {
      final a = analyse(wav([dirac(256, gain: 0.5), dirac(256, at: 10)]));
      expect(a.dcGainDb, closeTo(0, 1e-9));
      expect(a.latencySamples, 10);
    });
  });

  group('load', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('mak_ir_'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('a WAV file loads with its analysis', () async {
      final f = File('${dir.path}/room.wav')
        ..writeAsBytesSync(wav([dirac(2400, at: 24)], rate: 44100));
      final ir = await ImpulseResponse.load(f.path);
      expect(ir.path, f.path);
      expect(
        (ir.format, ir.sampleRate, ir.channels, ir.frames),
        (ImpulseResponseFormat.wav, 44100, 1, 2400),
      );
      expect(ir.duration, const Duration(microseconds: 54422));
      expect(ir.analysis?.latencySamples, 24);
    });

    test('a file:// URL loads the file', () async {
      final f = File('${dir.path}/a b.wav')..writeAsBytesSync(wav([dirac(8)]));
      final ir = await ImpulseResponse.load(Uri.file(f.path).toString());
      // The path mpv stores for the URL: forward slashes on Windows too.
      expect(ir.path, f.path.replaceAll(r'\', '/'));
    });

    test('a FLAC loads without an analysis', () async {
      final f = File('${dir.path}/hrir.flac')
        ..writeAsBytesSync(
          flac(rate: 48000, channels: 2, bits: 24, samples: 512),
        );
      final ir = await ImpulseResponse.load(f.path);
      expect(
        (ir.format, ir.channels, ir.analysis),
        (ImpulseResponseFormat.flac, 2, null),
      );
    });

    test('a descriptor is refused, a URI that does not resolve unreadable', () {
      expect(
        ImpulseResponse.load('fd://3'),
        throwsIr(ImpulseResponseError.unsupportedSource),
      );
      // No Flutter binding in a unit test: the bundle cannot be read.
      expect(
        ImpulseResponse.load('asset://assets/room.wav'),
        throwsIr(ImpulseResponseError.unreadable),
      );
    });

    test('a content:// URI is refused before it opens a descriptor', () {
      expect(
        ImpulseResponse.load('content://media/external/audio/1'),
        throwsIr(ImpulseResponseError.unsupportedSource),
      );
    });

    test('a missing file is unreadable', () {
      expect(
        ImpulseResponse.load('${dir.path}/none.wav'),
        throwsIr(ImpulseResponseError.unreadable),
      );
    });
  });
}
