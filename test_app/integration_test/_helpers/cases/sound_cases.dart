// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

// What reaches the samples: the decoders, the volume, the effects, and what
// the analysis says of them.

import 'dart:math' as math;

import 'package:mpv_audio_kit/mpv_audio_kit.dart';

import 'case.dart';
import 'sound.dart';

const soundCases = [
  Case('C4', 'every family of decoders plays its file to the end', _codecs),
  Case('C5', 'volume, rate, pitch and equaliser reach the samples', _sound),
  Case('C6', 'a convolution from an asset', _room),
  Case(
    'C7',
    'the spectrum, the waveform and the loudness of a tone',
    _analysis,
  ),
];

/// A second of 440 Hz each.
const _files = [
  'aac_lc_44100.m4a',
  'mp3_44100_stereo.mp3',
  'opus_48000_stereo.opus',
  'vorbis_44100_stereo.ogg',
  'alac_44100.m4a',
  'ac3_48000_stereo.ac3',
  'wavpack_44100.wv',
  'wma_v2_44100.wma',
];

Future<void> _codecs(CaseRun run) async {
  final player = await run.player();
  final ear = Ear(run, player);
  for (final file in _files) {
    // Again and again until it is heard, then to its end.
    await player.setLoop(Loop.file);
    await player.open(Media(await run.host.fixture('codec/$file')), play: true);
    final before = run.ended.length;
    try {
      await ear.hearsTone(440);
      await player.setLoop(Loop.off);
      await run.wait(() => player.state.playback.completed, 'the end');
    } on StateError catch (e) {
      throw StateError('$file: ${e.message}');
    }
    final length = player.state.playback.duration;
    run.check(
      length > const Duration(milliseconds: 900) &&
          length < const Duration(milliseconds: 1200),
      '$file is $length long',
    );
    run.check(
      run.ended.skip(before).every((e) => e.reason != MpvEndFileReason.error),
      '$file ended with an error',
    );
  }
}

Future<void> _sound(CaseRun run) async {
  final player = await run.player();
  final ear = Ear(run, player);
  await player.setLoop(Loop.file);
  await player.open(
    Media(
      await run.host.file(
        'sound.wav',
        toneWav([(hz: 440, seconds: 30, level: 0.5)]),
      ),
    ),
    play: true,
  );
  final full = 20 * math.log(0.5) / math.ln10;
  await ear.hearsTone(440, db: full);
  // The volume is cubic: 50 is an eighth of the samples.
  await player.setVolume(50);
  await ear.hearsTone(440, db: full - 18.06);
  // Quiet, and still there.
  await player.setVolume(10);
  await ear.hearsTone(440, db: full - 60);
  await player.setMute(true);
  await ear.hears((h) => h.db <= -90, 'silence');
  await player.setMute(false);
  await player.setVolume(100);
  await ear.hearsTone(440, db: full);

  await player.setPitchCorrection(false);
  await player.setRate(2);
  await ear.hearsTone(880);
  await player.setPitchCorrection(true);
  await ear.hearsTone(440);
  await player.setRate(1);
  await player.setPitch(1.5);
  await ear.hearsTone(660);
  await player.setPitch(1);
  await ear.hearsTone(440, db: full);

  await player.setAudioEffects(const [
    EqualizerEffect(frequency: 440, gain: -12),
  ]);
  await ear.hearsTone(440, db: full - 12);
  await player.setAudioEffects(const []);
  await ear.hearsTone(440, db: full);
  run.check(run.errors.isEmpty, 'errors');
}

Future<void> _room(CaseRun run) async {
  const source = 'asset:///assets/fixtures/ir_dirac_48k.wav';
  if (run.host.isWeb) {
    ImpulseResponseError? refused;
    try {
      await ImpulseResponse.load(source);
    } on ImpulseResponseException catch (e) {
      refused = e.reason;
    }
    run.check(
      refused == ImpulseResponseError.unsupportedSource,
      'a browser answers $refused',
    );
    return;
  }
  final player = await run.player();
  final ear = Ear(run, player);
  await player.setLoop(Loop.file);
  await player.open(
    Media(
      await run.host.file(
        'room.wav',
        toneWav([(hz: 440, seconds: 30, level: 0.5)], channels: 2),
      ),
    ),
    play: true,
  );
  final dry = (await ear.hearsTone(440)).db;
  final ir = await ImpulseResponse.load(source);
  await player.setAudioEffects([ConvolutionEffect(ir, gainDb: -6)]);
  await ear.hearsTone(440, db: dry - 6);
  await player.setAudioEffects([ConvolutionEffect(ir)]);
  await ear.hearsTone(440, db: dry);
  run.check(run.errors.isEmpty, 'errors');
}

Future<void> _analysis(CaseRun run) async {
  final player = await run.player();
  FftFrame? spectrum;
  WaveformData? waveform;
  LoudnessScan? loudness;
  run
    ..until(player.stream.fft.listen((f) => spectrum = f))
    ..until(player.stream.waveform.listen((w) => waveform = w))
    ..until(player.stream.loudnessScan.listen((l) => loudness = l));
  await player.setLoop(Loop.file);
  await player.open(
    Media(
      await run.host.file(
        'analysis.wav',
        toneWav([(hz: 997, seconds: 10, level: 0.1)], channels: 2),
      ),
    ),
    play: true,
  );

  // The bins stop at -30 dB, so the tone is quiet enough to have a peak.
  double? peak() {
    final frame = spectrum;
    if (frame == null) return null;
    var at = 0;
    for (var i = 1; i < frame.bins.length; i++) {
      if (frame.bins[i] > frame.bins[at]) at = i;
    }
    return at * frame.sampleRate / (2 * frame.bins.length);
  }

  await run.wait(
    () => ((peak() ?? 0) - 997).abs() < 48000 / 2048,
    'the peak of the spectrum at 997 Hz',
    seen: peak,
  );

  await run.wait(
    () => waveform != null && !waveform!.decoding,
    'the whole waveform',
  );
  final shape = waveform!;
  run.check(
    (shape.duration - const Duration(seconds: 10)).abs() <
            const Duration(milliseconds: 100) &&
        shape.max.every((v) => (v - 0.1).abs() < 0.01) &&
        shape.min.every((v) => (v + 0.1).abs() < 0.01),
    'the waveform of ${shape.duration} goes from '
    '${shape.min.reduce(math.min)} to ${shape.max.reduce(math.max)}',
  );

  await run.wait(
    () => loudness?.state == LoudnessScanState.ready,
    'the loudness',
    seen: () => loudness?.state,
  );
  // A sine of 997 Hz in both channels is as loud as its peak (BS.1770).
  final lufs = loudness!.integrated ?? double.nan;
  run.check((lufs + 20).abs() < 0.2, 'the loudness is $lufs LUFS');
}
