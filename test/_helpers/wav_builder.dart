// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

import 'dart:typed_data';

/// A WAV of [channels] (one list per channel, full scale 1) at [rate], in
/// [bits] of PCM or of float when [isFloat]; WAVE_FORMAT_EXTENSIBLE with
/// [mask] when given.
Uint8List wav(
  List<List<double>> channels, {
  int rate = 48000,
  int bits = 32,
  bool isFloat = true,
  int? mask,
}) {
  final n = channels.length;
  final frames = channels.first.length;
  final step = bits ~/ 8;
  final fmtSize = mask == null ? 16 : 40;
  final data = frames * n * step;
  final b = ByteData(12 + 8 + fmtSize + 8 + data);
  void tag(int at, String s) {
    for (var i = 0; i < 4; i++) {
      b.setUint8(at + i, s.codeUnitAt(i));
    }
  }

  tag(0, 'RIFF');
  b.setUint32(4, b.lengthInBytes - 8, Endian.little);
  tag(8, 'WAVE');
  tag(12, 'fmt ');
  b.setUint32(16, fmtSize, Endian.little);
  final format = isFloat ? 3 : 1;
  b.setUint16(20, mask == null ? format : 0xFFFE, Endian.little);
  b.setUint16(22, n, Endian.little);
  b.setUint32(24, rate, Endian.little);
  b.setUint32(28, rate * n * step, Endian.little);
  b.setUint16(32, n * step, Endian.little);
  b.setUint16(34, bits, Endian.little);
  if (mask != null) {
    b.setUint16(36, 22, Endian.little);
    b.setUint16(38, bits, Endian.little);
    b.setUint32(40, mask, Endian.little);
    b.setUint16(44, format, Endian.little);
  }
  final d = 20 + fmtSize;
  tag(d, 'data');
  b.setUint32(d + 4, data, Endian.little);
  var at = d + 8;
  for (var i = 0; i < frames; i++) {
    for (var c = 0; c < n; c++) {
      final s = channels[c][i];
      if (isFloat) {
        // A float of another width than 32 or 64 bits, which the parser
        // refuses, keeps its zeros.
        if (bits == 32) b.setFloat32(at, s, Endian.little);
        if (bits == 64) b.setFloat64(at, s, Endian.little);
      } else {
        switch (bits) {
          case 8:
            b.setUint8(at, (s * 128 + 128).round().clamp(0, 255));
          case 16:
            b.setInt16(
              at,
              (s * 32768).round().clamp(-32768, 32767),
              Endian.little,
            );
          case 24:
            final v = (s * 8388608).round().clamp(-8388608, 8388607) & 0xFFFFFF;
            b
              ..setUint8(at, v & 0xFF)
              ..setUint8(at + 1, (v >> 8) & 0xFF)
              ..setUint8(at + 2, v >> 16);
          default:
            b.setInt32(
              at,
              (s * 2147483648).round().clamp(-2147483648, 2147483647),
              Endian.little,
            );
        }
      }
      at += step;
    }
  }
  return b.buffer.asUint8List();
}
