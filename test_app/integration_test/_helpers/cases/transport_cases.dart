// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

// The output, the seek, the join of two tracks, the end of a player and the
// media session.

import 'dart:async';

import 'package:mpv_audio_kit/mpv_audio_kit.dart';

import 'case.dart';
import 'sound.dart';

const transportCases = [
  Case('C1', 'the output opens, its clock runs and a pause holds it', _output),
  Case('C2', 'no old sound after a seek, playing or paused', _seek),
  Case('C3', 'two tracks join without a gap', _join),
  Case('C3b', 'an edit of the queue is obeyed at the join', _edit),
  Case('C11', 'ten players go away while they play, and the next plays', _end),
  Case('C12', 'the media session goes on and off', _session),
];

/// The outputs each system may choose, by the start of its name in
/// test/case_platforms.tsv.
const _outputs = {
  'android': ['audiotrack', 'aaudio', 'opensles'],
  'ios': ['audiounit', 'avfoundation'],
  'tvos': ['audiounit', 'avfoundation'],
  'macos': ['coreaudio', 'avfoundation'],
  'windows': ['wasapi'],
  'linux': ['pipewire', 'pulse', 'alsa'],
  'web': ['webaudio'],
  'tizen': ['tizen'],
  'webos': ['alsa'],
  'ohos': ['ohaudio'],
};

Future<void> _output(CaseRun run) async {
  final player = await run.player(silent: false);
  final wanted = _outputs[run.host.platform.split('-').first];
  run.check(wanted != null, 'no output known for ${run.host.platform}');
  Duration position() => player.state.playback.position;
  String driver() => player.state.output.currentAo;

  await player.setLoop(Loop.file);
  await player.open(
    Media(
      await run.host.file(
        'output.wav',
        toneWav([(hz: 440, seconds: 20, level: 0.1)]),
      ),
    ),
    play: true,
  );
  Future<void> plays(String after) async {
    final from = position();
    await run.wait(
      () => position() > from + const Duration(seconds: 1),
      'the clock runs $after',
      seen: () => '${driver()} is at ${position()}',
    );
  }

  await plays('at first');
  // The runners of Windows have no sound card at all.
  if (driver() == 'null' &&
      !player.state.output.audioDevices.any((d) => d.name != 'auto')) {
    throw const CaseSkipped('the machine has no sound device');
  }
  run.check(wanted!.contains(driver()), 'the output is ${driver()}');

  // A clock that runs ahead of the time writes to nobody.
  final time = Stopwatch()..start();
  final from = position();
  await plays('beside a stopwatch');
  final played = position() - from;
  run.check(
    played < time.elapsed * 1.1 + const Duration(milliseconds: 500),
    'played $played in ${time.elapsed}',
  );

  await player.pause();
  await run.wait(() => !player.state.playback.playing, 'the pause');
  Future<double> clock() async =>
      double.parse((await player.getRawProperty('time-pos'))!);
  final held = await clock();
  // However slow the machine, a clock that runs is past them all, and one that
  // holds only settles on the delay of the output.
  await Future<void>.delayed(const Duration(milliseconds: 700));
  final after = await clock();
  run.check((after - held).abs() < 0.35, 'paused at $held, then at $after');

  await player.play();
  await plays('after a pause');
  await player.reloadAudio();
  await plays('after reloadAudio');
  await player.stop();
  await run.wait(() => position() == Duration.zero, 'the stop');
  await player.play();
  await player.open(
    Media(await run.host.fixture('sine_440hz_1s.wav')),
    play: true,
  );
  await player.setLoop(Loop.file);
  await run.wait(
    () => position() > const Duration(milliseconds: 300),
    'the output opens again after a stop',
  );
  run.check(wanted.contains(driver()), 'the output is now ${driver()}');
}

Future<void> _seek(CaseRun run) async {
  final player = await run.player();
  final ear = Ear(run, player);
  await player.open(
    Media(
      await run.host.file(
        'seek.wav',
        toneWav([
          (hz: 440, seconds: 60, level: 0.5),
          (hz: 880, seconds: 60, level: 0.5),
        ]),
      ),
    ),
    play: true,
  );
  await ear.hearsTone(440);

  Future<void> seeks(int second, double hz, {required bool paused}) async {
    final landed = player.stream.seekCompleted.first;
    await player.seek(Duration(seconds: second));
    await landed.timeout(const Duration(seconds: 90));
    // One frame can be on its way from before the seek.
    final from = ear.all.length + 1;
    if (paused) await player.play();
    await run.wait(
      () => ear.all.length >= from + 8,
      'the sound after a seek',
      seen: () => '${ear.all.length - from} frames',
    );
    final heard = ear.all.sublist(from);
    // The first samples after a silence have no tone yet.
    final old = heard.where((h) => h.db > -20 && !h.isTone(hz));
    run.check(
      heard.last.isTone(hz) && old.length <= 1,
      'after a seek to $second s${paused ? ', paused' : ''}: $heard',
    );
    run.check(
      !heard.any((h) => h.isTone(hz == 440 ? 880 : 440)),
      'the old tone after a seek to $second s: $heard',
    );
  }

  await seeks(70, 880, paused: false);
  await seeks(10, 440, paused: false);
  await player.pause();
  await run.wait(() => !player.state.playback.playing, 'the pause');
  await seeks(80, 880, paused: true);
}

Future<void> _join(CaseRun run) async {
  final player = await run.player();
  final ear = Ear(run, player);
  const period = 48000 / 440;
  Future<Media> tone(String name, double level) async => Media(
    await run.host.file(name, toneWav([(hz: 440, seconds: 1, level: level)])),
  );

  // The same tone, loud and then quiet, whole periods in each: a frame with
  // both levels has the join in it, and its periods tell of a gap or a cut.
  // A machine that stops for a while can miss a join or be late for it, so
  // one good join among the first is enough.
  final joins = <String>[];
  var good = false;
  ear.onFrame(() {
    final ups = crossings(ear.samples);
    if (ups.length < 10) return;
    double level(double from) => ear.samples
        .skip(from.ceil())
        .take(period.ceil())
        .fold(0, (m, s) => s.abs() > m ? s.abs() : m);
    final first = level(ups[1]);
    final last = level(ups[ups.length - 3]);
    if ((first - last).abs() < 0.2) return;
    final periods = [for (var i = 1; i < ups.length; i++) ups[i] - ups[i - 1]];
    final worst = periods.reduce(
      (a, b) => (a - period).abs() > (b - period).abs() ? a : b,
    );
    joins.add('${worst.toStringAsFixed(1)} samples');
    good |= (worst - period).abs() < 1;
  });
  await player.setPrefetchPlaylist(true);
  await player.setLoop(Loop.playlist);
  await player.openAll([
    await tone('join_loud.wav', 0.8),
    await tone('join_quiet.wav', 0.2),
  ], play: true);
  await run.wait(
    () => good || joins.length > 60,
    'a join in a frame',
    seen: () => '${ear.all.length} frames, the last ${ear.last}',
  );
  run.check(good, 'a period is $period samples, at the joins: $joins');
  run.check(
    run.ended.isNotEmpty &&
        run.ended.every((e) => e.reason == MpvEndFileReason.eof),
    'a track did not play to its end',
  );
}

Future<void> _edit(CaseRun run) async {
  final player = await run.player();
  final ear = Ear(run, player);
  Future<Media> tone(double hz, double seconds) async => Media(
    await run.host.file(
      'edit_${hz.round()}.wav',
      toneWav([(hz: hz, seconds: seconds, level: 0.5)]),
    ),
  );
  final indexes = <int>[];
  run.until(player.stream.playlist.listen((p) => indexes.add(p.index)));
  PrefetchState? next;
  run.until(player.stream.prefetchState.listen((s) => next = s));
  await player.setPrefetchPlaylist(true);
  await player.openAll([await tone(440, 60), await tone(660, 20)], play: true);
  await ear.hearsTone(440);
  // The wrong track is open already, ahead of its time.
  await player.seek(const Duration(seconds: 50));
  await run.wait(
    () => next == PrefetchState.ready,
    'the next track is prefetched',
    seen: () => next,
  );
  await player.replace(1, await tone(880, 20));
  await ear.hearsTone(880);
  run.check(
    !ear.all.any((h) => h.isTone(660)),
    'the track that was taken away played',
  );
  run.check(
    run.ended.length == 1 && run.ended.single.reason == MpvEndFileReason.eof,
    'the first track did not play to its end',
  );
  run.check(indexes.last == 1, 'the index is ${indexes.last}');
}

Future<void> _end(CaseRun run) async {
  final file = await run.host.file(
    'end.wav',
    toneWav([(hz: 440, seconds: 30, level: 0.5)]),
  );
  Future<Player> playing() async {
    final player = await run.player();
    final ear = Ear(run, player);
    await player.open(Media(file), play: true);
    await ear.hearsTone(440);
    return player;
  }

  for (var i = 0; i < 5; i++) {
    final two = await Future.wait([playing(), playing()]);
    await Future.wait([for (final player in two) player.dispose()]).timeout(
      const Duration(seconds: 90),
      onTimeout: () => throw StateError('two players never went, round $i'),
    );
  }
  await playing();
  run.check(run.errors.isEmpty, 'errors');
}

Future<void> _session(CaseRun run) async {
  final player = await run.player();
  final ear = Ear(run, player);
  await player.setLoop(Loop.file);
  await player.setMediaSession(const MediaSession(title: 'One', artist: 'A'));
  await player.open(
    Media(await run.host.fixture('sine_440hz_1s.wav')),
    play: true,
  );
  await ear.hearsTone(440);
  await player.setMediaSession(const MediaSession(title: 'Two'));
  run.check(
    player.state.settings.mediaSession?.title == 'Two',
    'the session is ${player.state.settings.mediaSession}',
  );
  await player.setMediaSession(null);
  run.check(player.state.settings.mediaSession == null, 'the session stays');
  await ear.hearsTone(440);
  run.check(run.errors.isEmpty, 'errors');
}
