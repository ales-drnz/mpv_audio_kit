// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

// A track whose source stops in the middle, a live one, and HTTPS, against
// case_server.dart. The desktop hosts have more of the first in
// test/runtime/network/gone_source_test.dart.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';

import 'case.dart';
import 'sound.dart';

const networkCases = [
  Case('C9', 'a live list is played to the end of the broadcast', _live),
  Case('C9f', 'and one that keeps its past, an EVENT list', _event),
  Case(
    'C9a',
    'an HLS session the server dropped goes on from a fresh URL',
    _session,
    release: 38,
  ),
  Case(
    'C9b',
    'a file refused with 404 goes on from a fresh URL',
    _notFound,
    release: 38,
  ),
  Case(
    'C9c',
    'a file refused with 401 goes on from a fresh URL',
    _refused,
    release: 38,
  ),
  Case(
    'C9d',
    'with no other source the track ends with an error, not in silence',
    _noOther,
    release: 38,
  ),
  Case('C9e', 'a server at another address goes on with the track', _moved),
  Case(
    'C10a',
    'a server with its own certificate is refused, then trusted',
    _ownCertificate,
    notOnWeb: 'the browser has its own certificates',
  ),
  Case(
    'C10b',
    'a public server is trusted',
    _publicServer,
    notOnWeb: 'the browser has its own certificates',
  ),
];

Future<void> _session(CaseRun run) =>
    _gone(run, '/hls/3/a.m3u8', fresh: '/hls/8/a.m3u8');

Future<void> _notFound(CaseRun run) =>
    _gone(run, '/cut/404/a.wav', fresh: '/file/8/a.wav');

Future<void> _refused(CaseRun run) =>
    _gone(run, '/cut/401/a.wav', fresh: '/file/8/a.wav');

Future<void> _noOther(CaseRun run) => _gone(run, '/hls/3/a.m3u8');

Future<void> _moved(CaseRun run) =>
    _gone(run, '/cut/0/a.wav', fresh: '/file/8/a.wav', isRetry: false);

/// Plays a track, then a short one after it, and throws when the track did
/// not go on from where it stopped or, with no other source, did not tell
/// why it ended. [first] is the path of the source the track starts from, and
/// [fresh] the one the resolver gives later: `null` for an app with no
/// resolver. With [isRetry] the resolver is told that the first one is
/// refused. Otherwise it is asked for the address, and gives another one of
/// the same server.
Future<void> _gone(
  CaseRun run,
  String first, {
  String? fresh,
  bool isRetry = true,
}) async {
  final player = await run.player();
  final base = run.host.server;
  final asked = <bool>[];
  final positions = <Duration>[];
  MpvFileEndedEvent? end;
  var waited = false;
  final next = Completer<void>();
  // The end and the index come in either order. A stop is the player that
  // opens the track again.
  bool ended() => end != null && end!.reason != MpvEndFileReason.stop;
  bool onFirst() => player.state.playback.playlist.index == 0;
  void onChange() {
    if (ended() && !onFirst() && !next.isCompleted) next.complete();
  }

  run
    ..until(
      player.stream.networkWait.listen((w) {
        if (w.phase == NetworkWaitPhase.waiting) waited = true;
      }),
    )
    ..until(
      player.stream.position.listen((p) {
        if (onFirst() && !ended()) positions.add(p);
      }),
    )
    ..until(
      player.stream.endFile.listen((e) {
        end = e;
        onChange();
      }),
    )
    ..until(player.stream.playlist.listen((_) => onChange()));
  String describe() =>
      'asked: $asked\nerrors: ${run.errors}\nend: $end\n'
      'wait: ${player.state.network.wait}\npositions: $positions';
  void check(bool ok, String what) {
    if (!ok) throw StateError('$what\n${describe()}');
  }

  if (fresh case final fresh?) {
    await player.setSourceResolver((r) {
      if (r.media.uri != 'track://1') return null;
      asked.add(r.isRetry);
      if (isRetry) return '$base${r.isRetry ? fresh : first}';
      // The same server under its other name, once the track waits.
      return waited
          ? '${base.replaceFirst('127.0.0.1', 'localhost')}$fresh'
          : '$base$first';
    });
  }
  await player.openAll([
    Media(fresh == null ? '$base$first' : 'track://1'),
    Media('$base/file/1/next.wav'),
  ], play: true);
  // As long as the slowest emulator needs: nothing is measured.
  await next.future.timeout(
    const Duration(minutes: 3),
    onTimeout: () => check(false, 'the next track never came, or in silence'),
  );
  if (fresh == null) {
    check(run.errors.any((e) => e is EndFileError), 'the error is not told');
    check(end?.reason == MpvEndFileReason.error, 'no error at its end');
    return;
  }
  check(!run.errors.any((e) => e is EndFileError), 'the track failed');
  check(end?.reason == MpvEndFileReason.eof, 'not played to its end');
  check(end?.readError == false, 'cut short');
  check(end?.skippedSegments == 0, 'segments left out');
  if (isRetry) {
    check(asked.length == 2 && !asked[0] && asked[1], 'asked once');
  } else {
    check(asked.length > 1 && !asked.contains(true), 'not refused');
  }
  for (var n = 1; n < positions.length; n++) {
    check(positions[n] >= positions[n - 1], 'the position went back');
  }
  check(
    positions.isNotEmpty && positions.last > const Duration(seconds: 6),
    'the rest was not played',
  );
}

/// Three segments of eight at first, one more each time the player asks
/// again, then the end.
Future<void> _live(CaseRun run) => _broadcast(run, 'live');

Future<void> _event(CaseRun run) => _broadcast(run, 'event');

Future<void> _broadcast(CaseRun run, String kind) async {
  final player = await run.player();
  var live = false;
  var reached = Duration.zero;
  run
    ..until(player.stream.live.listen((l) => live |= l))
    ..until(
      player.stream.position.listen((p) {
        if (p > reached) reached = p;
      }),
    );
  final ear = Ear(run, player);
  // A list of its own for each try of the case.
  final name = DateTime.now().microsecondsSinceEpoch;
  await player.open(Media('${run.host.server}/$kind/$name/a.m3u8'), play: true);
  await run.wait(
    () => player.state.playback.completed || run.errors.isNotEmpty,
    'the end of the broadcast',
    seen: () => 'at $reached, ${player.state.network.wait}',
    limit: const Duration(minutes: 3),
  );
  run
    ..check(live, 'never live')
    ..check(run.errors.isEmpty, 'errors')
    ..check(
      reached > const Duration(milliseconds: 7500),
      'ended at $reached, of 8 s',
    )
    ..check(ear.all.any((h) => h.db > -60), 'nothing was heard');
}

/// Opens [url] and says whether it loaded, before its end.
Future<bool> _loads(CaseRun run, Player player, String url) async {
  run.ended.clear();
  var loaded = false;
  final sub = player.stream.seekCompleted.listen((_) => loaded = true);
  try {
    await player.open(Media(url), play: false);
    await run.wait(() => loaded || run.ended.isNotEmpty, '$url opens or not');
    return loaded;
  } finally {
    await sub.cancel();
    await player.stop();
  }
}

Future<void> _ownCertificate(CaseRun run) async {
  final player = await run.player();
  await player.setNetworkRecovery(NetworkRecovery.off);
  final url = '${run.host.tlsServer}/file/1/a.wav';
  run.check(!await _loads(run, player, url), 'an unknown server is trusted');
  final pem = await rootBundle.load('assets/fixtures/tls_cert.pem');
  await player.setTlsExtraCaFile(
    await run.host.file('tls_cert.pem', Uint8List.sublistView(pem)),
  );
  run.check(await _loads(run, player, url), 'its certificate is refused');
  await player.setTlsExtraCaFile('');
  run.check(!await _loads(run, player, url), 'trusted without its file');
}

Future<void> _publicServer(CaseRun run) async {
  final player = await run.player();
  await player.setNetworkRecovery(NetworkRecovery.off);
  // A fixture of this repository, over a chain of the public roots.
  const url =
      'https://raw.githubusercontent.com/ales-drnz/mpv_audio_kit/main/'
      'test_app/assets/fixtures/sine_440hz_1s.wav';
  // The host can be busy: three tries.
  for (var i = 0; i < 3; i++) {
    if (await _loads(run, player, url)) return;
  }
  run.check(false, 'the public server does not open');
}
