// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license
// that can be found in the LICENSE file.
//
// AUTO-GENERATED: do not edit by hand.
//
// The descriptions of the filters and of their options in the
// documentation comments are FFmpeg's (doc/filters.texi and the option
// help of libavfilter, https://ffmpeg.org) and keep FFmpeg's licenses: the
// LGPL, version 2.1 or later (FFmpeg's LICENSE.md), and for the option help of
// deesser, arnndn and hdcd the MIT or BSD terms of their source files; the BSD
// 3-Clause license above covers the rest of this file.
// ignore_for_file: unnecessary_ignore, non_constant_identifier_names, constant_identifier_names, camel_case_types, curly_braces_in_flow_control_structures, prefer_adjacent_string_concatenation, prefer_interpolation_to_compose_strings

part of '../audio_effects_settings.dart';

/// Configuration for the `asetrate` audio effect.
///
/// Set the sample rate without altering the PCM data.
/// This will result in a change of speed and pitch.
///
/// The filter accepts the following options:
///
/// Parameters:
/// - [sampleRate]: Set the output sample rate. Default is 44100 Hz. (range 1..2147483647, default 44100)
final class AsetrateEffect extends AudioEffect {
  /// Default value for [sampleRate].
  static const int sampleRateDefault = 44100;

  /// Minimum value for [sampleRate].
  static const int sampleRateMin = 1;

  /// Maximum value for [sampleRate].
  static const int sampleRateMax = 2147483647;

  /// Whether this effect is applied. `false` keeps it in the
  /// list, with its settings, without inserting it in the chain.
  @override
  final bool enabled;

  /// set the sample rate
  final int sampleRate;

  /// Creates an [AsetrateEffect] with the given parameter values.
  ///
  /// Each parameter defaults to its ffmpeg default.
  const AsetrateEffect({this.enabled = true, this.sampleRate = 44100});

  @override
  String get filterName => 'asetrate';

  @override
  AudioFilter get filter => AudioFilter.asetrate;

  /// Returns a copy of this [AsetrateEffect] with the given fields replaced.
  AsetrateEffect copyWith({bool? enabled, int? sampleRate}) => AsetrateEffect(
    enabled: enabled ?? this.enabled,
    sampleRate: sampleRate ?? this.sampleRate,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is AsetrateEffect &&
          other.enabled == enabled &&
          other.sampleRate == sampleRate);

  @override
  int get hashCode => Object.hash(enabled, sampleRate);

  @override
  String toString() =>
      'AsetrateEffect(enabled: $enabled, sampleRate: $sampleRate)';

  /// Returns the audio chain entry for this effect.
  /// Only non-default parameters are emitted.
  @override
  String toFilterString() {
    assert(sampleRate >= sampleRateMin, 'asetrate.sample_rate must be >= 1');
    assert(
      sampleRate <= sampleRateMax,
      'asetrate.sample_rate must be <= 2147483647',
    );
    final parts = <String>[];
    if (sampleRate != 44100) parts.add('sample_rate=' + sampleRate.toString());
    return parts.isEmpty
        ? 'lavfi-asetrate'
        : 'lavfi-asetrate=' + parts.join(':');
  }
}
