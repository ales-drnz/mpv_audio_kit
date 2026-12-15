// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
//
// ConvolutionEffect, written by hand: a stage that runs a graph of
// several filters (amovie, aresample, asplit, afir, amix), which no
// generated class describes. The codegen emits it as a part of the
// settings library, where it extends the sealed AudioEffect.

part of '../audio_effects_settings.dart';

/// Convolves the audio with an impulse response: a room, a speaker or
/// headphone correction, a cabinet, a reverb.
///
/// The stage plays the response as it was recorded: the audio is
/// resampled to the response's rate, never the response to the audio's,
/// and the response is not normalized: [gainDb] is the whole gain of the
/// wet signal, and [ImpulseResponseAnalysis.suggestedPreampDb] the one
/// that keeps the loudest frequency of the response at 0 dB.
///
/// The response's channels decide how it applies:
///
/// * 1 channel: the same response on every channel of the audio.
/// * 4 channels: true stereo, in the order left to left, left to right,
///   right to left, right to right. The audio is mixed to stereo first.
/// * any other count: one response per channel, in the speaker order of
///   the file (its mask, else the WAV default order). The audio is mixed
///   to that layout first.
///
/// [gainDb] and [mix] change live, without a rebuild, while [mix] stays
/// below 1 or stays at 1; a [mix] of 1 builds no dry path. Below 1 the
/// dry path is not delayed by the response's latency: a response that
/// peaks late blends with a comb.
///
/// The chain opens the response file itself, at every load and seek:
/// [ir]'s path must stay readable while the stage plays. A file gone when
/// the chain is written makes the write throw an
/// [ImpulseResponseException]; one that goes later makes the next load or
/// seek play nothing.
///
/// The response delays the audio by its [ImpulseResponseAnalysis.latencySamples]
/// (half its length for a linear phase one), and a track ends that much
/// early unless the next one follows it gapless.
///
/// {@category Effects}
@immutable
final class ConvolutionEffect extends AudioEffect {
  /// Creates a convolution stage with the response [ir].
  const ConvolutionEffect(
    this.ir, {
    this.gainDb = 0,
    this.mix = 1,
    this.enabled = true,
  });

  /// The lowest [gainDb]: below it the wet signal is silent.
  static const double minGainDb = -60;

  /// The highest [gainDb], afir's largest wet gain (10).
  static const double maxGainDb = 20;

  /// The most channels [ir] may have: one response per speaker of a 7.1
  /// layout.
  static const int maxChannels = 8;

  /// The impulse response.
  final ImpulseResponse ir;

  /// The gain of the convolved signal, in dB, from [minGainDb] to
  /// [maxGainDb]; [minGainDb] mutes it. No normalization comes on top.
  final double gainDb;

  /// The share of the convolved signal, from 0 (the input alone) to 1 (the
  /// convolved signal alone): `dry · (1 − mix) + wet · mix`, with no
  /// normalization of the sum.
  final double mix;

  @override
  final bool enabled;

  @override
  String get filterName => 'convolution';

  @override
  AudioFilter? get filter => null;

  @override
  String toFilterString() => 'lavfi=graph=${_wireString(_graph)}';

  /// The lavfi graph of the stage.
  String get _graph {
    final rate = ir.sampleRate;
    // Explicit resampler quality: the defaults of swresample use a short
    // filter. The audio is resampled to the response, never the response
    // to the audio.
    final pre = [
      'aresample=$rate:filter_size=64:phase_shift=12:cutoff=0.98',
      if (ir.channels == 4)
        'aformat=channel_layouts=stereo'
      else if (ir.channels > 1)
        'aformat=channel_layouts=${_irLayout(ir)}',
    ];
    // True stereo: each input channel twice, to the four responses, and
    // back to two (left to left plus right to left, and so on).
    final wetPre = ir.channels == 4 ? 'pan=4.0|c0=c0|c1=c0|c2=c1|c3=c1' : null;
    final wetPost = ir.channels == 4 ? ',pan=stereo|c0=c0+c2|c1=c1+c3' : '';
    final seconds = (ir.duration.inMicroseconds / 1000000).ceil();
    final afir = [
      'afir=irnorm=-1',
      'irfmt=${ir.channels == 1 ? 'mono' : 'input'}',
      'minp=1024',
      'maxp=8192',
      'dry=1',
      'wet=${_wet(gainDb)}',
      if (seconds > 30) 'maxir=$seconds',
    ].join(':');
    final source = _graphEscape(_optionEscape(_irSource(ir.path)));
    final movie = 'amovie=filename=$source[ir]';
    if (mix >= 1) {
      return '$movie;[in]${[...pre, ?wetPre].join(',')}[x];'
          '[x][ir]$afir$wetPost[out]';
    }
    // The wet branch of asplit goes into afir, through the pan of true
    // stereo when there is one (anull is not in the build).
    final wet = wetPre == null ? '[x]' : '[w];[w]$wetPre[x]';
    return '$movie;[in]${pre.join(',')},asplit[dry]$wet;'
        '[x][ir]$afir$wetPost[wet];'
        '[dry][wet]amix=inputs=2:normalize=0:weights=${_weights(mix)}[out]';
  }

  @override
  List<(String, String, String)>? _runtimeCommands(
    covariant ConvolutionEffect prev,
  ) {
    if (prev.ir != ir || (prev.mix >= 1) != (mix >= 1)) return null;
    return [
      if (prev.gainDb != gainDb) ('afir', 'wet', _wet(gainDb)),
      if (prev.mix != mix) ('amix', 'weights', _weights(mix)),
    ];
  }

  /// The steps of a change of [gainDb] or [mix]: [rampSteps] - 1 values
  /// between the two, linear in amplitude, so a jump in level does not
  /// click. The commands of the target end the ramp.
  @override
  List<List<(String, String, String)>> _rampCommands(
    covariant ConvolutionEffect prev,
  ) {
    if (_runtimeCommands(prev)?.isNotEmpty != true) return const [];
    final (g0, g1) = (_wetLinear(prev.gainDb), _wetLinear(gainDb));
    return [
      for (var k = 1; k < rampSteps; k++)
        [
          if (g0 != g1) ('afir', 'wet', _num(g0 + (g1 - g0) * k / rampSteps)),
          if (prev.mix != mix)
            (
              'amix',
              'weights',
              _weights(prev.mix + (mix - prev.mix) * k / rampSteps),
            ),
        ],
    ];
  }

  /// The steps of a live change of [gainDb] or [mix], the target
  /// included: one every 10 ms, the target 40 ms after the first.
  static const int rampSteps = 5;

  /// Returns a copy with the given fields replaced.
  ConvolutionEffect copyWith({
    ImpulseResponse? ir,
    double? gainDb,
    double? mix,
    bool? enabled,
  }) => ConvolutionEffect(
    ir ?? this.ir,
    gainDb: gainDb ?? this.gainDb,
    mix: mix ?? this.mix,
    enabled: enabled ?? this.enabled,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is ConvolutionEffect &&
          other.ir == ir &&
          other.gainDb == gainDb &&
          other.mix == mix &&
          other.enabled == enabled);

  @override
  int get hashCode => Object.hash(ir, gainDb, mix, enabled);

  @override
  String toString() =>
      'ConvolutionEffect($ir, gainDb: $gainDb, mix: $mix, enabled: $enabled)';
}

/// afir's `wet` for [gainDb]: the linear gain, 0 at [ConvolutionEffect.minGainDb].
String _wet(double gainDb) => _num(_wetLinear(gainDb));

/// The linear gain of [gainDb], 0 at [ConvolutionEffect.minGainDb].
double _wetLinear(double gainDb) => gainDb <= ConvolutionEffect.minGainDb
    ? 0
    : math.pow(10, gainDb / 20).toDouble();

/// amix's `weights` for [mix]: the dry input, then the wet one.
String _weights(double mix) => '${_num(1 - mix)} ${_num(mix)}';

/// [v] with up to 9 decimals and no exponent.
String _num(double v) {
  final s = v.toStringAsFixed(9);
  return s.contains('.') ? s.replaceFirst(RegExp(r'\.?0+$'), '') : s;
}

/// The FFmpeg layout of a response's channels: its WAV mask, else the WAV
/// default order for its count.
String _irLayout(ImpulseResponse ir) {
  final mask = ir.channelMask;
  if (mask != null && mask != 0) return '0x${mask.toRadixString(16)}';
  return switch (ir.channels) {
    2 => 'stereo',
    3 => '0x7',
    5 => '0x37',
    6 => '0x3f',
    7 => '0x70f',
    _ => '0x63f',
  };
}

/// The response file as avformat opens it: the file protocol, so a colon
/// in the path names no protocol. The path stays as it is: a backslash is
/// a separator on Windows and a character of the name elsewhere.
String _irSource(String path) => 'file:$path';

/// [v] escaped as the value of a filter option: `\`, `'`, `:` and white
/// space, which the option parser trims at either end.
String _optionEscape(String v) =>
    v.replaceAllMapped(RegExp(r"[\\':\s]"), (m) => '\\${m[0]}');

/// [v] escaped for the filter graph: `\`, `'`, `[`, `]`, `,`, `;` and white
/// space, which the graph parser trims from the arguments of a filter.
String _graphEscape(String v) =>
    v.replaceAllMapped(RegExp(r"[\\'\[\],;\s]"), (m) => '\\${m[0]}');
