// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

// What a file says of itself, the ones that do not open, and the order of
// the events.

import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';

import 'case.dart';
import 'parity_scenario.dart';
import 'parity_trace.dart';
import 'sound.dart';

const fileCases = [
  Case('C8', 'the tags and the cover of a file, whatever its name', _tags),
  Case('C13', 'what does not open says why, once', _errors),
  Case('C14', 'the events come in the order of every platform', _events),
];

Future<void> _tags(CaseRun run) async {
  final player = await run.player();
  Future<void> open(String uri) async {
    final started = player.stream.seekCompleted.first;
    await player.open(Media(uri), play: false);
    await started.timeout(const Duration(seconds: 90));
  }

  await open(await run.host.fixture('tagged.m4a'));
  await run.wait(
    () =>
        player.state.file.coverArt != null &&
        player.state.file.metadata.isNotEmpty,
    'the tags and the cover',
    seen: () => player.state.file.metadata,
  );
  final tags = player.state.file.metadata;
  for (final MapEntry(:key, :value) in const {
    'title': 'Tagged Title',
    'artist': 'Tagged Artist',
    'album': 'Tagged Album',
  }.entries) {
    run.check(tags[key] == value, 'the $key is not "$value" in $tags');
  }
  final cover = player.state.file.coverArt!;
  // Width and height, in the first chunk of a PNG.
  final size = cover.bytes.length < 24
      ? 'cut short'
      : '${cover.bytes[19]}x${cover.bytes[23]}';
  run.check(
    cover.mimeType == 'image/png' && size == '120x120',
    'the cover is ${cover.mimeType}, $size',
  );

  // A file of the page has no name.
  if (run.host.isWeb) return;
  const name = 'Però 日本語 #1 100%20.wav';
  await open(
    await run.host.file(name, toneWav([(hz: 440, seconds: 1, level: 0.5)])),
  );
  final seen = player.state.file.filename;
  run.check(seen == name, 'the name is "$seen"');
}

Future<void> _errors(CaseRun run) async {
  final player = await run.player();
  for (final uri in [
    run.host.isWeb ? '${run.host.server}/nothing.flac' : '/no/such/file.flac',
    '${run.host.server}/nothing/here.flac',
  ]) {
    run.errors.clear();
    run.ended.clear();
    await player.open(Media(uri), play: true);
    await run.wait(() => run.ended.isNotEmpty, 'the end of $uri');
    await run.wait(
      () => run.errors.any((e) => e is EndFileError),
      'the error of $uri',
      seen: run.describe,
    );
    run.check(
      run.ended.length == 1 &&
          run.ended.single.reason == MpvEndFileReason.error &&
          run.errors.whereType<EndFileError>().length == 1,
      '$uri does not end once, with an error',
    );
  }

  // An asset that is not there never reaches mpv.
  Object? refused;
  if (!run.host.isWeb) {
    try {
      await player.open(const Media('asset:///no/such/asset.flac'));
    } on SourceException catch (e) {
      refused = e;
    }
    run.check(refused != null, 'no SourceException for a missing asset');
  }

  // An output that cannot open: the file writer, where there is no folder.
  // The player goes on in silence, and says so.
  run.errors.clear();
  await player.setRawProperty('ao-pcm-file', '/no/such/folder/a.wav');
  await player.setRawProperty('ao', 'pcm');
  await player.open(
    Media(await run.host.fixture('sine_440hz_1s.wav')),
    play: true,
  );
  bool ours(PlayerError e) => e is LogError && e.prefix == 'mpv_audio_kit';
  await run.wait(
    () => run.errors.any(ours) && player.state.playback.completed,
    'the error of an output that cannot open',
    seen: () => '${player.state.output.currentAo}, ${run.describe()}',
  );
  run.check(run.errors.where(ours).length == 1, 'not told once');
}

Future<void> _events(CaseRun run) async {
  final fixtures = ParityFixtures(
    long: await run.host.file(
      'parity_long.wav',
      toneWav([(hz: 440, seconds: 5, level: 0.5)], rate: 44100),
    ),
    first: await run.host.file(
      'parity_first.wav',
      toneWav([(hz: 440, seconds: 1, level: 0.5)], channels: 2),
    ),
    second: await run.host.file(
      'parity_second.wav',
      toneWav([(hz: 440, seconds: 1, level: 0.5)], rate: 22050),
    ),
    // From the source resolver, which gives mpv an address as it is.
    cover: run.host.isWeb
        ? await run.host.fixture('sine_with_cover.flac')
        : await run.host.file(
            'parity_cover.flac',
            Uint8List.sublistView(
              await rootBundle.load('assets/fixtures/sine_with_cover.flac'),
            ),
          ),
  );
  final trace = await runParityScenario(fixtures);
  final wanted = const LineSplitter().convert(parityTrace.trim());
  for (var i = 0; i < wanted.length || i < trace.length; i++) {
    final want = i < wanted.length ? wanted[i] : 'nothing';
    final got = i < trace.length ? trace[i] : 'nothing';
    run.check(want == got, 'event $i is "$got", not "$want"');
  }
}
