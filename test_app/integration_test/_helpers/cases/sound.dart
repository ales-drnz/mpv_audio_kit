// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

// The sound of the cases: tones made here, and an ear that says which tone
// the player gives. What it hears is what the player writes to its output,
// so no case needs a sound card or a clock.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';

import 'case.dart';

/// [seconds] of a sine at [hz], its peak at [level].
typedef Tone = ({double hz, double seconds, double level});

/// The [tones] one after the other, in a 16-bit WAV file. A whole number of
/// periods in each keeps the phase from one to the next.
Uint8List toneWav(List<Tone> tones, {int rate = 48000, int channels = 1}) {
  final samples = [
    for (final tone in tones)
      for (var i = 0; i < (tone.seconds * rate).round(); i++)
        (32767 * tone.level * math.sin(2 * math.pi * tone.hz * i / rate))
            .round(),
  ];
  final data = samples.length * 2 * channels;
  final out = ByteData(44 + data);
  void ascii(int at, String s) {
    for (var i = 0; i < s.length; i++) {
      out.setUint8(at + i, s.codeUnitAt(i));
    }
  }

  ascii(0, 'RIFF');
  out.setUint32(4, 36 + data, Endian.little);
  ascii(8, 'WAVEfmt ');
  out
    ..setUint32(16, 16, Endian.little)
    ..setUint16(20, 1, Endian.little)
    ..setUint16(22, channels, Endian.little)
    ..setUint32(24, rate, Endian.little)
    ..setUint32(28, rate * 2 * channels, Endian.little)
    ..setUint16(32, 2 * channels, Endian.little)
    ..setUint16(34, 16, Endian.little);
  ascii(36, 'data');
  out.setUint32(40, data, Endian.little);
  for (var i = 0; i < samples.length; i++) {
    for (var c = 0; c < channels; c++) {
      out.setInt16(44 + 2 * (i * channels + c), samples[i], Endian.little);
    }
  }
  return out.buffer.asUint8List();
}

/// What a stretch of samples sounds like.
final class Heard {
  /// The tone of [samples] at [rate] Hz.
  factory Heard(List<double> samples, int rate) {
    var energy = 0.0;
    for (final s in samples) {
      energy += s * s;
    }
    final peak = samples.isEmpty ? 0 : math.sqrt(2 * energy / samples.length);
    final ups = crossings(samples);
    return Heard._(
      ups.length < 3 ? 0 : rate * (ups.length - 1) / (ups.last - ups.first),
      peak < 1e-6 ? -120 : 20 * math.log(peak) / math.ln10,
    );
  }

  const Heard._(this.hz, this.db);

  /// The frequency; 0 for silence.
  final double hz;

  /// The level of a sine as loud, in dBFS.
  final double db;

  /// Whether the frequency is [want], to 2 %.
  bool isTone(double want) => db > -90 && (hz - want).abs() < want * 0.02;

  @override
  String toString() => db <= -90
      ? 'silence'
      : '${hz.toStringAsFixed(1)} Hz at ${db.toStringAsFixed(1)} dB';
}

/// Where [samples] cross zero upwards, between one sample and the next.
List<double> crossings(List<double> samples) => [
  for (var i = 1; i < samples.length; i++)
    if (samples[i - 1] < 0 && samples[i] >= 0)
      i - samples[i] / (samples[i] - samples[i - 1]),
];

/// Listens to a player.
final class Ear {
  /// Listens to [player] until [run] ends.
  Ear(this.run, Player player) {
    run.until(player.stream.pcm.listen(_onFrame));
  }

  /// The run it belongs to.
  final CaseRun run;

  /// The first channel of the last frame, and its rate.
  List<double> samples = const [];

  /// The rate of [samples].
  int rate = 0;

  /// What the end of each frame sounded like, the last sound written.
  final List<Heard> all = [];

  final List<void Function()> _listeners = [];

  /// The last of [all].
  Heard? get last => all.lastOrNull;

  /// Calls [f] at each frame from now on.
  void onFrame(void Function() f) => _listeners.add(f);

  // 30 ms: eleven periods of the lowest tone of the cases.
  void _onFrame(PcmFrame frame) {
    rate = frame.sampleRate;
    samples = [
      for (var i = 0; i < frame.samples.length; i += frame.channels)
        frame.samples[i],
    ];
    final tail = math.min(samples.length, rate * 30 ~/ 1000);
    all.add(Heard(samples.sublist(samples.length - tail), rate));
    for (final f in _listeners) {
      f();
    }
  }

  /// Waits for [ok] to hold of what it hears from now on, for three frames.
  Future<Heard> hears(bool Function(Heard) ok, String what) async {
    final from = all.length;
    await run.wait(
      () => all.length >= from + 3 && all.skip(all.length - 3).every(ok),
      what,
      seen: () => 'heard ${all.skip(math.max(from, all.length - 5)).toList()}',
    );
    return all.last;
  }

  /// Waits for a tone of [hz], at [db] to 1 dB when given.
  Future<Heard> hearsTone(double hz, {double? db}) => hears(
    (h) => h.isTone(hz) && (db == null || (h.db - db).abs() < 1),
    'a tone of $hz Hz${db == null ? '' : ' at $db dB'}',
  );
}
