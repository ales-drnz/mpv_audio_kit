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
