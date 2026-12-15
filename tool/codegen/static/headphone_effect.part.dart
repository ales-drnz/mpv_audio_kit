// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
//
// HeadphoneEffect, written by hand: a stage that runs a graph of several
// filters (one amovie per HRIR, aresample, aformat, headphone), which no
// generated class describes. The codegen emits it as a part of the
// settings library, where it extends the sealed AudioEffect.

part of '../audio_effects_settings.dart';

/// A speaker of the audio, as FFmpeg names it in a channel layout.
///
/// {@category Effects}
enum HeadphoneSpeaker {
  /// FL.
  frontLeft('FL'),

  /// FR.
  frontRight('FR'),

  /// FC.
  frontCenter('FC'),

  /// LFE, the low frequencies: played to both ears with
  /// [HeadphoneEffect.lfeGainDb], its HRIR left unused.
  lowFrequency('LFE'),

  /// BL.
  backLeft('BL'),

  /// BR.
  backRight('BR'),

  /// BC.
  backCenter('BC'),

  /// SL.
  sideLeft('SL'),

  /// SR.
  sideRight('SR');

  const HeadphoneSpeaker(this.ffmpegName);

  /// The name FFmpeg gives the speaker.
  final String ffmpegName;
}

/// How the HRIRs of a [HeadphoneEffect] are stored.
///
/// {@category Effects}
enum HeadphoneHrirFormat {
  /// One stereo file per speaker of the map, in the map's order: the left
  /// and the right ear.
  stereo,

  /// One file of two channels per speaker of the map, in the map's order
  /// (left ear, right ear, then the next speaker). The order of the
  /// channels differs between HRIR sets: HeSuVi files put the left ear
  /// responses first, Impulcifer ones are in pairs.
  multichannel,
}

/// How [HeadphoneEffect] convolves.
///
/// {@category Effects}
enum HeadphoneProcessing {
  /// In the time domain: for short HRIRs.
  time,

  /// In the frequency domain: the default, faster for HRIRs of hundreds of
  /// samples.
  frequency,
}

/// Renders the speakers of the audio to two ears through head-related
/// impulse responses (HRIRs): virtual speakers on headphones.
///
/// [map] names the speakers of the audio, in the order of [hrirs] (or of
/// the channel pairs of the one multichannel file). The audio is mixed to
/// the layout of [map] and resampled to the rate of the HRIRs before the
/// stage, and comes out stereo.
///
/// FFmpeg lowers each speaker by 3 dB on its own, so the sum of the
/// speakers does not clip; [gainDb] comes on top and defaults to 0, no
/// boost. Nothing changes live: a change rebuilds the stage.
///
/// ```dart
/// final hrirs = [
///   for (final s in ['fl', 'fr']) await ImpulseResponse.load('$dir/$s.wav'),
/// ];
/// await player.setAudioEffects([
///   HeadphoneEffect(
///     map: const [HeadphoneSpeaker.frontLeft, HeadphoneSpeaker.frontRight],
///     hrirs: hrirs,
///   ),
/// ]);
/// ```
///
/// {@category Effects}
@immutable
final class HeadphoneEffect extends AudioEffect {
  /// Creates a headphone stage of the speakers [map] with their [hrirs].
  const HeadphoneEffect({
    required this.map,
    required this.hrirs,
    this.format = HeadphoneHrirFormat.stereo,
    this.gainDb = 0,
    this.lfeGainDb = 0,
    this.processing = HeadphoneProcessing.frequency,
    this.enabled = true,
  });

  /// The lowest [gainDb] and [lfeGainDb].
  static const double minGainDb = -20;

  /// The highest [gainDb] and [lfeGainDb].
  static const double maxGainDb = 40;

  /// The longest HRIR headphone takes, in samples of its rate: 1.36 s at
  /// 48 kHz. A longer one (a room response measured with the head, say)
  /// belongs in [ConvolutionEffect].
  static const int maxHrirFrames = 65536;

  /// The speakers of the audio, in the order of the HRIRs.
  final List<HeadphoneSpeaker> map;

  /// The HRIRs: one stereo response per speaker of [map] in
  /// [HeadphoneHrirFormat.stereo], one response of two channels per
  /// speaker in [HeadphoneHrirFormat.multichannel]. All at one rate.
  final List<ImpulseResponse> hrirs;

  /// How [hrirs] are stored.
  final HeadphoneHrirFormat format;

  /// The gain of the output, in dB, from [minGainDb] to [maxGainDb].
  final double gainDb;

  /// The gain of the [HeadphoneSpeaker.lowFrequency] channel, in dB.
  final double lfeGainDb;

  /// How the stage convolves.
  final HeadphoneProcessing processing;

  @override
  final bool enabled;

  @override
  String get filterName => 'headphone';

  @override
  AudioFilter? get filter => null;

  @override
  String toFilterString() => 'lavfi=graph=${_wireString(_graph)}';

  String get _graph {
    final movies = [
      for (var i = 0; i < hrirs.length; i++)
        'amovie=filename='
            '${_graphEscape(_optionEscape(_irSource(hrirs[i].path)))}[h$i]',
    ];
    final layout = map.map((s) => s.ffmpegName).join('+');
    final options = [
      'headphone=map=${map.map((s) => s.ffmpegName).join('|')}',
      'hrir=${format == HeadphoneHrirFormat.stereo ? 'stereo' : 'multich'}',
      'gain=${_num(gainDb)}',
      'lfe=${_num(lfeGainDb)}',
      'type=${processing == HeadphoneProcessing.time ? 'time' : 'freq'}',
    ].join(':');
    final pads = [for (var i = 0; i < hrirs.length; i++) '[h$i]'].join();
    return '${movies.join(';')};'
        '[in]aresample=${hrirs.first.sampleRate}:filter_size=64'
        ':phase_shift=12:cutoff=0.98'
        ',aformat=channel_layouts=$layout[x];'
        '[x]$pads$options[out]';
  }

  /// Returns a copy with the given fields replaced.
  HeadphoneEffect copyWith({
    List<HeadphoneSpeaker>? map,
    List<ImpulseResponse>? hrirs,
    HeadphoneHrirFormat? format,
    double? gainDb,
    double? lfeGainDb,
    HeadphoneProcessing? processing,
    bool? enabled,
  }) => HeadphoneEffect(
    map: map ?? this.map,
    hrirs: hrirs ?? this.hrirs,
    format: format ?? this.format,
    gainDb: gainDb ?? this.gainDb,
    lfeGainDb: lfeGainDb ?? this.lfeGainDb,
    processing: processing ?? this.processing,
    enabled: enabled ?? this.enabled,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is HeadphoneEffect &&
          _listEq(other.map, map) &&
          _listEq(other.hrirs, hrirs) &&
          other.format == format &&
          other.gainDb == gainDb &&
          other.lfeGainDb == lfeGainDb &&
          other.processing == processing &&
          other.enabled == enabled);

  @override
  int get hashCode => Object.hash(
    Object.hashAll(map),
    Object.hashAll(hrirs),
    format,
    gainDb,
    lfeGainDb,
    processing,
    enabled,
  );

  @override
  String toString() =>
      'HeadphoneEffect(map: $map, hrirs: $hrirs, format: $format, '
      'gainDb: $gainDb, lfeGainDb: $lfeGainDb, processing: $processing, '
      'enabled: $enabled)';
}

bool _listEq<T>(List<T> a, List<T> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
