// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.
//
// Writes the lavfi stage of every typed effect corner and sample to the
// file in MAK_AF_CORNERS_OUT, one per line: a name, the filter and its
// options, separated by tabs. The corners are those of
// audio_effects_param_ranges_test (min and max of every numeric option),
// the samples every filter at its defaults and the curated presets.
//
// libmpv-scripts runs each line on a libavfilter built with
// AddressSanitizer, where a filter that reads or writes out of its buffers
// stops with a report (verify/tests/filter_bounds_test.sh --sweep). The
// heap corruption of anlmdn and crossfeed at the end of a stream was found
// so. Run through tool/asan/af_corners.sh, not by `flutter test`.

library;

import 'dart:io';

import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:test/test.dart';

import '../../test/generated/_audio_effects_param_corners.dart';

void main() {
  final out = Platform.environment['MAK_AF_CORNERS_OUT'];

  test('writes the lavfi stage of every effect corner and sample', () {
    final seen = <String>{};
    final lines = <String>[];
    final skipped = <String>[];
    for (final corner in [...kFilterParamCorners, ...kFilterSamples]) {
      for (final (i, effect) in corner.bundle.indexed) {
        final stage = effect.toFilterString();
        final name = corner.bundle.length == 1
            ? '${corner.filter}.${corner.label}'
            : '${corner.filter}.${corner.label}#$i';
        if (!stage.startsWith('lavfi-')) {
          skipped.add('$name: $stage');
          continue;
        }
        final body = stage.substring('lavfi-'.length);
        final eq = body.indexOf('=');
        final filter = eq < 0 ? body : body.substring(0, eq);
        final options = eq < 0
            ? ''
            : [
                for (final (key, value) in _mpvOptions(body.substring(eq + 1)))
                  '$key=${_lavfiValue(value)}',
              ].join(':');
        if (seen.add('$filter\t$options')) {
          lines.add('$name\t$filter\t$options');
        }
      }
    }
    for (final (name, effect) in _graphStages()) {
      lines.add('$name\tgraph\t${_sweepGraph(effect)}');
    }
    File(out!).writeAsStringSync('${lines.join('\n')}\n');
    stdout.writeln('${lines.length} stages written to $out');
    for (final s in skipped) {
      stdout.writeln('not a lavfi stage, left out: $s');
    }
    expect(lines, isNotEmpty);
  }, skip: out == null ? 'MAK_AF_CORNERS_OUT is not set' : null);
}

/// The `key=value` pairs of an mpv filter's options, unquoted as mpv reads
/// them (m_option.c, the key-value list): a value is `"..."` with C
/// escapes, `[...]` up to the first `]`, `%n%` and n bytes, or plain up to
/// the next `:`. mpv sets each pair on the filter on its own.
List<(String, String)> _mpvOptions(String s) {
  final pairs = <(String, String)>[];
  var i = 0;
  while (i < s.length) {
    final eq = s.indexOf('=', i);
    if (eq < 0) throw FormatException('no = in options', s, i);
    final key = s.substring(i, eq);
    i = eq + 1;
    String value;
    final length = RegExp(r'%(\d+)%').matchAsPrefix(s, i);
    if (length != null) {
      final n = int.parse(length.group(1)!);
      value = s.substring(length.end, length.end + n);
      i = length.end + n;
    } else if (s.startsWith('[', i)) {
      final end = s.indexOf(']', i);
      if (end < 0) throw FormatException('unclosed [', s, i);
      value = s.substring(i + 1, end);
      i = end + 1;
    } else if (s.startsWith('"', i)) {
      final buf = StringBuffer();
      i++;
      while (s[i] != '"') {
        if (s[i] == r'\') {
          i++;
          buf.write(switch (s[i]) {
            'n' => '\n',
            't' => '\t',
            _ => s[i],
          });
        } else {
          buf.write(s[i]);
        }
        i++;
      }
      value = buf.toString();
      i++;
    } else {
      final end = s.indexOf(':', i);
      value = s.substring(i, end < 0 ? s.length : end);
      i = end < 0 ? s.length : end;
    }
    pairs.add((key, value));
    if (i < s.length) {
      if (s[i] != ':') throw FormatException('expected :', s, i);
      i++;
    }
  }
  return pairs;
}

/// [value] as one token of libavfilter's option string: quoted when it is
/// empty or holds a character the parser splits or unescapes on.
String _lavfiValue(String value) =>
    value.isNotEmpty && !RegExp(r"[:=\\',;\[\]\s]").hasMatch(value)
    ? value
    : "'${value.replaceAll("'", r"'\''")}'";

/// A response of [channels] at [rate], [seconds] long, at a fake path:
/// the sweep makes the samples itself.
ImpulseResponse _ir(int channels, {int rate = 48000, double seconds = 0.05}) =>
    ImpulseResponse(
      path: '/ir/${channels}ch_$rate.wav',
      format: ImpulseResponseFormat.wav,
      sampleRate: rate,
      channels: channels,
      frames: (rate * seconds).round(),
    );

const _front = [HeadphoneSpeaker.frontLeft, HeadphoneSpeaker.frontRight];

const _surround = [
  HeadphoneSpeaker.frontLeft,
  HeadphoneSpeaker.frontRight,
  HeadphoneSpeaker.frontCenter,
  HeadphoneSpeaker.lowFrequency,
  HeadphoneSpeaker.backLeft,
  HeadphoneSpeaker.backRight,
];

/// The stages written by hand, each a whole graph, at their corners: every
/// shape of response the kit builds, the ends of the gains and of the mix.
List<(String, AudioEffect)> _graphStages() => [
  ('convolution.mono', ConvolutionEffect(_ir(1))),
  ('convolution.mono mix=0.5', ConvolutionEffect(_ir(1), mix: 0.5)),
  ('convolution.mono mix=0', ConvolutionEffect(_ir(1), mix: 0)),
  ('convolution.stereo', ConvolutionEffect(_ir(2))),
  ('convolution.true stereo', ConvolutionEffect(_ir(4))),
  ('convolution.true stereo mix=0.5', ConvolutionEffect(_ir(4), mix: 0.5)),
  ('convolution.5.1 ir', ConvolutionEffect(_ir(6))),
  ('convolution.8 channel ir', ConvolutionEffect(_ir(8))),
  ('convolution.gainDb=-60', ConvolutionEffect(_ir(1), gainDb: -60)),
  ('convolution.gainDb=20', ConvolutionEffect(_ir(2), gainDb: 20)),
  ('convolution.ir at 44100', ConvolutionEffect(_ir(2, rate: 44100))),
  ('convolution.ir at 192000', ConvolutionEffect(_ir(1, rate: 192000))),
  ('convolution.ir at 8000', ConvolutionEffect(_ir(1, rate: 8000))),
  ('convolution.one sample ir', ConvolutionEffect(_ir(1, seconds: 1 / 48000))),
  (
    'convolution.ir past 30 s',
    ConvolutionEffect(_ir(1, rate: 8000, seconds: 31), mix: 0.5),
  ),
  ('headphone.stereo', HeadphoneEffect(map: _front, hrirs: [_ir(2), _ir(2)])),
  (
    'headphone.stereo time',
    HeadphoneEffect(
      map: _front,
      hrirs: [_ir(2), _ir(2)],
      processing: HeadphoneProcessing.time,
    ),
  ),
  (
    'headphone.multichannel',
    HeadphoneEffect(
      map: _front,
      hrirs: [_ir(4)],
      format: HeadphoneHrirFormat.multichannel,
    ),
  ),
  (
    'headphone.5.1 gainDb=-20 lfeGainDb=40',
    HeadphoneEffect(
      map: _surround,
      hrirs: [for (final _ in _surround) _ir(2)],
      gainDb: -20,
      lfeGainDb: 40,
    ),
  ),
  (
    'headphone.5.1 multichannel time gainDb=40',
    HeadphoneEffect(
      map: _surround,
      hrirs: [_ir(12)],
      format: HeadphoneHrirFormat.multichannel,
      gainDb: 40,
      processing: HeadphoneProcessing.time,
    ),
  ),
  (
    'headphone.hrir at 44100',
    HeadphoneEffect(
      map: _front,
      hrirs: [_ir(2, rate: 44100), _ir(2, rate: 44100)],
    ),
  ),
];

/// The graph of [effect]'s lavfi entry, each amovie of a response swapped
/// for an aevalsrc of its rate, channels and length: the sweep's build has
/// no libavformat to read a file with.
String _sweepGraph(AudioEffect effect) {
  final irs = switch (effect) {
    ConvolutionEffect(:final ir) => [ir],
    HeadphoneEffect(:final hrirs) => hrirs,
    _ => throw ArgumentError.value(effect, 'effect', 'not a graph stage'),
  };
  final entry = effect.toFilterString();
  final m = RegExp(
    r'^lavfi=graph=%(\d+)%(.*)$',
    dotAll: true,
  ).firstMatch(entry);
  if (m == null || int.parse(m[1]!) != m[2]!.length) {
    throw FormatException('not a lavfi graph entry', entry);
  }
  var i = 0;
  final graph = m[2]!.replaceAllMapped(
    RegExp(r'amovie=filename=[^\[]*\[(\w+)\]'),
    (a) {
      final ir = irs[i++];
      final exprs = [
        for (var c = 0; c < ir.channels; c++) 'exp(-n/400)*(random($c)-0.5)/40',
      ].join('|');
      final seconds = ir.frames / ir.sampleRate;
      return 'aevalsrc=exprs=$exprs:s=${ir.sampleRate}:d=$seconds[${a[1]}]';
    },
  );
  if (i != irs.length) {
    throw FormatException('${irs.length} responses, $i amovie', graph);
  }
  return graph;
}
