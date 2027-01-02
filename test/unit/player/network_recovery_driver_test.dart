// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

// The recovery driver of the player against a core in memory: the native
// signals of patch network_hold (network-held, demuxer-read-error, the open
// cause of END_FILE) go in, and the commands and the state come out. The
// timers of the attempts are those of [recoveryTimer], fired by hand.

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:mpv_audio_kit/src/internals/event_loop/core_events.dart';
import 'package:mpv_audio_kit/src/internals/sources/server_probe.dart';
import 'package:mpv_audio_kit/src/internals/sources/server_probe_io.dart';
import 'package:mpv_audio_kit/src/internals/transport/recovery_machine.dart';

import '../../_helpers/fake_mpv.dart';
import '../../_helpers/wait_until.dart';

/// The timers the driver started, in order; [fire] runs the last one that
/// is still live.
final class _Timers {
  final List<(Duration, void Function(), List<bool>)> started = [];

  void Function() start(Duration delay, void Function() fire) {
    final cancelled = [false];
    started.add((delay, fire, cancelled));
    return () => cancelled[0] = true;
  }

  List<Duration> get live => [
    for (final (d, _, c) in started)
      if (!c[0]) d,
  ];

  void fire() {
    final (_, f, c) = started.lastWhere((t) => !t.$3[0]);
    c[0] = true;
    f();
  }
}

// MPV_END_FILE_REASON_*.
const _eof = 0;
const _error = 4;

// patch open_error: why a file failed to open.
const _causeNetwork = 1;
const _causeContent = 2;
const _causeBlocked = 3;
const _causeServer = 4;

List<Map<String, Object?>> _playlist(List<int> ids, {int? current}) => [
  for (final id in ids)
    {'filename': 'http://host/$id.flac', 'id': id, 'current': id == current},
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Timers timers;
  late FakeMpvSession session;
  late Player player;
  late List<PlayerError> errors;

  setUp(() async {
    timers = _Timers();
    recoveryTimer = timers.start;
    session = FakeMpvSession();
    player = Player.withSession(session);
    await player.initialized;
    errors = [];
    player.stream.error.listen(errors.add);
    // The intent of a player that plays.
    await player.play();
  });

  tearDown(() async {
    await player.dispose();
    recoveryTimer = defaultRecoveryTimer;
  });

  Future<void> settle() => pumpEventQueue();

  // Entry [id] fails to open for [cause] and the core goes idle, keeping
  // the playlist: what network_hold does for a network cause.
  Future<void> openFails(int id, int cause) async {
    session.startFile(id);
    session.endFile(id, reason: _error, error: -13, openCause: cause);
    session.emit(MpvEventPropertyInt('idle-active', 1));
    await settle();
  }

  test('the core holds network errors and reports them', () {
    final recipe = session.recipe!;
    expect(recipe.postInitOptions['network-hold'], 'yes');
    expect(recipe.preInitOptions, isNot(contains('network-hold')));
    final observed = recipe.observes.map((o) => o.name).toSet();
    expect(observed, containsAll(['network-held', 'demuxer-read-error']));
    // mpv sends the changes of one update in the order they were observed:
    // the cause and the Retry-After come before the flags they explain.
    final order = recipe.observes.map((o) => o.name).toList();
    for (final why in ['demuxer-read-cause', 'demuxer-retry-after']) {
      for (final flag in ['network-held', 'demuxer-read-error']) {
        expect(order.indexOf(why), lessThan(order.indexOf(flag)));
        expect(order.indexOf(why), isNonNegative);
      }
    }
    expect(
      recipe.preInitOptions['stream-lavf-o'],
      isNot(contains('reconnect_on_network_error')),
    );
  });

  test('an entry whose host does not answer stays the current one and '
      'opens again after a second, silently', () async {
    session.reads['playlist'] = (0, _playlist([5, 6]));
    await openFails(5, _causeNetwork);

    final s = player.state;
    expect(s.playback.playWhenReady, isTrue);
    expect(s.network.buffering, isTrue);
    expect(s.playback.completed, isFalse);
    expect(s.network.wait.phase, NetworkWaitPhase.waiting);
    expect(s.network.wait.cause, NetworkCause.network);
    expect(s.network.wait.attempt, 0);
    expect(errors, isEmpty);
    expect(timers.live, [const Duration(seconds: 1)]);

    timers.fire();
    await settle();
    expect(session.commands.last, ['playlist-play-index', '0']);
    expect(player.state.network.wait.attempt, 1);
  });

  test('a jump() of the user that the core has not started yet is not '
      'undone by an attempt due in between', () async {
    session.reads['playlist'] = (0, _playlist([5, 6]));
    session.reads['playlist-count'] = (0, 2);
    await openFails(5, _causeNetwork);
    await player.jump(1);
    await settle();
    // Its START_FILE not come yet: the attempt is due.
    for (var n = 0; n < 3 && timers.live.isNotEmpty; n++) {
      timers.fire();
      await settle();
    }
    expect(
      session.commands.where((c) => c.first == 'playlist-play-index').last,
      ['playlist-play-index', '1'],
      reason: 'the entry the user chose plays',
    );
  });

  test('a next() of the user that the core has not started yet is not '
      'undone by an attempt due in between', () async {
    session.reads['playlist'] = (0, _playlist([5, 6]));
    await openFails(5, _causeNetwork);
    await player.next();
    await settle();
    for (var n = 0; n < 3 && timers.live.isNotEmpty; n++) {
      timers.fire();
      await settle();
    }
    expect(
      session.commands.where((c) => c.join(' ') == 'playlist-play-index 0'),
      isEmpty,
      reason: 'the entry the user moved to plays',
    );
  });

  test('an attempt due while an open() that then fails is loading comes '
      'again', () async {
    // The asset of the open(), read until [asset] tells it is missing.
    final asset = Completer<ByteData?>();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMessageHandler('flutter/assets', (_) => asset.future);
    addTearDown(() => messenger.setMockMessageHandler('flutter/assets', null));
    session.reads['playlist'] = (0, _playlist([5, 6]));
    final opened = expectLater(
      player.open(const Media('asset://missing.flac'), play: true),
      throwsA(anything),
    );
    await settle();
    // The entry that played before the open() fails meanwhile.
    await openFails(5, _causeNetwork);
    timers.fire();
    await settle();
    expect(
      session.commands.where((c) => c.first == 'playlist-play-index'),
      isEmpty,
      reason: 'the open() is about to replace the entry',
    );
    asset.complete(null);
    await opened;
    await settle();

    expect(player.state.network.wait.phase, NetworkWaitPhase.waiting);
    expect(timers.live, isNotEmpty, reason: 'another attempt is due');
    timers.fire();
    await settle();
    expect(session.commands.last, ['playlist-play-index', '0']);
    expect(player.state.network.wait.attempt, 1);
  });

  test('an open the core refuses comes again', () async {
    session.reads['playlist'] = (0, _playlist([5, 6]));
    await openFails(5, _causeNetwork);
    session.commandReply = (args) => args.first == 'playlist-play-index'
        ? (MpvError.mpvErrorCommand, null)
        : (MpvError.mpvErrorSuccess, null);
    timers.fire();
    await settle();
    expect(player.state.network.wait.phase, NetworkWaitPhase.waiting);
    expect(timers.live, isNotEmpty, reason: 'another attempt is due');
    session.commandReply = (_) => (MpvError.mpvErrorSuccess, null);
    session.requests.clear();
    timers.fire();
    await settle();
    expect(session.requests, contains('command playlist-play-index 0'));
  });

  test('an entry refused before the playlist told it current is the current '
      'one while it waits', () async {
    // The core opened it and failed within one update of its properties:
    // the only playlist told is the one before the open.
    session.emit(MpvEventPropertyNode('playlist', _playlist([5, 6])));
    await settle();
    expect(player.state.playback.playlist.index, -1);
    await openFails(5, _causeNetwork);
    expect(player.state.network.wait.phase, NetworkWaitPhase.waiting);
    expect(player.state.playback.playlist.index, 0);
  });

  test(
    'a playlist the core does not answer leaves the entry waiting',
    () async {
      session.reads['playlist'] = (0, _playlist([5, 6]));
      await openFails(5, _causeNetwork);
      session.reads.remove('playlist');
      timers.fire();
      await settle();
      expect(player.state.network.wait.phase, NetworkWaitPhase.waiting);
      expect(timers.live, isNotEmpty, reason: 'another attempt is due');
    },
  );

  test('an attempt that fails is a NetworkError, and the next one waits '
      'longer', () async {
    session.reads['playlist'] = (0, _playlist([5, 6]));
    await openFails(5, _causeServer);
    timers.fire();
    await settle();
    await openFails(5, _causeServer);

    expect(errors, [
      isA<NetworkError>()
          .having((e) => e.cause, 'cause', NetworkCause.server)
          .having((e) => e.attempt, 'attempt', 1)
          .having((e) => e.givenUp, 'givenUp', isFalse),
    ]);
    expect(timers.live, [const Duration(seconds: 2)]);
    expect(player.state.playback.playWhenReady, isTrue);
  });

  test('the entry that opens ends the wait once it plays', () async {
    session.reads['playlist'] = (0, _playlist([5, 6]));
    await openFails(5, _causeNetwork);
    timers.fire();
    await settle();
    session.startFile(5);
    session.emit(MpvEventPropertyInt('idle-active', 0));
    session.emit(MpvEventFileLoaded());
    session.emit(MpvEventPropertyDouble('time-pos', 0.5));
    await settle();
    expect(player.state.network.wait, NetworkWait.none);
    expect(timers.live, isEmpty);
    expect(errors, isEmpty);
  });

  test('a content error moves on as before', () async {
    session.reads['playlist'] = (0, _playlist([5, 6]));
    session.startFile(5);
    session.endFile(5, reason: _error, error: -13, openCause: _causeContent);
    await settle();
    expect(errors.single, isA<EndFileError>());
    expect(player.state.network.wait, NetworkWait.none);
    expect(timers.live, isEmpty);
  });

  test('pause stops the attempts and play tries at once', () async {
    session.reads['playlist'] = (0, _playlist([5, 6]));
    await openFails(5, _causeNetwork);
    await player.pause();
    expect(timers.live, isEmpty);
    expect(player.state.network.wait.nextRetryAt, isNull);

    session.commands.clear();
    await player.play();
    await settle();
    expect(session.commands, contains(equals(['playlist-play-index', '0'])));
    expect(player.state.playback.playWhenReady, isTrue);
  });

  test('a held entry is read again from the end of its cache, with no '
      'seek: the decoder goes on', () async {
    session.startFile(7);
    session.emit(MpvEventFileLoaded());
    session.emit(MpvEventPropertyDouble('time-pos', 42));
    session.emit(MpvEventPropertyInt('network-held', 1));
    session.reads['seekable'] = (0, 'yes');
    await settle();
    expect(player.state.network.wait.phase, NetworkWaitPhase.waiting);
    expect(player.state.playback.playWhenReady, isTrue);

    timers.fire();
    await settle();
    expect(session.properties['demuxer-read-retry'], 'yes');
    expect(session.commands.where((c) => c.first == 'seek'), isEmpty);

    // The server is back: the core reads again and the playback passes the
    // point it stopped at.
    session.emit(MpvEventPropertyInt('network-held', 0));
    session.emit(MpvEventPropertyDouble('time-pos', 42.5));
    await settle();
    expect(player.state.network.wait, NetworkWait.none);
  });

  test('a held entry the core cannot read again in place (nothing read '
      'yet) is read again by a seek to where it waits', () async {
    session.writeRc = (name, _) => name == 'demuxer-read-retry'
        ? MpvError.mpvErrorPropertyError
        : MpvError.mpvErrorSuccess;
    session.startFile(7);
    session.emit(MpvEventFileLoaded());
    session.emit(MpvEventPropertyDouble('time-pos', 42));
    session.emit(MpvEventPropertyInt('network-held', 1));
    session.reads['seekable'] = (0, 'yes');
    await settle();
    timers.fire();
    await settle();
    expect(session.requests, contains('set demuxer-read-retry'));
    expect(session.commands.last, ['seek', '42.000000', 'absolute']);
  });

  test('a seek of the user while an attempt on the held entry waits for '
      'the core is not undone by the seek of the attempt', () async {
    session.writeRc = (name, _) => name == 'demuxer-read-retry'
        ? MpvError.mpvErrorPropertyError
        : MpvError.mpvErrorSuccess;
    session.startFile(7);
    session.emit(MpvEventFileLoaded());
    session.emit(MpvEventPropertyDouble('time-pos', 42));
    session.emit(MpvEventPropertyDouble('duration', 300));
    session.emit(MpvEventPropertyInt('network-held', 1));
    session.reads['seekable'] = (0, 'yes');
    await settle();
    session.hold();
    timers.fire();
    await settle();
    final seek = player.seek(const Duration(seconds: 60));
    await settle();
    session.release();
    await seek;
    await settle();
    expect(session.commands.where((c) => c.first == 'seek').map((c) => c[1]), [
      '60.000000',
    ], reason: 'the attempt seeks no more once the user moved');
  });

  test('a read error while the cache plays tries the read again', () async {
    session.startFile(7);
    session.emit(MpvEventFileLoaded());
    session.emit(MpvEventPropertyDouble('time-pos', 10));
    session.emit(MpvEventPropertyInt('demuxer-read-error', 1));
    await settle();
    expect(player.state.network.wait.phase, NetworkWaitPhase.reading);
    timers.fire();
    await settle();
    expect(session.properties['demuxer-read-retry'], 'yes');
  });

  test('an attempt that finds the entry held, with no notification of it, '
      'waits as for a hold', () async {
    session.startFile(7);
    session.emit(MpvEventFileLoaded());
    session.emit(MpvEventPropertyDouble('time-pos', 10));
    session.emit(MpvEventPropertyInt('demuxer-read-error', 1));
    await settle();
    session.reads['network-held'] = (0, 'yes');
    session.reads['seekable'] = (0, 'yes');
    timers.fire();
    await settle();
    expect(session.properties, isNot(contains('demuxer-read-retry')));
    expect(player.state.network.wait.phase, NetworkWaitPhase.waiting);
    expect(player.state.network.buffering, isTrue);
    // The attempt of the hold reads it again in place.
    timers.fire();
    await settle();
    expect(session.properties['demuxer-read-retry'], 'yes');
  });

  test('a budget that ends while an open runs leaves the intent to that '
      'open', () async {
    await player.setNetworkRecovery(
      const NetworkRecovery(giveUpAfter: Duration.zero),
    );
    session.reads['playlist'] = (0, _playlist([5]));
    await openFails(5, _causeNetwork);
    session.hold();
    final opening = player.open(const Media('/tmp/next.wav'), play: true);
    await settle();
    timers.fire();
    await settle();
    session.release();
    await opening;
    await settle();
    expect(player.state.playback.playWhenReady, isTrue);
    expect(session.properties['pause'], 'no');
  });

  test('the recovery gives up after its budget: paused, on the entry, '
      'and play() tries again', () async {
    await player.setNetworkRecovery(
      const NetworkRecovery(giveUpAfter: Duration.zero),
    );
    session.reads['playlist'] = (0, _playlist([5, 6]));
    await openFails(5, _causeNetwork);
    timers.fire();
    await settle();

    expect(player.state.network.wait.phase, NetworkWaitPhase.givenUp);
    expect(player.state.playback.playWhenReady, isFalse);
    expect(player.state.network.buffering, isFalse);
    expect(session.properties['pause'], 'yes');
    expect(
      errors.last,
      isA<NetworkError>().having((e) => e.givenUp, 'givenUp', isTrue),
    );
    expect(player.state.playback.playlist.index, 0);
  });

  test('setNetworkRecovery(off) writes network-hold and ends a wait', () async {
    session.reads['playlist'] = (0, _playlist([5, 6]));
    await openFails(5, _causeNetwork);
    await player.setNetworkRecovery(NetworkRecovery.off);
    expect(session.properties['network-hold'], 'no');
    expect(player.state.settings.networkRecovery, NetworkRecovery.off);
    expect(player.state.network.wait, NetworkWait.none);
    expect(timers.live, isEmpty);
  });

  test('off, a network error ends the entry as before', () async {
    await player.setNetworkRecovery(NetworkRecovery.off);
    session.startFile(5);
    session.endFile(5, reason: _error, error: -13, openCause: _causeNetwork);
    await settle();
    expect(errors.single, isA<EndFileError>());
    expect(player.state.network.wait, NetworkWait.none);
  });

  test('a stop ends the wait', () async {
    session.reads['playlist'] = (0, _playlist([5, 6]));
    await openFails(5, _causeNetwork);
    await player.stop();
    expect(player.state.network.wait, NetworkWait.none);
    expect(timers.live, isEmpty);
  });

  test('next() from an entry that waits plays the next one', () async {
    session.reads['playlist'] = (0, _playlist([5, 6]));
    session.reads['idle-active'] = (0, 'yes');
    await openFails(5, _causeNetwork);
    await player.next();
    await settle();
    expect(session.commands.last, ['playlist-play-index', '1']);
    expect(player.state.network.wait, NetworkWait.none);
  });

  // The attempt starts after each of the reads of next(), and its
  // START_FILE comes at the reply or once next() is done, as mpv sends it
  // some time after it took the command.
  group('next() while an attempt opens the entry that waits leaves it', () {
    for (final paused in [false, true]) {
      for (final late in [false, true]) {
        for (var reads = 0; reads <= 4; reads++) {
          test('after $reads reads, ${paused ? 'paused' : 'playing'}, '
              'START_FILE ${late ? 'late' : 'at once'}', () async {
            session.reads['playlist'] = (0, _playlist([5, 6]));
            session.reads['idle-active'] = (0, 'yes');
            await openFails(5, _causeNetwork);
            if (paused) await player.pause();
            session.commands.clear();
            // The core as mpv runs the commands, in the order they come.
            int? opens;
            session.commandReply = (args) {
              switch (args) {
                case ['playlist-play-index', final index]:
                  opens = [5, 6][int.parse(index)];
                  session.reads['idle-active'] = (0, 'no');
                  final id = opens!;
                  if (!late) scheduleMicrotask(() => session.startFile(id));
                case ['playlist-next', _]:
                  opens = opens == 5 ? 6 : null;
              }
              return (0, null);
            };
            session.hold();
            final moved = player.next();
            await settle();
            for (var i = 0; i < reads; i++) {
              session.releaseNext();
              await settle();
            }
            if (paused) {
              unawaited(player.retry());
            } else if (timers.live.isNotEmpty) {
              timers.fire();
            }
            await settle();
            session.release();
            expect(await moved, isTrue);
            await settle();
            // Paused, with no attempt sent, the core stays idle and the
            // entry it moved to is the kept one.
            if (paused && session.commands.isEmpty) {
              expect(player.state.playback.playlist.index, 1);
            } else {
              expect(opens, 6);
            }
            expect(player.state.network.wait, NetworkWait.none);
          });
        }
      }
    }
  });

  // The last attempt fails and the player goes on to 6 by itself, after
  // each of the reads of next(): the START_FILE of 6 comes at once, or once
  // next() is done.
  group('next() while the player leaves the refused entry skips none', () {
    for (final late in [false, true]) {
      for (var reads = 0; reads <= 6; reads++) {
        test(
          'after $reads reads, START_FILE ${late ? 'late' : 'at once'}',
          () async {
            session.reads['playlist'] = (0, _playlist([5, 6, 7]));
            session.reads['idle-active'] = (0, 'yes');
            session.emit(
              MpvEventPropertyNode('playlist', _playlist([5, 6, 7])),
            );
            var opens = 5;
            var starts = true;
            session.commandReply = (args) {
              switch (args) {
                case ['playlist-play-index', final index]:
                  opens = [5, 6, 7][int.parse(index)];
                case ['playlist-next', _]:
                  opens++;
              }
              session.reads['idle-active'] = (0, 'no');
              final id = opens;
              if (starts) scheduleMicrotask(() => session.startFile(id));
              return (0, null);
            };
            void fails() {
              session.reads['idle-active'] = (0, 'yes');
              session.endFile(
                5,
                reason: _error,
                error: -13,
                openCause: _causeBlocked,
              );
              session.emit(MpvEventPropertyInt('idle-active', 1));
            }

            await openFails(5, _causeBlocked);
            for (var attempt = 0; attempt < 3; attempt++) {
              timers.fire();
              await settle();
              if (attempt < 2) fails();
              await settle();
            }
            starts = !late;
            session.hold();
            fails();
            final moved = player.next();
            await settle();
            for (var i = 0; i < reads; i++) {
              session.releaseNext();
              await settle();
            }
            session.release();
            expect(await moved, isTrue);
            if (late) session.startFile(opens);
            await settle();
            expect(opens, 6);
            expect(player.state.network.wait, NetworkWait.none);
          },
        );
      }
    }
  });

  for (final (name, call) in <(String, Future<bool> Function(Player))>[
    ('nextPlaylist()', (p) => p.nextPlaylist()),
    ('previousPlaylist()', (p) => p.previousPlaylist()),
  ]) {
    test('$name ends the wait of the entry it leaves', () async {
      session.reads['playlist-pos'] = (0, '0');
      session.startFile(5);
      session.emit(MpvEventFileLoaded());
      session.emit(MpvEventPropertyInt('network-held', 1));
      await settle();
      expect(player.state.network.wait.phase, NetworkWaitPhase.waiting);
      expect(await call(player), isTrue);
      await settle();
      expect(player.state.network.wait, NetworkWait.none);
      expect(timers.live, isEmpty);
    });
  }

  // Entries 5 and 6 come from one playlist, 7 and 8 from another.
  List<Map<String, Object?>> lists() => [
    for (final (id, list) in [(5, 'a'), (6, 'a'), (7, 'b'), (8, 'b')])
      {'filename': 'http://host/$id.flac', 'id': id, 'playlist-path': list},
  ];

  for (final (name, from, to, call)
      in <(String, int, int, Future<bool> Function(Player))>[
        ('nextPlaylist()', 5, 2, (p) => p.nextPlaylist()),
        ('previousPlaylist()', 8, 0, (p) => p.previousPlaylist()),
      ]) {
    test('$name leaves an entry that never opened', () async {
      session.reads['playlist'] = (0, lists());
      session.reads['idle-active'] = (0, 'yes');
      session.reads['playlist-pos'] = (0, '-1');
      session.emit(MpvEventPropertyNode('playlist', lists()));
      await openFails(from, _causeNetwork);
      session.commands.clear();
      expect(await call(player), isTrue);
      await settle();
      expect(session.commands, [
        ['playlist-play-index', '$to'],
      ]);
      expect(player.state.network.wait, NetworkWait.none);
      expect(timers.live, isEmpty);
    });
  }

  test('nextPlaylist() with no other playlist leaves the wait', () async {
    session.reads['playlist'] = (0, lists());
    session.reads['idle-active'] = (0, 'yes');
    session.reads['playlist-pos'] = (0, '-1');
    session.emit(MpvEventPropertyNode('playlist', lists()));
    await openFails(7, _causeNetwork);
    session.commands.clear();
    expect(await player.nextPlaylist(), isFalse);
    expect(session.commands, isEmpty);
    expect(player.state.network.wait.phase, NetworkWaitPhase.waiting);
  });

  for (final paused in [false, true]) {
    test('two next() with no await move by two from an entry that waits'
        '${paused ? ', paused' : ''}', () async {
      session.reads['playlist'] = (0, _playlist([5, 6, 7]));
      session.reads['idle-active'] = (0, 'yes');
      session.emit(MpvEventPropertyNode('playlist', _playlist([5, 6, 7])));
      if (paused) await player.pause();
      await openFails(5, _causeNetwork);
      var at = 0;
      session.commandReply = (args) {
        if (args case ['playlist-play-index', final index]) {
          at = int.parse(index);
          session.reads['idle-active'] = (0, 'no');
        }
        if (args.first == 'playlist-next') at++;
        return (0, null);
      };
      expect(await Future.wait([player.next(), player.next()]), [true, true]);
      await settle();
      if (paused) {
        expect(player.state.playback.playlist.index, 2);
      } else {
        expect(at, 2);
      }
      expect(player.state.network.wait, NetworkWait.none);
    });
  }

  for (final (name, move) in [
    ('next', (Player p) => p.next(force: true)),
    ('previous', (Player p) => p.previous(force: true)),
  ]) {
    test('$name(force: true) past the end stops the player while an attempt '
        'opens the entry', () async {
      session.reads['playlist'] = (0, _playlist([5]));
      await openFails(5, _causeNetwork);
      timers.fire();
      await settle();
      session.startFile(5);
      await settle();
      await move(player);
      expect(
        session.commands.where((c) => c.first.startsWith('playlist-')).last,
        [name == 'next' ? 'playlist-next' : 'playlist-prev', 'force'],
      );
    });
  }

  test('next() once the entry opened again moves as from any other', () async {
    session.reads['playlist'] = (0, _playlist([5, 6]));
    await openFails(5, _causeNetwork);
    timers.fire();
    await settle();
    session
      ..startFile(5)
      ..emit(MpvEventFileLoaded(path: 'http://host/5.flac'));
    await settle();
    await player.next();
    expect(session.commands.map((c) => c.first), contains('playlist-next'));
  });

  test('retry() tries at once', () async {
    session.reads['playlist'] = (0, _playlist([5, 6]));
    await openFails(5, _causeNetwork);
    session.commands.clear();
    await player.retry();
    await settle();
    expect(session.commands, [
      ['playlist-play-index', '0'],
    ]);
  });

  test('the end of an entry ends a read error that was not held', () async {
    session.startFile(7);
    session.emit(MpvEventFileLoaded());
    session.emit(MpvEventPropertyInt('demuxer-read-error', 1));
    await settle();
    session.endFile(7, reason: _eof);
    await settle();
    expect(player.state.network.wait, NetworkWait.none);
    expect(timers.live, isEmpty);
  });

  test('an entry removed while it waits paused ends the wait at once, '
      'with no attempt to find it gone', () async {
    session.reads['playlist'] = (0, _playlist([5, 6]));
    await player.pause();
    await openFails(5, _causeNetwork);
    expect(player.state.network.wait.phase, NetworkWaitPhase.waiting);
    session.emit(MpvEventPropertyNode('playlist', _playlist([6])));
    await settle();
    expect(player.state.network.wait, NetworkWait.none);
    expect(timers.live, isEmpty);
  });

  test(
    'an entry removed while it waits ends the wait as a kept stop',
    () async {
      session.reads['playlist'] = (0, _playlist([5, 6]));
      await openFails(5, _causeNetwork);
      session.reads['playlist'] = (0, _playlist([6]));
      timers.fire();
      await settle();
      expect(
        session.commands.where((c) => c.first == 'playlist-play-index'),
        isEmpty,
      );
      expect(player.state.network.wait, NetworkWait.none);
      expect(player.state.playback.playWhenReady, isFalse);
      expect(player.state.network.buffering, isFalse);
      expect(timers.live, isEmpty);
    },
  );

  test('a held entry that cannot seek opens again from its start in its '
      'first second', () async {
    session.reads['playlist'] = (0, _playlist([7, 8]));
    session.reads['seekable'] = (0, 'no');
    session.startFile(7);
    session.emit(MpvEventFileLoaded());
    session.emit(MpvEventPropertyDouble('time-pos', 0.4));
    session.emit(MpvEventPropertyDouble('duration', 300));
    session.emit(MpvEventPropertyInt('network-held', 1));
    await settle();
    timers.fire();
    await settle();
    expect(session.commands.last, ['playlist-play-index', '0']);
    expect(player.state.network.wait.phase, NetworkWaitPhase.waiting);
  });

  test('a held entry that cannot seek and played past its first second is '
      'given up: it cannot resume where it stopped', () async {
    session.reads['seekable'] = (0, 'no');
    session.startFile(7);
    session.emit(MpvEventFileLoaded());
    session.emit(MpvEventPropertyDouble('time-pos', 42));
    session.emit(MpvEventPropertyDouble('duration', 300));
    session.emit(MpvEventPropertyInt('network-held', 1));
    await settle();
    timers.fire();
    await settle();
    expect(player.state.network.wait.phase, NetworkWaitPhase.givenUp);
    expect(player.state.playback.playWhenReady, isFalse);
    expect(
      errors.single,
      isA<NetworkError>().having((e) => e.givenUp, 'givenUp', isTrue),
    );
    expect(session.commands.where((c) => c.first == 'seek'), isEmpty);
  });

  test('a live stream held anywhere opens again', () async {
    session.reads['playlist'] = (0, _playlist([7]));
    session.reads['seekable'] = (0, 'no');
    session.startFile(7);
    session.emit(MpvEventFileLoaded());
    session.emit(MpvEventPropertyDouble('time-pos', 3600));
    session.emit(MpvEventPropertyInt('network-held', 1));
    await settle();
    timers.fire();
    await settle();
    expect(session.commands.last, ['playlist-play-index', '0']);
  });

  test('a live stream opens again also with the duration mpv raises as it '
      'reads', () async {
    session.reads['playlist'] = (0, _playlist([7]));
    session.reads['seekable'] = (0, 'no');
    session.startFile(7);
    session.emit(MpvEventFileLoaded());
    session.emit(MpvEventPropertyDouble('time-pos', 9.6));
    session.emit(MpvEventPropertyDouble('duration', 9.952653));
    session.emit(MpvEventPropertyDouble('demuxer-cache-time', 9.952653));
    session.emit(MpvEventPropertyInt('network-held', 1));
    await settle();
    timers.fire();
    await settle();
    expect(session.commands.last, ['playlist-play-index', '0']);
    expect(player.state.network.wait.phase, NetworkWaitPhase.waiting);
  });

  test('a live stream that forceSeekable marks seekable opens again '
      'too', () async {
    session.reads['playlist'] = (0, _playlist([7]));
    session.reads['seekable'] = (0, 'yes');
    session.reads['partially-seekable'] = (0, 'yes');
    session.startFile(7);
    session.emit(MpvEventFileLoaded());
    session.emit(MpvEventPropertyDouble('time-pos', 9.6));
    session.emit(MpvEventPropertyDouble('duration', 9.9));
    session.emit(MpvEventPropertyDouble('demuxer-cache-time', 9.9));
    session.emit(MpvEventPropertyInt('network-held', 1));
    await settle();
    timers.fire();
    await settle();
    expect(session.commands.last, ['playlist-play-index', '0']);
  });

  // Entry 7 stopped at 101 s, refused; its open again fails too, and the
  // core drops the position as it opens and as it goes idle.
  Future<void> reopenFails() async {
    session.reads['playlist'] = (0, _playlist([7, 8], current: 7));
    session.startFile(7);
    session.emit(MpvEventFileLoaded());
    session.emit(MpvEventPropertyDouble('time-pos', 100.98));
    session.emit(MpvEventPropertyString('demuxer-read-cause', 'blocked'));
    session.emit(MpvEventPropertyInt('network-held', 1));
    // The output plays out what the decoder had.
    session.emit(MpvEventPropertyDouble('time-pos', 101));
    await settle();
    timers.fire();
    await settle();
    session.endFile(7, reason: 2);
    session.startFile(7);
    session.emit(MpvEventPropertyUnavailable('time-pos'));
    session.endFile(7, reason: _error, error: -13, openCause: 3);
    session.emit(MpvEventPropertyUnavailable('time-pos'));
    session.emit(MpvEventPropertyInt('idle-active', 1));
    await settle();
  }

  test('an open again that fails after the core dropped the position waits '
      'on, and the next one goes on from where the entry stopped', () async {
    await reopenFails();
    expect(player.state.network.wait.phase, NetworkWaitPhase.waiting);
    expect(player.state.network.wait.attempt, 1);
    timers.fire();
    await settle();
    session.commands.clear();
    session.startFile(7);
    await settle();
    expect(session.commands, [
      ['seek', '101.000000', 'absolute'],
    ]);
  });

  test('a relative seek of an entry that waits to open again counts from '
      'where it stopped', () async {
    await reopenFails();
    await player.seek(const Duration(seconds: 30), relative: true);
    await settle();
    session.commands.clear();
    session.startFile(7);
    await settle();
    expect(session.commands, [
      ['seek', '131.000000', 'absolute'],
    ]);
  });

  test('a seek while an attempt still reads the playlist is where the entry '
      'opens', () async {
    session.reads['playlist'] = (0, _playlist([5, 6]));
    await openFails(5, _causeNetwork);
    session.hold();
    timers.fire();
    await settle();
    final seek = player.seek(const Duration(seconds: 90));
    await settle();
    session.release();
    await seek;
    await settle();
    session.commands.clear();
    session.startFile(5);
    await settle();
    expect(session.commands, [
      ['seek', '90.000000', 'absolute'],
    ]);
  });

  test('replace() of the entry that waits to open plays the new one', () async {
    session.reads['playlist'] = (0, _playlist([5, 6]));
    session.reads['playlist-count'] = (0, 2);
    session.reads['playlist-pos'] = (0, '-1');
    await openFails(5, _causeNetwork);
    session.commands.clear();
    await player.replace(0, const Media('http://good/5.flac'));
    expect(session.commands.map((c) => c.first), [
      'loadfile',
      'playlist-play-index',
      'playlist-remove',
    ]);
    expect(session.commands[1], ['playlist-play-index', '1']);
    expect(session.commands[2], ['playlist-remove', '0']);
    session.startFile(9);
    session.emit(MpvEventPropertyNode('playlist', _playlist([9, 6])));
    await settle();
    expect(player.state.network.wait, NetworkWait.none);
    expect(player.state.playback.playWhenReady, isTrue);
  });

  test('replace() of another entry leaves the one that waits', () async {
    session.reads['playlist'] = (0, _playlist([5, 6]));
    session.reads['playlist-count'] = (0, 2);
    session.reads['playlist-pos'] = (0, '-1');
    await openFails(5, _causeNetwork);
    session.commands.clear();
    await player.replace(1, const Media('http://good/6.flac'));
    expect(session.commands.map((c) => c.first), [
      'playlist-remove',
      'loadfile',
    ]);
    expect(player.state.network.wait.phase, NetworkWaitPhase.waiting);
  });

  test('playing comes back after a hold that left the core active, as with '
      'the cache pause off', () async {
    session.reads['seekable'] = (0, 'yes');
    session.reads['core-idle'] = (0, 'no');
    session.startFile(7);
    session.emit(MpvEventFileLoaded());
    session.emit(MpvEventPropertyInt('core-idle', 0));
    session.emit(MpvEventPropertyDouble('time-pos', 100));
    await settle();
    expect(player.state.playback.playing, isTrue);
    session.emit(MpvEventPropertyInt('network-held', 1));
    await settle();
    expect(player.state.playback.playing, isFalse);
    timers.fire();
    await settle();
    session.emit(MpvEventPropertyInt('network-held', 0));
    session.emit(MpvEventPropertyDouble('time-pos', 101));
    await settle();
    expect(player.state.network.wait, NetworkWait.none);
    expect(player.state.playback.playing, isTrue);
  });

  test('a read that goes on ends the wait with the cache far ahead', () async {
    session.startFile(7);
    session.emit(MpvEventFileLoaded());
    session.emit(MpvEventPropertyDouble('time-pos', 10));
    session.emit(MpvEventPropertyDouble('demuxer-cache-time', 1200));
    session.emit(MpvEventPropertyInt('demuxer-read-error', 1));
    await settle();
    timers.fire();
    await settle();
    session.emit(MpvEventPropertyInt('demuxer-read-error', 0));
    session.emit(MpvEventPropertyDouble('demuxer-cache-time', 1201));
    await settle();
    expect(player.state.network.wait, NetworkWait.none);
    expect(timers.live, isEmpty);
  });

  test('previous() from an entry that waits plays the one before', () async {
    session.reads['playlist'] = (0, _playlist([5, 6]));
    session.reads['idle-active'] = (0, 'yes');
    await openFails(6, _causeNetwork);
    await player.next(); // No entry after it: stays.
    await player.previous();
    await settle();
    expect(session.commands.last, ['playlist-play-index', '0']);
    expect(player.state.network.wait, NetworkWait.none);
  });

  test('next() from an entry that waits while paused moves it only', () async {
    session.reads['playlist'] = (0, _playlist([5, 6]));
    session.reads['idle-active'] = (0, 'yes');
    await openFails(5, _causeNetwork);
    await player.pause();
    session.commands.clear();
    await player.next();
    await settle();
    expect(
      session.commands.where((c) => c.first == 'playlist-play-index'),
      isEmpty,
    );
    expect(player.state.network.wait, NetworkWait.none);
    expect(player.state.playback.playlist.index, 1);
  });

  test('turned off while an entry waits after a failed open, the player '
      'stops on it as a kept stop', () async {
    session.reads['playlist'] = (0, _playlist([5, 6]));
    await openFails(5, _causeNetwork);
    await player.setNetworkRecovery(NetworkRecovery.off);
    expect(player.state.playback.playWhenReady, isFalse);
    expect(player.state.network.buffering, isFalse);
    expect(player.state.playback.playlist.index, 0);
  });

  test('a START_FILE of another entry ends the wait', () async {
    session.reads['playlist'] = (0, _playlist([5, 6]));
    await openFails(5, _causeNetwork);
    session.startFile(6);
    await settle();
    expect(player.state.network.wait, NetworkWait.none);
    expect(timers.live, isEmpty);
  });

  test('a content error of the entry that waits ends the wait, and the '
      'intent goes as for any failed load', () async {
    session.reads['playlist'] = (0, _playlist([5]));
    await openFails(5, _causeNetwork);
    timers.fire();
    await settle();
    session.startFile(5);
    session.endFile(
      5,
      reason: _error,
      error: -13,
      lastEntry: true,
      openCause: _causeContent,
    );
    session.emit(MpvEventPropertyInt('idle-active', 0));
    session.emit(MpvEventPropertyInt('idle-active', 1));
    await settle();
    expect(player.state.network.wait, NetworkWait.none);
    expect(errors.whereType<EndFileError>(), hasLength(1));
    expect(player.state.playback.playWhenReady, isFalse);
  });

  test('a user seek of a held entry reads again from the target', () async {
    session.startFile(7);
    session.emit(MpvEventFileLoaded());
    session.emit(MpvEventPropertyDouble('time-pos', 42));
    session.emit(MpvEventPropertyInt('network-held', 1));
    await settle();
    await player.seek(const Duration(seconds: 10));
    expect(player.state.network.wait.attempt, 1);
    // The deadline of the seek's answer, not the 1 s of the first attempt.
    expect(timers.live, [const Duration(seconds: 2)]);
    session.emit(MpvEventPropertyInt('network-held', 0));
    session.emit(MpvEventPropertyDouble('time-pos', 10.5));
    await settle();
    expect(player.state.network.wait, NetworkWait.none);
  });

  test('a seek by percent of a held entry reads again from the target, '
      'as a seek does', () async {
    session.startFile(7);
    session.emit(MpvEventFileLoaded());
    session.emit(MpvEventPropertyDouble('duration', 300));
    session.emit(MpvEventPropertyDouble('time-pos', 120));
    session.emit(MpvEventPropertyInt('network-held', 1));
    await settle();
    await player.seekToPercent(10);
    expect(player.state.network.wait.attempt, 1);
    session.emit(MpvEventPropertyInt('network-held', 0));
    session.emit(MpvEventPropertyDouble('time-pos', 30.5));
    await settle();
    expect(
      player.state.network.wait,
      NetworkWait.none,
      reason: 'past the 30 s of the target, not the 120 of the hold',
    );
  });

  test('a held entry that the server refuses (403) opens again and goes '
      'on from where it stopped', () async {
    session.reads['playlist'] = (0, _playlist([7]));
    session.startFile(7);
    session.emit(MpvEventFileLoaded());
    session.emit(MpvEventPropertyDouble('duration', 300));
    session.emit(MpvEventPropertyDouble('time-pos', 42));
    session.emit(MpvEventPropertyString('demuxer-read-cause', 'blocked'));
    session.emit(MpvEventPropertyInt('network-held', 1));
    await settle();
    expect(player.state.network.wait.cause, NetworkCause.blocked);
    session.commands.clear();
    timers.fire();
    await settle();
    expect(session.commands, [
      ['playlist-play-index', '0'],
    ], reason: 'a new open, not a read of the refused URL');
    session.startFile(7);
    session.emit(MpvEventFileLoaded());
    await settle();
    expect(session.commands.last, [
      'seek',
      '42.000000',
      'absolute',
    ], reason: 'the playback goes on where it stopped');
    session.emit(MpvEventPropertyDouble('time-pos', 42.5));
    await settle();
    expect(player.state.network.wait, NetworkWait.none);
  });

  test('the open again goes on from its point before any sample plays: '
      'the seek goes out as the file starts, not once it loaded', () async {
    session.reads['playlist'] = (0, _playlist([7]));
    session.startFile(7);
    session.emit(MpvEventFileLoaded());
    session.emit(MpvEventPropertyDouble('time-pos', 42));
    session.emit(MpvEventPropertyString('demuxer-read-cause', 'blocked'));
    session.emit(MpvEventPropertyInt('network-held', 1));
    await settle();
    timers.fire();
    await settle();
    session.startFile(7);
    await settle();
    // The core keeps a seek sent while the file opens for the start of its
    // playback (patch seek_while_loading).
    expect(session.commands.last, ['seek', '42.000000', 'absolute']);
  });

  test('a seek while an entry waits to open tries it at once from there, '
      'and asks the core no seek it has no file for', () async {
    session.reads['playlist'] = (0, _playlist([5, 6]));
    await openFails(5, _causeNetwork);
    session.commands.clear();
    await player.seek(const Duration(seconds: 30));
    await settle();
    expect(session.commands, [
      ['playlist-play-index', '0'],
    ]);
    expect(player.state.network.wait.attempt, 1);
    session.startFile(5);
    await settle();
    expect(session.commands.last, ['seek', '30.000000', 'absolute']);
  });

  test('a seek while an entry waits paused to open tries it at once from '
      'there too, the player paused', () async {
    session.reads['playlist'] = (0, _playlist([5, 6]));
    await player.pause();
    await openFails(5, _causeNetwork);
    session.commands.clear();
    await player.seek(const Duration(seconds: 30));
    await settle();
    expect(session.commands, [
      ['playlist-play-index', '0'],
    ]);
    expect(player.state.playback.playWhenReady, isFalse);
  });

  test('a seek before the open again started replaces the point it goes '
      'on from', () async {
    session.reads['playlist'] = (0, _playlist([7]));
    session.startFile(7);
    session.emit(MpvEventFileLoaded());
    session.emit(MpvEventPropertyDouble('time-pos', 42));
    session.emit(MpvEventPropertyString('demuxer-read-cause', 'blocked'));
    session.emit(MpvEventPropertyInt('network-held', 1));
    await settle();
    timers.fire();
    await settle();
    session.commands.clear();
    await player.seek(const Duration(seconds: 10));
    await settle();
    expect(session.commands.where((c) => c.first == 'seek'), isEmpty);
    session.startFile(7);
    session.emit(MpvEventFileLoaded());
    await settle();
    expect(session.commands.where((c) => c.first == 'seek'), [
      ['seek', '10.000000', 'absolute'],
    ]);
  });

  test('the open again of a refused entry that fails tries it again, '
      'and the one that opens goes on from where it stopped', () async {
    session.reads['playlist'] = (0, _playlist([7]));
    session.startFile(7);
    session.emit(MpvEventFileLoaded());
    session.emit(MpvEventPropertyDouble('duration', 300));
    session.emit(MpvEventPropertyDouble('time-pos', 42));
    session.emit(MpvEventPropertyString('demuxer-read-cause', 'blocked'));
    session.emit(MpvEventPropertyInt('network-held', 1));
    await settle();
    timers.fire();
    await settle();
    // Refused at the open too: the entry waits, kept, and its next
    // attempt opens it again.
    await openFails(7, 3);
    expect(player.state.network.wait.phase, NetworkWaitPhase.waiting);
    expect(player.state.network.wait.cause, NetworkCause.blocked);
    session.commands.clear();
    timers.fire();
    await settle();
    expect(session.commands, [
      ['playlist-play-index', '0'],
    ]);
    session.startFile(7);
    session.emit(MpvEventFileLoaded());
    await settle();
    expect(session.commands.last, ['seek', '42.000000', 'absolute']);
  });

  test(
    'a move of the user before the open again opened seeks nothing',
    () async {
      session.reads['playlist'] = (0, _playlist([7, 8]));
      session.startFile(7);
      session.emit(MpvEventFileLoaded());
      session.emit(MpvEventPropertyDouble('time-pos', 42));
      session.emit(MpvEventPropertyString('demuxer-read-cause', 'blocked'));
      session.emit(MpvEventPropertyInt('network-held', 1));
      await settle();
      timers.fire();
      await settle();
      // The user moves to entry 8 before 7 opened again.
      session.startFile(8);
      session.emit(MpvEventFileLoaded());
      await settle();
      expect(session.commands.where((c) => c.first == 'seek'), isEmpty);
      expect(player.state.network.wait, NetworkWait.none);
    },
  );

  test(
    'a read error of the content is no wait: the core ends the entry',
    () async {
      session.startFile(7);
      session.emit(MpvEventFileLoaded());
      session.emit(MpvEventPropertyDouble('time-pos', 42));
      session.emit(MpvEventPropertyString('demuxer-read-cause', 'content'));
      session.emit(MpvEventPropertyInt('demuxer-read-error', 1));
      await settle();
      expect(player.state.network.wait, NetworkWait.none);
      expect(timers.live, isEmpty);
    },
  );

  test('the cause of an error before is not that of the next one', () async {
    session.startFile(7);
    session.emit(MpvEventFileLoaded());
    session.emit(MpvEventPropertyDouble('time-pos', 42));
    session.emit(MpvEventPropertyString('demuxer-read-cause', 'content'));
    session.emit(MpvEventPropertyDouble('demuxer-retry-after', 9));
    session.emit(MpvEventPropertyInt('demuxer-read-error', 1));
    await settle();
    expect(player.state.network.wait, NetworkWait.none);
    // The next entry: mpv tells the two unavailable, then an error of an
    // older libmpv, which tells no cause.
    session.startFile(8);
    session.emit(MpvEventPropertyUnavailable('demuxer-read-cause'));
    session.emit(MpvEventPropertyUnavailable('demuxer-retry-after'));
    session.emit(MpvEventFileLoaded());
    session.emit(MpvEventPropertyDouble('time-pos', 10));
    session.emit(MpvEventPropertyInt('network-held', 1));
    await settle();
    expect(player.state.network.wait.cause, NetworkCause.network);
    expect(timers.live, [const Duration(seconds: 1)]);
  });

  test('the Retry-After of the server delays the attempt', () async {
    session.startFile(7);
    session.emit(MpvEventFileLoaded());
    session.emit(MpvEventPropertyDouble('time-pos', 42));
    session.emit(MpvEventPropertyString('demuxer-read-cause', 'server'));
    session.emit(MpvEventPropertyDouble('demuxer-retry-after', 9));
    session.emit(MpvEventPropertyInt('network-held', 1));
    await settle();
    expect(player.state.network.wait.cause, NetworkCause.server);
    expect(timers.live, [const Duration(seconds: 9)]);
  });

  for (final flag in ['network-held', 'demuxer-read-error']) {
    test('a Retry-After told after $flag delays the attempt too', () async {
      session.startFile(7);
      session.emit(MpvEventFileLoaded());
      session.emit(MpvEventPropertyDouble('time-pos', 42));
      session.emit(MpvEventPropertyInt(flag, 1));
      session.emit(MpvEventPropertyString('demuxer-read-cause', 'server'));
      await settle();
      expect(timers.live, [const Duration(seconds: 1)]);
      session.emit(MpvEventPropertyDouble('demuxer-retry-after', 9));
      await settle();
      // What is left of the 9 s, on the clock of the machine.
      expect(timers.live.single.inMilliseconds, inInclusiveRange(8500, 9000));
      expect(player.state.network.wait.attempt, 0);
      expect(errors, isEmpty);
    });
  }

  test('the Retry-After of an open the server refused delays the attempt, '
      'and not the one of an open after it', () async {
    session.reads['playlist'] = (0, _playlist([5, 6]));
    void refused({int after = 0}) {
      session.startFile(5);
      session.endFile(
        5,
        reason: _error,
        error: -13,
        openCause: _causeServer,
        openRetryAfter: after,
      );
    }

    refused(after: 9);
    await settle();
    expect(player.state.network.wait.cause, NetworkCause.server);
    expect(timers.live, [const Duration(seconds: 9)]);
    timers.fire();
    await settle();
    refused();
    await settle();
    expect(timers.live, [const Duration(seconds: 2)]);
  });

  // The app goes to the background and comes back, through the states
  // the platform passes.
  void backgroundAndBack() {
    final binding = TestWidgetsFlutterBinding.instance;
    for (final state in const [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      binding.handleAppLifecycleStateChanged(state);
    }
  }

  test('the app back in the foreground tries the entry that waits at '
      'once', () async {
    session.reads['playlist'] = (0, _playlist([5]));
    await openFails(5, _causeNetwork);
    expect(player.state.network.wait.phase, NetworkWaitPhase.waiting);
    session.commands.clear();
    backgroundAndBack();
    await settle();
    expect(session.commands, [
      ['playlist-play-index', '0'],
    ], reason: 'the attempt of the open goes out, not at its timer');
  });

  test(
    'the app back in the foreground does not play an entry given up',
    () async {
      await player.setNetworkRecovery(
        const NetworkRecovery(giveUpAfter: Duration.zero),
      );
      session.reads['playlist'] = (0, _playlist([5]));
      await openFails(5, _causeNetwork);
      timers.fire();
      await settle();
      expect(player.state.network.wait.phase, NetworkWaitPhase.givenUp);
      session.commands.clear();
      backgroundAndBack();
      await settle();
      expect(session.commands, isEmpty);
      expect(player.state.playback.playWhenReady, isFalse);
    },
  );

  // Entry 7 plays and the core holds it at 42 s.
  Future<void> heldAt42() async {
    session.startFile(7);
    session.emit(MpvEventFileLoaded());
    session.emit(MpvEventPropertyDouble('time-pos', 42));
    session.emit(MpvEventPropertyInt('network-held', 1));
    session.reads['seekable'] = (0, 'yes');
    await settle();
    expect(player.state.network.wait.phase, NetworkWaitPhase.waiting);
  }

  test('a START_FILE of the entry that waits, which the player did not '
      'ask for, ends the wait: the user started it again', () async {
    await heldAt42();
    // A jump to the same entry: the core opens it anew and it plays.
    session.emit(MpvEventPropertyInt('network-held', 0));
    session.startFile(7);
    session.emit(MpvEventFileLoaded());
    session.emit(MpvEventPropertyDouble('time-pos', 1));
    await settle();
    expect(player.state.network.wait, NetworkWait.none);
    expect(timers.live, isEmpty);
    expect(player.state.network.buffering, isFalse);
  });

  test('clearPlaylist(keepCurrent: true) keeps the wait of the held entry '
      'it keeps', () async {
    session.reads['playlist'] = (0, _playlist([6, 7, 8], current: 7));
    await heldAt42();
    await player.clearPlaylist(keepCurrent: true);
    await settle();
    expect(player.state.network.wait.phase, NetworkWaitPhase.waiting);
    expect(timers.live, isNotEmpty);
    timers.fire();
    await settle();
    expect(session.properties['demuxer-read-retry'], 'yes');
  });

  test('stop(keepPlaylist: true) of an entry that waits after a failed open '
      'keeps it: play() opens it again', () async {
    session.reads['playlist'] = (0, _playlist([5, 6]));
    await openFails(5, _causeNetwork);
    await player.stop(keepPlaylist: true);
    await settle();
    expect(player.state.network.wait, NetworkWait.none);
    session.reads['idle-active'] = (0, 'yes');
    session.commands.clear();
    await player.play();
    await settle();
    expect(session.commands, contains(equals(['playlist-play-index', '0'])));
  });

  test('an error while the player is paused waits for play(): a pause '
      'stops the attempts, also before the first', () async {
    session.reads['playlist'] = (0, _playlist([5, 6]));
    await player.pause();
    await openFails(5, _causeNetwork);
    expect(player.state.network.wait.phase, NetworkWaitPhase.waiting);
    expect(timers.live, isEmpty);
    session.commands.clear();
    await player.play();
    await settle();
    expect(session.commands, contains(equals(['playlist-play-index', '0'])));
  });

  test('an END_FILE of the held entry that no new start follows (the entry '
      'removed) ends the wait', () async {
    await heldAt42();
    session.endFile(7, reason: 2);
    session.emit(MpvEventPropertyInt('idle-active', 1));
    await settle();
    expect(player.state.network.wait, NetworkWait.none);
    expect(timers.live, isEmpty);
  });

  test('a failed attempt carries the media of the entry', () async {
    session.reads['playlist'] = (0, _playlist([5]));
    await openFails(5, _causeNetwork);
    timers.fire();
    await settle();
    await openFails(5, _causeNetwork);
    final error = errors.single as NetworkError;
    expect(error.attempt, 1);
    expect(error.message, 'Attempt 1 failed: the connection failed');
  });

  // Entry 7 plays from 10 s with its cache read to 40 s.
  Future<void> playsWithCache() async {
    session.startFile(7);
    session.emit(MpvEventFileLoaded());
    session.emit(MpvEventPropertyDouble('time-pos', 10));
    session.emit(MpvEventPropertyDouble('demuxer-cache-time', 40));
    await settle();
  }

  test('a read again that the core answers ends the wait once the '
      'playback passes the end of the cache', () async {
    await playsWithCache();
    session.emit(MpvEventPropertyInt('demuxer-read-error', 1));
    await settle();
    timers.fire();
    await settle();
    session.emit(MpvEventPropertyInt('demuxer-read-error', 0));
    await settle();
    expect(
      player.state.network.wait.nextRetryAt,
      isNull,
      reason: 'answered: no attempt due',
    );
    // Still in the cache it had: the wait goes on.
    session.emit(MpvEventPropertyDouble('time-pos', 30));
    await settle();
    expect(player.state.network.wait.phase, NetworkWaitPhase.reading);
    // mpv tells the end of the cache a bit short of what it plays.
    session.emit(MpvEventPropertyDouble('time-pos', 40.2));
    await settle();
    expect(player.state.network.wait.phase, NetworkWaitPhase.reading);
    session.emit(MpvEventPropertyDouble('time-pos', 41));
    await settle();
    expect(player.state.network.wait, NetworkWait.none);
    expect(errors, isEmpty);
  });

  test('a read again with no answer by its deadline is a NetworkError, '
      'and the playback goes on meanwhile', () async {
    await playsWithCache();
    session.emit(MpvEventPropertyInt('demuxer-read-error', 1));
    await settle();
    timers.fire();
    await settle();
    expect(timers.live, [const Duration(seconds: 2)]);
    timers.fire();
    await settle();
    expect(errors.single, isA<NetworkError>());
    expect((errors.single as NetworkError).attempt, 1);
    // While the cache plays, the player is neither buffering nor stopped.
    expect(player.state.network.buffering, isFalse);
    expect(player.state.playback.playWhenReady, isTrue);
  });

  test('a read again the core refuses, as it does once the decoder '
      'reached its end, waits for the hold or the end of the entry', () async {
    session.writeRc = (name, _) => name == 'demuxer-read-retry'
        ? MpvError.mpvErrorPropertyError
        : MpvError.mpvErrorSuccess;
    await playsWithCache();
    session.emit(MpvEventPropertyInt('demuxer-read-error', 1));
    await settle();
    timers.fire();
    await settle();
    expect(session.requests, contains('set demuxer-read-retry'));
    expect(player.state.network.wait.phase, NetworkWaitPhase.reading);
    // The core holds the entry: a seek reads it again.
    session.emit(MpvEventPropertyDouble('time-pos', 40));
    session.emit(MpvEventPropertyInt('network-held', 1));
    session.reads['seekable'] = (0, 'yes');
    await settle();
    expect(player.state.network.wait.phase, NetworkWaitPhase.waiting);
  });

  test('the cache runs dry during a read error: the hold takes over and '
      'reads again in place', () async {
    await playsWithCache();
    session.emit(MpvEventPropertyInt('demuxer-read-error', 1));
    await settle();
    session.emit(MpvEventPropertyDouble('time-pos', 40));
    session.emit(MpvEventPropertyInt('network-held', 1));
    session.reads['seekable'] = (0, 'yes');
    await settle();
    expect(player.state.network.wait.phase, NetworkWaitPhase.waiting);
    expect(player.state.network.buffering, isTrue);
    session.properties.remove('demuxer-read-retry');
    timers.fire();
    await settle();
    expect(session.properties['demuxer-read-retry'], 'yes');
    expect(
      session.commands.where((c) => c.first == 'seek'),
      isEmpty,
      reason: 'a held entry is read again in place',
    );
  });

  test('a park at the end of the entry ends the wait', () async {
    await playsWithCache();
    session.emit(MpvEventPropertyInt('demuxer-read-error', 1));
    await settle();
    session.emit(
      MpvEventEndOfContent(
        eof: true,
        parked: true,
        lastEntry: true,
        timePos: 40,
        readError: true,
      ),
    );
    await settle();
    expect(player.state.network.wait, NetworkWait.none);
    expect(timers.live, isEmpty);
  });

  test('a cause the core blocked is told as blocked', () async {
    session.reads['playlist'] = (0, _playlist([5]));
    await openFails(5, 3);
    expect(player.state.network.wait.cause, NetworkCause.blocked);
    timers.fire();
    await settle();
    await openFails(5, 3);
    expect(
      (errors.single as NetworkError).message,
      'Attempt 1 failed: the request was refused',
    );
  });

  test('opening other media while an entry waits ends the wait', () async {
    session.reads['playlist'] = (0, _playlist([5]));
    await openFails(5, _causeNetwork);
    await player.open(const Media('http://host/other.flac'));
    await settle();
    expect(player.state.network.wait, NetworkWait.none);
    expect(timers.live, isEmpty);
  });

  test('play() after a pause tries at once and plays on', () async {
    session.reads['playlist'] = (0, _playlist([5]));
    await openFails(5, _causeNetwork);
    await player.pause();
    expect(timers.live, isEmpty);
    expect(player.state.network.wait.nextRetryAt, isNull);
    session.commands.clear();
    await player.play();
    await settle();
    expect(session.properties['pause'], 'no');
    expect(session.commands, [
      ['playlist-play-index', '0'],
    ]);
    expect(player.state.playback.playWhenReady, isTrue);
  });

  test('the streams tell the wait and the setting, each change once', () async {
    final waits = <NetworkWaitPhase>[];
    final settings = <NetworkRecovery>[];
    final s1 = player.stream.networkWait.listen((w) => waits.add(w.phase));
    final s2 = player.stream.networkRecovery.listen(settings.add);
    addTearDown(s1.cancel);
    addTearDown(s2.cancel);
    session.reads['playlist'] = (0, _playlist([5]));
    await openFails(5, _causeNetwork);
    timers.fire();
    await settle();
    await player.setNetworkRecovery(const NetworkRecovery());
    await player.setNetworkRecovery(NetworkRecovery.off);
    await settle();
    // The current value first, as every stream of the player.
    expect(waits, [
      NetworkWaitPhase.none,
      NetworkWaitPhase.waiting,
      NetworkWaitPhase.waiting,
      NetworkWaitPhase.none,
    ]);
    // The same setting again is no change.
    expect(settings, [const NetworkRecovery(), NetworkRecovery.off]);
  });

  test('turned on again, the core holds again', () async {
    await player.setNetworkRecovery(NetworkRecovery.off);
    await player.setNetworkRecovery(
      const NetworkRecovery(giveUpAfter: Duration(seconds: 30)),
    );
    expect(session.properties['network-hold'], 'yes');
    expect(
      player.state.settings.networkRecovery.giveUpAfter,
      const Duration(seconds: 30),
    );
  });

  test('a held entry when the recovery is off is left to the core', () async {
    await player.setNetworkRecovery(NetworkRecovery.off);
    session.startFile(7);
    session.emit(MpvEventFileLoaded());
    session.emit(MpvEventPropertyInt('network-held', 1));
    await settle();
    expect(player.state.network.wait, NetworkWait.none);
    expect(timers.live, isEmpty);
  });

  test('given up, retry() opens the entry and plays it again: the pause '
      'was the give-up\'s', () async {
    await player.setNetworkRecovery(
      const NetworkRecovery(giveUpAfter: Duration.zero),
    );
    session.reads['playlist'] = (0, _playlist([5]));
    await openFails(5, _causeNetwork);
    timers.fire();
    await settle();
    expect(player.state.network.wait.phase, NetworkWaitPhase.givenUp);
    expect(session.properties['pause'], 'yes');
    // A budget of zero would give up again at once.
    await player.setNetworkRecovery(const NetworkRecovery());
    await player.retry();
    await settle();
    expect(session.commands.last, ['playlist-play-index', '0']);
    expect(session.properties['pause'], 'no');
    expect(player.state.playback.playWhenReady, isTrue);
    session.startFile(5);
    session.emit(MpvEventPropertyInt('idle-active', 0));
    session.emit(MpvEventFileLoaded());
    session.emit(MpvEventPropertyDouble('time-pos', 0.5));
    await settle();
    expect(player.state.network.wait, NetworkWait.none);
    expect(player.state.playback.playWhenReady, isTrue);
  });

  test('given up, a pause() of the user keeps retry() paused', () async {
    await player.setNetworkRecovery(
      const NetworkRecovery(giveUpAfter: Duration.zero),
    );
    session.reads['playlist'] = (0, _playlist([5]));
    await openFails(5, _causeNetwork);
    timers.fire();
    await settle();
    expect(player.state.network.wait.phase, NetworkWaitPhase.givenUp);
    await player.pause();
    await player.setNetworkRecovery(const NetworkRecovery());
    await player.retry();
    await settle();
    expect(session.commands.last, ['playlist-play-index', '0']);
    expect(session.properties['pause'], 'yes');
    expect(player.state.playback.playWhenReady, isFalse);
  });

  test('retry() with no entry that waits sends nothing', () async {
    session.startFile(7);
    session.emit(MpvEventFileLoaded());
    await settle();
    session.commands.clear();
    final written = Map.of(session.properties);
    await player.retry();
    await settle();
    expect(session.commands, isEmpty);
    expect(session.properties, written);
    expect(timers.live, isEmpty);
    expect(player.state.network.wait, NetworkWait.none);
  });

  test('a new budget counts for the wait in course', () async {
    session.reads['playlist'] = (0, _playlist([5]));
    await openFails(5, _causeNetwork);
    expect(player.state.network.wait.phase, NetworkWaitPhase.waiting);
    // Past a budget of zero: the next attempt gives up instead.
    await player.setNetworkRecovery(
      const NetworkRecovery(giveUpAfter: Duration.zero),
    );
    expect(player.state.network.wait.phase, NetworkWaitPhase.waiting);
    session.commands.clear();
    timers.fire();
    await settle();
    expect(player.state.network.wait.phase, NetworkWaitPhase.givenUp);
    expect(session.commands, isEmpty, reason: 'no attempt');
    expect(
      errors.single,
      isA<NetworkError>()
          .having((e) => e.givenUp, 'givenUp', isTrue)
          .having((e) => e.attempt, 'attempt', 0),
    );
  });

  test('dispose with an attempt scheduled cancels it', () async {
    session.reads['playlist'] = (0, _playlist([5]));
    await openFails(5, _causeNetwork);
    expect(timers.live, hasLength(1));
    await player.dispose();
    expect(timers.live, isEmpty);
    // A second dispose in tearDown is a no-op.
  });

  /// An app that can give a fresh URL: a source that is gone opens again
  /// first.
  Future<void> resolves() => player.setSourceResolver((r) => null);

  // Entry 7 of a playlist with entry 8 after it, held at 42 s.
  Future<void> heldWith({String cause = 'network'}) async {
    session.reads['seekable'] = (0, 'yes');
    session.reads['playlist'] = (0, _playlist([7, 8], current: 7));
    session.startFile(7);
    session.emit(MpvEventFileLoaded());
    session.emit(MpvEventPropertyDouble('duration', 300));
    session.emit(MpvEventPropertyDouble('time-pos', 42));
    session.emit(MpvEventPropertyString('demuxer-read-cause', cause));
    session.emit(MpvEventPropertyInt('network-held', 1));
    await settle();
  }

  group('a load that fails leaves the entry that waits its attempts', () {
    test('openPlaylistFile() that mpv refuses, the entry held', () async {
      await heldWith();
      session.commandReply = (a) => a.first == 'loadlist'
          ? (MpvError.mpvErrorCommand, null)
          : (MpvError.mpvErrorSuccess, null);
      await expectLater(
        player.openPlaylistFile(const Media('http://host/x.m3u'), play: true),
        throwsA(anything),
      );
      await settle();
      expect(player.state.network.wait.phase, NetworkWaitPhase.waiting);
      expect(timers.live, isNotEmpty);
    });

    test('open() of an asset that is not there, the entry held', () async {
      await heldWith();
      await expectLater(
        player.open(const Media('asset://missing.flac'), play: true),
        throwsA(anything),
      );
      await settle();
      expect(player.state.network.wait.phase, NetworkWaitPhase.waiting);
      expect(timers.live, isNotEmpty);
    });

    test('the budget that ends during an open() whose loadfile fails: given '
        'up, and paused as it says', () async {
      await player.setNetworkRecovery(
        const NetworkRecovery(giveUpAfter: Duration.zero),
      );
      await heldWith();
      session.commandReply = (a) => a.first == 'loadfile'
          ? (MpvError.mpvErrorCommand, null)
          : (MpvError.mpvErrorSuccess, null);
      session.hold();
      final opened = expectLater(
        player.open(const Media('/tmp/next.wav'), play: true),
        throwsA(anything),
      );
      await settle();
      timers.fire();
      await settle();
      session.release();
      await opened;
      await settle();
      expect(player.state.network.wait.phase, NetworkWaitPhase.givenUp);
      expect(player.state.playback.playWhenReady, isFalse);
      expect(session.properties['pause'], 'yes');
      // retry() plays again what the give-up paused.
      await player.setNetworkRecovery(const NetworkRecovery());
      await player.retry();
      await settle();
      expect(player.state.playback.playWhenReady, isTrue);
    });

    test('open() of an asset that is not there, the entry waiting to '
        'open', () async {
      session.reads['playlist'] = (0, _playlist([5, 6]));
      session.reads['idle-active'] = (0, 'yes');
      await openFails(5, _causeNetwork);
      await expectLater(
        player.open(const Media('asset://missing.flac'), play: true),
        throwsA(anything),
      );
      await settle();
      expect(player.state.network.wait.phase, NetworkWaitPhase.waiting);
      expect(timers.live, isNotEmpty);
      expect(player.state.playback.playWhenReady, isTrue);
    });
  });

  test('clearPlaylist(keepCurrent: true) keeps the entry that waits to '
      'open, and removes the others', () async {
    session.reads['playlist'] = (0, _playlist([4, 5, 6]));
    await openFails(5, _causeNetwork);
    session.commands.clear();
    await player.clearPlaylist(keepCurrent: true);
    await settle();
    expect(session.commands, [
      ['playlist-remove', '2'],
      ['playlist-remove', '0'],
    ]);
    expect(player.state.network.wait.phase, NetworkWaitPhase.waiting);
    expect(timers.live, isNotEmpty);
  });

  test('a seek while an entry opens is kept when that open fails: the '
      'next one goes on from there', () async {
    session.reads['playlist'] = (0, _playlist([5, 6]));
    session.startFile(5);
    await settle();
    await player.seek(const Duration(seconds: 90));
    session.endFile(5, reason: _error, error: -13, openCause: _causeNetwork);
    session.emit(MpvEventPropertyInt('idle-active', 1));
    await settle();
    timers.fire();
    await settle();
    session.commands.clear();
    session.startFile(5);
    await settle();
    expect(session.commands, [
      ['seek', '90.000000', 'absolute'],
    ]);
  });

  test('a seek right after an entry that waited opened only seeks', () async {
    session.reads['playlist'] = (0, _playlist([5]));
    await openFails(5, _causeNetwork);
    timers.fire();
    await settle();
    session.startFile(5);
    session.emit(MpvEventFileLoaded());
    await settle();
    session.commands.clear();
    await player.seek(const Duration(seconds: 30));
    await settle();
    expect(session.commands, [
      ['seek', '30.000000', 'absolute'],
    ]);
  });

  test('a refused stream that cannot seek ends its wait once it plays '
      'again, from its start', () async {
    await heldWith(cause: 'blocked');
    session.reads['seekable'] = (0, 'no');
    timers.fire();
    await settle();
    session.endFile(7, reason: 2);
    session.startFile(7);
    session.emit(MpvEventFileLoaded());
    await settle();
    for (var n = 1; n < 4; n++) {
      session.emit(MpvEventPropertyDouble('time-pos', n.toDouble()));
      await settle();
    }
    expect(player.state.network.wait, NetworkWait.none);
  });

  test('a held live HLS asks for its segment again before it opens '
      'again', () async {
    await heldWith();
    session.reads['seekable'] = (0, 'no');
    session.reads['file-format'] = (0, 'hls');
    session.commands.clear();
    timers.fire();
    await settle();
    expect(session.properties['demuxer-read-retry'], 'yes');
    expect(session.commands, isEmpty, reason: 'not opened again');
  });

  test('an attempt that comes while the core still waits for the one '
      'before does not seek', () async {
    await heldWith();
    session.writeRc = (name, _) => name == 'demuxer-read-retry'
        ? MpvError.mpvErrorPropertyError
        : MpvError.mpvErrorSuccess;
    session.reads['demuxer-read-retry'] = (0, 'yes');
    session.commands.clear();
    timers.fire();
    await settle();
    expect(session.requests, contains('set demuxer-read-retry'));
    expect(session.commands, isEmpty);
  });

  test('back in the foreground while paused, no attempt goes out', () async {
    session.reads['playlist'] = (0, _playlist([5, 6]));
    await openFails(5, _causeNetwork);
    await player.pause();
    session.commands.clear();
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(state);
    }
    await settle();
    expect(session.commands, isEmpty);
  });

  test('back in the foreground before the Retry-After of the server, no '
      'attempt goes out', () async {
    session.reads['playlist'] = (0, _playlist([5, 6]));
    session.startFile(5);
    session.endFile(
      5,
      reason: _error,
      error: -13,
      openCause: _causeServer,
      openRetryAfter: 60,
    );
    session.emit(MpvEventPropertyInt('idle-active', 1));
    await settle();
    session.commands.clear();
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(state);
    }
    await settle();
    expect(session.commands, isEmpty);
  });

  test('given up by the failure of an open, the player is paused and not '
      'buffering', () async {
    session.reads['playlist'] = (0, _playlist([5]));
    await openFails(5, _causeNetwork);
    timers.fire();
    await settle();
    await player.setNetworkRecovery(
      const NetworkRecovery(giveUpAfter: Duration.zero),
    );
    await openFails(5, _causeNetwork);
    expect(player.state.network.wait.phase, NetworkWaitPhase.givenUp);
    expect(player.state.network.buffering, isFalse);
    expect(player.state.playbackState, MpvPlaybackState.paused);
  });

  group('the cache runs out while the read is tried again', () {
    // The core answers at the start of an attempt, and holds the entry only
    // once the attempt failed: up to the network timeout later.
    Future<void> dry() async {
      await playsWithCache();
      session.emit(MpvEventPropertyInt('demuxer-read-error', 1));
      await settle();
      timers.fire();
      await settle();
      session.emit(MpvEventPropertyInt('demuxer-read-error', 0));
      session.emit(MpvEventPropertyDouble('time-pos', 40));
      session.emit(MpvEventPropertyInt('paused-for-cache', 1));
      await settle();
    }

    test('the entry waits, and reads again once the cache is back', () async {
      await dry();
      expect(player.state.network.wait.phase, NetworkWaitPhase.waiting);
      session.emit(MpvEventPropertyInt('paused-for-cache', 0));
      await settle();
      expect(player.state.network.wait.phase, NetworkWaitPhase.reading);
      session.emit(MpvEventPropertyDouble('demuxer-cache-time', 60));
      await settle();
      expect(player.state.network.wait, NetworkWait.none);
    });

    test('dry already when the read stops, the entry waits too', () async {
      await playsWithCache();
      session.emit(MpvEventPropertyInt('paused-for-cache', 1));
      session.emit(MpvEventPropertyInt('demuxer-read-error', 1));
      await settle();
      expect(player.state.network.wait.phase, NetworkWaitPhase.waiting);
    });
  });

  group('an entry its server refuses', () {
    Future<void> refused(int id, {int attempts = 3}) async {
      await openFails(id, _causeBlocked);
      for (var n = 0; n < attempts; n++) {
        timers.fire();
        await settle();
        await openFails(id, _causeBlocked);
      }
    }

    void queue(List<int> ids) {
      session.reads['playlist'] = (0, _playlist(ids));
      session.emit(MpvEventPropertyNode('playlist', _playlist(ids)));
    }

    test('gets three attempts, then the next one plays', () async {
      queue([5, 6, 7]);
      await refused(5, attempts: 2);
      expect(player.state.network.wait.phase, NetworkWaitPhase.waiting);
      expect(errors.whereType<EndFileError>(), isEmpty);
      timers.fire();
      await settle();
      session.commands.clear();
      await openFails(5, _causeBlocked);
      expect(session.commands, [
        ['playlist-play-index', '1'],
      ]);
      expect(player.state.network.wait, NetworkWait.none);
      expect(player.state.playback.playWhenReady, isTrue);
      expect(errors.last, isA<EndFileError>());
    });

    test('refused too, the next one waits: a server down does not run '
        'through the playlist', () async {
      queue([5, 6, 7]);
      await refused(5);
      session.commands.clear();
      await refused(6);
      expect(player.state.network.wait.phase, NetworkWaitPhase.waiting);
      expect(session.commands, everyElement(['playlist-play-index', '1']));
      // One that plays in between gives the next one its turn again.
      session.startFile(6);
      session.emit(MpvEventFileLoaded());
      session.emit(MpvEventPropertyDouble('time-pos', 3));
      await settle();
      session.commands.clear();
      await refused(6);
      expect(session.commands.last, ['playlist-play-index', '2']);
    });

    test('waits when none comes after it', () async {
      queue([4, 5]);
      await refused(5, attempts: 6);
      expect(player.state.network.wait.phase, NetworkWaitPhase.waiting);
      expect(errors.whereType<EndFileError>(), isEmpty);
    });

    test('waits when it is the network that fails', () async {
      queue([5, 6]);
      await openFails(5, _causeNetwork);
      for (var n = 0; n < 6; n++) {
        timers.fire();
        await settle();
        await openFails(5, _causeNetwork);
      }
      expect(player.state.network.wait.phase, NetworkWaitPhase.waiting);
    });
  });

  group('a source resolver that gives no URL', () {
    Future<void> resolves(SourceResolver resolver, {Duration? timeout}) async {
      session.reads['stream-open-filename'] = (0, 'resolve://5');
      await player.setSourceResolver(
        resolver,
        timeout: timeout ?? const Duration(seconds: 15),
      );
      session.startFile(5);
      session.emit(MpvEventHookFired(1, 'on_load'));
      await settle();
    }

    int at(String request) => session.requests.lastIndexOf(request);

    test('for the network: the core is told before the load goes on, and '
        'the entry waits', () async {
      session.reads['playlist'] = (0, _playlist([5, 6]));
      await resolves((_) => throw TimeoutException('no answer'));
      expect(session.properties['network-unresolved'], 'yes');
      expect(at('set network-unresolved'), lessThan(at('continue 1')));
      session.endFile(5, reason: _error, error: -13, openCause: _causeNetwork);
      session.emit(MpvEventPropertyInt('idle-active', 1));
      await settle();
      expect(player.state.network.wait.cause, NetworkCause.network);
    });

    test('for another reason: the entry is refused', () async {
      session.reads['playlist'] = (0, _playlist([5, 6]));
      await resolves((_) => throw StateError('no such track'));
      session.endFile(5, reason: _error, error: -13, openCause: _causeNetwork);
      session.emit(MpvEventPropertyInt('idle-active', 1));
      await settle();
      expect(player.state.network.wait.cause, NetworkCause.server);
    });

    test('by its deadline: the core is told too', () async {
      final never = Completer<String?>();
      addTearDown(() => never.complete(null));
      await resolves((_) => never.future, timeout: Duration.zero);
      await settle();
      expect(session.properties['network-unresolved'], 'yes');
      expect(at('set network-unresolved'), lessThan(at('continue 1')));
    });

    test('and gives one after the open failed: the core is told no', () async {
      var asked = 0;
      await resolves(
        (_) => asked++ == 0
            ? throw TimeoutException('no answer')
            : 'http://host/5.flac',
      );
      session.emit(MpvEventHookFired(2, 'on_load_fail'));
      await settle();
      expect(session.properties['network-unresolved'], 'no');
      expect(session.properties['stream-open-filename'], 'http://host/5.flac');
      expect(at('set network-unresolved'), lessThan(at('continue 2')));
    });
  });

  group('the URL of an entry that opens again', () {
    final asked = <(bool, String)>[];

    setUp(() async {
      asked.clear();
      session.reads['stream-open-filename'] = (0, 'track://7');
      await player.setSourceResolver((r) {
        asked.add((r.isRetry, r.uri));
        return 'http://host/${asked.length}.flac';
      });
    });

    Future<void> hook(String name, int id) async {
      session.emit(MpvEventHookFired(id, name));
      await settle();
    }

    test('refused (403), it is asked for once, as a retry', () async {
      await heldWith(cause: 'blocked');
      timers.fire();
      await settle();
      session.startFile(7);
      await hook('on_load', 1);
      expect(asked, [(true, 'track://7')]);
      expect(session.properties['stream-open-filename'], 'http://host/1.flac');
      await hook('on_load_fail', 2);
      expect(asked, hasLength(1));
      expect(session.continued, [1, 2]);
    });

    test('its source gone, it is asked for once, as a retry', () async {
      await heldWith(cause: 'gone');
      session.startFile(7);
      await hook('on_load', 1);
      await hook('on_load_fail', 2);
      expect(asked, [(true, 'track://7')]);
    });

    test('after an error of the network it is asked for as before', () async {
      session.reads['playlist'] = (0, _playlist([7, 8]));
      await openFails(7, _causeNetwork);
      timers.fire();
      await settle();
      session.startFile(7);
      await hook('on_load', 1);
      await hook('on_load_fail', 2);
      expect(asked.map((a) => a.$1), [false, true]);
    });

    test('the prefetch, another entry and one the user starts again are no '
        'retry', () async {
      await heldWith(cause: 'gone');
      session.reads['prefetch-open-filename'] = (0, 'track://8');
      session.reads['prefetch-playlist-entry-id'] = (0, 8);
      await hook('on_prefetch', 1);
      session.reads['stream-open-filename'] = (0, 'track://9');
      session.startFile(9);
      await hook('on_load', 2);
      session.startFile(7);
      await hook('on_load', 3);
      expect(asked, hasLength(3));
      expect(asked.map((a) => a.$1), everyElement(isFalse));
    });
  });

  group('a source that is gone', () {
    for (final cause in ['gone', 'blocked']) {
      test('$cause found by an attempt, with the hold as it was, opens again '
          'at once', () async {
        await resolves();
        await heldWith();
        timers.fire();
        await settle();
        session.commands.clear();
        session.emit(MpvEventPropertyString('demuxer-read-cause', cause));
        await settle();
        expect(session.commands, [
          ['playlist-play-index', '0'],
        ]);
      });
    }

    test('in the cache, then lost to the network: the attempts go '
        'on', () async {
      await resolves();
      await playsWithCache();
      session.emit(MpvEventPropertyString('demuxer-read-cause', 'gone'));
      session.emit(MpvEventPropertyInt('demuxer-read-error', 1));
      await settle();
      expect(timers.live, isEmpty);
      session.emit(MpvEventPropertyString('demuxer-read-cause', 'network'));
      session.emit(MpvEventPropertyInt('network-held', 1));
      await settle();
      expect(timers.live, isNotEmpty);
    });

    void queue(List<int> ids) {
      session.reads['playlist'] = (0, _playlist(ids));
      session.emit(MpvEventPropertyNode('playlist', _playlist(ids)));
    }

    // Held at 42 s, in the playlist [ids].
    Future<void> gone({List<int> ids = const [7]}) async {
      queue(ids);
      session.startFile(7);
      session.emit(MpvEventFileLoaded());
      session.emit(MpvEventPropertyDouble('time-pos', 42));
      session.emit(MpvEventPropertyString('demuxer-read-cause', 'gone'));
      session.emit(MpvEventPropertyInt('network-held', 1));
      await settle();
    }

    // The attempt opened the entry again, and its reading stops there too.
    Future<void> opensAndStops() async {
      session.emit(MpvEventPropertyInt('network-held', 0));
      session.endFile(7, reason: 2);
      session.startFile(7);
      session.emit(MpvEventFileLoaded());
      session.emit(MpvEventPropertyInt('network-held', 1));
      await settle();
    }

    // The core reads the segment after the one left out, refused too.
    Future<void> refusesTheNext() async {
      session.emit(MpvEventPropertyInt('network-held', 0));
      await settle();
      session.emit(MpvEventPropertyInt('network-held', 1));
      await settle();
    }

    // So are all the others a source may lack in a row, and the one after.
    Future<void> runsOut() async {
      for (var n = 0; n < RecoveryMachine.holes; n++) {
        await refusesTheNext();
      }
    }

    // A plain file: the core has no segment to leave out.
    void noSegments() =>
        session.writeRc = (name, _) => name == 'demuxer-read-skip'
        ? MpvError.mpvErrorPropertyError
        : MpvError.mpvErrorSuccess;

    int skips() =>
        session.requests.where((r) => r == 'set demuxer-read-skip').length;

    List<List<String>> opens() => [
      for (final c in session.commands)
        if (c.first == 'playlist-play-index') c,
    ];

    test('opens again at once where it stopped, as a blocked one', () async {
      await resolves();
      await gone();
      expect(opens(), [
        ['playlist-play-index', '0'],
      ]);
      expect(player.state.network.wait.cause, NetworkCause.blocked);
      expect(player.state.playback.playWhenReady, isTrue);
      session.startFile(7);
      await settle();
      expect(session.commands.last, ['seek', '42.000000', 'absolute']);
      expect(session.requests, isNot(contains('set demuxer-read-retry')));
    });

    test('while the cache plays nothing is asked, and a hold told by no '
        'change is found', () async {
      await resolves();
      queue([7]);
      await playsWithCache();
      session.emit(MpvEventPropertyString('demuxer-read-cause', 'gone'));
      session.emit(MpvEventPropertyInt('demuxer-read-error', 1));
      await settle();
      expect(player.state.network.wait.phase, NetworkWaitPhase.reading);
      expect(timers.live, isEmpty);
      expect(opens(), isEmpty);
      expect(session.requests, isNot(contains('set demuxer-read-retry')));

      session.reads['network-held'] = (0, 'yes');
      session.emit(MpvEventPropertyInt('demuxer-read-error', 0));
      session.emit(MpvEventPropertyInt('demuxer-read-error', 1));
      await settle();
      expect(opens(), hasLength(1));
    });

    for (final cause in ['network', 'server']) {
      test('learnt by an entry held for the $cause, the hold told by no '
          'change: it opens again at once', () async {
        await resolves();
        await heldWith(cause: cause);
        timers.fire();
        await settle();
        expect(session.properties['demuxer-read-retry'], 'yes');
        expect(opens(), isEmpty);
        session.emit(MpvEventPropertyString('demuxer-read-cause', 'gone'));
        await settle();
        expect(opens(), [
          ['playlist-play-index', '0'],
        ]);
        expect(player.state.network.wait.cause, NetworkCause.blocked);
        expect(timers.live, isEmpty);
      });
    }

    test('learnt while the cache plays, by a read tried again: nothing more '
        'is asked', () async {
      await resolves();
      await playsWithCache();
      session.emit(MpvEventPropertyInt('demuxer-read-error', 1));
      await settle();
      timers.fire();
      await settle();
      session.emit(MpvEventPropertyString('demuxer-read-cause', 'gone'));
      await settle();
      expect(player.state.network.wait.phase, NetworkWaitPhase.reading);
      expect(timers.live, isEmpty);
    });

    test('stops there again: one segment is left out, and it plays on with '
        'no error', () async {
      await resolves();
      await gone();
      await opensAndStops();
      expect(skips(), 1);
      expect(session.properties['demuxer-read-skip'], 'yes');
      session.emit(MpvEventPropertyInt('network-held', 0));
      session.emit(MpvEventPropertyDouble('time-pos', 48));
      await settle();
      expect(player.state.network.wait, NetworkWait.none);
      expect(errors, isEmpty);
    });

    test(
      'the next one refused, told before its cause, is one refusal',
      () async {
        await resolves();
        await gone();
        await opensAndStops();
        for (var n = 1; n < RecoveryMachine.holes; n++) {
          await refusesTheNext();
        }
        expect(errors, isEmpty);
        session.emit(MpvEventPropertyInt('network-held', 0));
        session.emit(MpvEventPropertyUnavailable('demuxer-read-cause'));
        await settle();
        session.emit(MpvEventPropertyInt('demuxer-read-error', 1));
        await settle();
        session.emit(MpvEventPropertyString('demuxer-read-cause', 'gone'));
        session.emit(MpvEventPropertyInt('network-held', 1));
        await settle();
        expect(errors, [
          isA<NetworkError>()
              .having((e) => e.cause, 'cause', NetworkCause.blocked)
              .having((e) => e.attempt, 'attempt', 1),
        ]);
      },
    );

    test('a skip that no hold answers is a refusal', () async {
      await resolves();
      await gone();
      await opensAndStops();
      timers.fire();
      await settle();
      expect(errors, [isA<NetworkError>()]);
      timers.fire();
      await settle();
      expect(opens(), hasLength(2));
    });

    test('three fresh sources that fail: the entry ends with an error and '
        'the next one plays', () async {
      await player.setSourceResolver((r) => null);
      final ends = <MpvFileEndedEvent>[];
      final sub = player.stream.endFile.listen(ends.add);
      addTearDown(sub.cancel);
      await gone(ids: [7, 8, 9]);
      for (var n = 1; n <= 3; n++) {
        await opensAndStops();
        // The first one shows how much is missing there, and the last one has
        // to get past it.
        final more = switch (n) {
          1 => RecoveryMachine.holes,
          3 => RecoveryMachine.gap,
          _ => 1,
        };
        for (var i = 0; i < more; i++) {
          await refusesTheNext();
        }
        expect(errors.whereType<NetworkError>(), hasLength(n));
        if (n == 3) break;
        expect(opens(), everyElement(['playlist-play-index', '0']));
        timers.fire();
        await settle();
      }
      expect(skips(), RecoveryMachine.holes + 1 + RecoveryMachine.gap);
      expect(opens().last, ['playlist-play-index', '1']);
      expect(errors.whereType<EndFileError>(), isEmpty);
      ends.clear();
      session.endFile(7, reason: 2);
      session.startFile(8);
      await settle();
      expect(ends.single.reason, MpvEndFileReason.error);
      expect(
        errors.last,
        isA<EndFileError>().having((e) => e.isLoadingError, 'loading', isTrue),
      );
      expect(player.state.network.wait, NetworkWait.none);
      expect(player.state.playback.playWhenReady, isTrue);

      // Refused before anything played: a dead server does not run through
      // the playlist.
      await openFails(8, _causeBlocked);
      for (var n = 0; n < 4; n++) {
        timers.fire();
        await settle();
        await openFails(8, _causeBlocked);
      }
      expect(opens(), isNot(contains(['playlist-play-index', '2'])));
    });

    for (final (loop, next) in [
      (Loop.off, null),
      (Loop.playlist, '0'),
      (Loop.file, '1'),
    ]) {
      test(
        'the last entry, with ${loop.name}, '
        '${next == null ? 'stops at its end with an error' : 'goes round'}',
        () async {
          noSegments();
          await player.setLoop(loop);
          await gone(ids: [6, 7]);
          await opensAndStops();
          if (next == null) {
            // The core ends it itself, and holds again from there.
            expect(session.properties['network-hold'], 'no');
            expect(errors, [isA<NetworkError>()]);
            session.emit(
              MpvEventEndOfContent(
                eof: true,
                parked: true,
                lastEntry: true,
                timePos: 48,
                readError: true,
              ),
            );
            await settle();
            expect(session.properties['network-hold'], 'yes');
            expect(player.state.playback.completed, isTrue);
            expect(player.state.playback.playWhenReady, isFalse);
          } else {
            expect(session.commands.last, ['playlist-play-index', next]);
            session.endFile(7, reason: 2);
          }
          await settle();
          expect(errors, [isA<NetworkError>(), isA<EndFileError>()]);
          expect(player.state.network.wait, NetworkWait.none);
          expect(timers.live, isEmpty);
        },
      );
    }

    test('a plain file refused again ends with an error at once', () async {
      noSegments();
      await gone(ids: [7, 8]);
      await opensAndStops();
      expect(opens().last, ['playlist-play-index', '1']);
      expect(session.requests, isNot(contains('get file-format')));
      session.endFile(7, reason: 2);
      await settle();
      expect(errors, [
        isA<NetworkError>().having((e) => e.attempt, 'attempt', 1),
        isA<EndFileError>(),
      ]);
    });

    test('without a resolver a segment missing alone is left out with no '
        'open, and counts', () async {
      final ends = <MpvFileEndedEvent>[];
      final sub = player.stream.endFile.listen(ends.add);
      addTearDown(sub.cancel);
      await gone(ids: [7, 8]);
      expect(skips(), 1);
      session.emit(MpvEventPropertyInt('network-held', 0));
      session.emit(MpvEventPropertyDouble('time-pos', 48));
      await settle();
      expect(player.state.network.wait, NetworkWait.none);
      expect(opens(), isEmpty);
      expect(errors, isEmpty);
      session.endFile(7, reason: 0, skippedSegments: 1);
      await settle();
      expect(ends.single.skippedSegments, 1);
    });

    test('without a resolver more than five refused in a row open it again '
        'at the first, and count no more', () async {
      final ends = <MpvFileEndedEvent>[];
      final sub = player.stream.endFile.listen(ends.add);
      addTearDown(sub.cancel);
      await gone(ids: [7, 8]);
      await runsOut();
      expect(skips(), RecoveryMachine.holes);
      expect(opens(), [
        ['playlist-play-index', '0'],
      ]);
      session.endFile(7, reason: 2, skippedSegments: RecoveryMachine.holes);
      session.startFile(7);
      await settle();
      expect(session.commands.last, ['seek', '42.000000', 'absolute']);
      session.emit(MpvEventFileLoaded());
      session.emit(MpvEventPropertyInt('network-held', 0));
      session.emit(MpvEventPlaybackRestart(timePos: 42));
      session.emit(MpvEventPropertyDouble('time-pos', 48));
      await settle();
      expect(player.state.network.wait, NetworkWait.none);
      session.endFile(7, reason: 0);
      await settle();
      expect(ends.last.skippedSegments, 0);
      expect(errors, isEmpty);
    });

    test('the rest of a track missing opens it again at the first '
        'segment that is, once the core has no more to leave out', () async {
      final ends = <MpvFileEndedEvent>[];
      final sub = player.stream.endFile.listen(ends.add);
      addTearDown(sub.cancel);
      await gone(ids: [7, 8]);
      await refusesTheNext();
      expect(opens(), isEmpty);
      noSegments();
      session.reads['demuxer-read-retry'] = (0, 'no');
      await refusesTheNext();
      expect(opens(), [
        ['playlist-play-index', '0'],
      ]);
      expect(errors, isEmpty);
      session.endFile(7, reason: 2, skippedSegments: 2);
      session.startFile(7);
      session.emit(MpvEventFileLoaded());
      session.emit(MpvEventPropertyInt('network-held', 0));
      session.emit(MpvEventPlaybackRestart(timePos: 42));
      session.emit(MpvEventPropertyDouble('time-pos', 48));
      session.endFile(7, reason: _eof);
      await settle();
      expect(ends.last.skippedSegments, 0);
    });

    test('the start missing at each open counts once, and a hole left out '
        'after it too', () async {
      await resolves();
      final ends = <MpvFileEndedEvent>[];
      final sub = player.stream.endFile.listen(ends.add);
      addTearDown(sub.cancel);
      await gone(ids: [7, 8]);
      session.reads['demuxer-skipped-segments'] = (0, '1');
      // Each open plays on past where the one before it stopped.
      for (final (skipped, to) in [(1, 48.0), (1, 54.0), (2, 60.0)]) {
        session.emit(MpvEventPropertyInt('network-held', 0));
        session.endFile(7, reason: 2, skippedSegments: skipped);
        session.startFile(7);
        session.emit(MpvEventFileLoaded());
        await settle();
        session.emit(MpvEventPlaybackRestart(timePos: to - 6));
        session.emit(MpvEventPropertyDouble('time-pos', to));
        await settle();
        expect(player.state.network.wait, NetworkWait.none);
        if (skipped == 2) break;
        session.emit(MpvEventPropertyInt('network-held', 1));
        await settle();
      }
      session.endFile(7, reason: 0, skippedSegments: 1);
      await settle();
      expect(ends.last.skippedSegments, 2);
    });

    test('the start missing counts once when the new open ends before the '
        'core told what it left out', () async {
      await resolves();
      final ends = <MpvFileEndedEvent>[];
      final sub = player.stream.endFile.listen(ends.add);
      addTearDown(sub.cancel);
      await gone(ids: [7, 8]);
      session.emit(MpvEventPropertyInt('network-held', 0));
      session.endFile(7, reason: 2, skippedSegments: 1);
      session.startFile(7);
      session.emit(MpvEventFileLoaded());
      session.endFile(7, reason: 0, skippedSegments: 1);
      await settle();
      expect(ends.last.skippedSegments, 1);
    });

    test('an open that fails leaves out no segment of the track', () async {
      final ends = <MpvFileEndedEvent>[];
      final sub = player.stream.endFile.listen(ends.add);
      addTearDown(sub.cancel);
      queue([7]);
      session.startFile(7);
      session.endFile(
        7,
        reason: _error,
        error: -13,
        openCause: _causeNetwork,
        skippedSegments: 1,
      );
      session.emit(MpvEventPropertyInt('idle-active', 1));
      await settle();
      timers.fire();
      await settle();
      session.startFile(7);
      session.emit(MpvEventFileLoaded());
      session.endFile(7, reason: 0, skippedSegments: 1);
      await settle();
      expect(ends.last.skippedSegments, 1);
    });

    test('a hold told before its cause is not taken for the network', () async {
      await resolves();
      await gone(ids: [7, 8]);
      session.emit(MpvEventPropertyInt('network-held', 0));
      session.emit(MpvEventPropertyUnavailable('demuxer-read-cause'));
      session.endFile(7, reason: 2);
      session.startFile(7);
      session.emit(MpvEventFileLoaded());
      session.emit(MpvEventPropertyInt('network-held', 1));
      await settle();
      expect(player.state.network.wait.cause, NetworkCause.blocked);
      expect(errors, isEmpty);
      expect(skips(), 0);
      session.emit(MpvEventPropertyString('demuxer-read-cause', 'gone'));
      await settle();
      expect(skips(), 1);
      expect(opens(), hasLength(1));
      expect(errors, isEmpty);
    });

    test('the next one refused with no change told is found, once the core '
        'has its answer', () async {
      session.reads['demuxer-read-retry'] = (0, 'yes');
      // The cause before the question.
      session.reads['demuxer-read-cause'] = (0, 'gone');
      await gone(ids: [7, 8]);
      expect(skips(), 1);
      expect(opens(), isEmpty);
      session.reads['demuxer-read-retry'] = (0, 'no');
      await waitUntil(() => opens().isNotEmpty);
      expect(opens(), [
        ['playlist-play-index', '0'],
      ]);
      expect(errors, isEmpty);
    });

    test('a stop() while the player leaves it is no error', () async {
      noSegments();
      await gone(ids: [7, 8]);
      await opensAndStops();
      await player.stop();
      session.endFile(7, reason: 2);
      await settle();
      expect(errors.whereType<EndFileError>(), isEmpty);
    });

    test('a next one the core does not take: the entry waits on', () async {
      noSegments();
      session.commandReply = (a) => a.join(' ') == 'playlist-play-index 1'
          ? (MpvError.mpvErrorCommand, null)
          : (MpvError.mpvErrorSuccess, null);
      await gone(ids: [7, 8]);
      await opensAndStops();
      expect(player.state.network.wait.phase, NetworkWaitPhase.waiting);
      expect(opens().last, ['playlist-play-index', '0']);
      expect(errors.whereType<EndFileError>(), isEmpty);
    });

    test('paused, it stays paused and opens at play()', () async {
      await resolves();
      await player.pause();
      await gone();
      expect(opens(), isEmpty);
      expect(player.state.playback.playWhenReady, isFalse);
      await player.play();
      await settle();
      expect(opens(), hasLength(1));
      // Paused while it opens: it opens paused, and stays.
      await player.pause();
      await opensAndStops();
      expect(skips(), 0);
      expect(player.state.playback.playWhenReady, isFalse);
      expect(session.properties['pause'], 'yes');
    });

    for (final (name, call) in <(String, Future<void> Function(Player))>[
      ('next()', (p) => p.next()),
      ('stop()', (p) => p.stop()),
      ('the recovery off', (p) => p.setNetworkRecovery(NetworkRecovery.off)),
      ('dispose()', (p) => p.dispose()),
    ]) {
      test('$name ends the wait between two sources', () async {
        await player.setSourceResolver((r) => null);
        await gone(ids: [7, 8]);
        await opensAndStops();
        await refusesTheNext();
        expect(timers.live, hasLength(1));
        await call(player);
        await settle();
        expect(timers.live, isEmpty);
        expect(errors.whereType<EndFileError>(), isEmpty);
        if (name == 'dispose()') return;
        expect(player.state.network.wait, NetworkWait.none);
      });
    }

    test(
      'disposed before the core answers the skip, nothing follows',
      () async {
        noSegments();
        await gone(ids: [7, 8]);
        session.hold();
        await opensAndStops();
        final sent = opens().length;
        final done = player.dispose();
        session.release();
        await done;
        await settle();
        expect(opens(), hasLength(sent));
        expect(timers.live, isEmpty);
      },
    );
  });

  group('an entry that opens again', () {
    late List<Duration> positions;
    late List<Duration> durations;

    // Held at 42 s of 300, refused; the driver opens it again.
    Future<void> reopens() async {
      await resolves();
      await heldWith(cause: 'gone');
      session.emit(MpvEventPropertyNode('playlist', _playlist([7, 8])));
      positions = [];
      durations = [];
      player.stream.position.listen(positions.add);
      player.stream.duration.listen(durations.add);
      await settle();
      positions.clear();
      durations.clear();
    }

    // The core drops the values of the file it closes.
    void drops() {
      session.emit(MpvEventPropertyUnavailable('time-pos'));
      session.emit(MpvEventPropertyUnavailable('duration'));
    }

    // It opens the file, which has no position until it plays.
    Future<void> opened() async {
      session.endFile(7, reason: 2, skippedSegments: 2);
      session.startFile(7);
      drops();
      session.emit(MpvEventFileLoaded(timePos: 0));
      session.emit(MpvEventPropertyDouble('time-pos', 0));
      session.emit(MpvEventPropertyDouble('duration', 300));
      await settle();
    }

    test('shows where it goes on, never its start', () async {
      await reopens();
      await opened();
      expect(player.state.playback.position, const Duration(seconds: 42));
      expect(player.state.playback.duration, const Duration(seconds: 300));
      session.emit(MpvEventPlaybackRestart(timePos: 42));
      session.emit(MpvEventPropertyDouble('time-pos', 43));
      await settle();
      expect(positions, [const Duration(seconds: 43)]);
      expect(durations, isEmpty);
    });

    test('shows it while the opens fail, and when it is given up', () async {
      await reopens();
      session.endFile(7, reason: 2);
      session.startFile(7);
      drops();
      session.endFile(7, reason: _error, error: -13, openCause: 1);
      session.emit(MpvEventPropertyInt('idle-active', 1));
      await settle();
      await player.setNetworkRecovery(
        const NetworkRecovery(giveUpAfter: Duration.zero),
      );
      timers.fire();
      await settle();
      expect(player.state.network.wait.phase, NetworkWaitPhase.givenUp);
      expect(positions, isEmpty);
      expect(player.state.playback.position, const Duration(seconds: 42));
    });

    test('that cannot seek shows its start, where it plays', () async {
      await reopens();
      session.reads['seekable'] = (0, 'no');
      await opened();
      session.emit(MpvEventPropertyDouble('time-pos', 1));
      await settle();
      expect(positions, [const Duration(seconds: 1)]);
    });

    test('left for another one, hides nothing of that one', () async {
      await reopens();
      session.endFile(7, reason: 2);
      session.startFile(7);
      drops();
      session.endFile(7, reason: 2);
      session.startFile(8);
      await settle();
      expect(player.state.playback.position, Duration.zero);
      expect(player.state.playback.duration, Duration.zero);
    });

    group('goes on from where the core closed it', () {
      List<String> lastSeek() => session.commands.lastWhere(
        (c) => c.first == 'seek',
        orElse: () => const [],
      );

      test('not from the position the state had, also after an open that '
          'failed', () async {
        await reopens();
        session.endFile(7, reason: 2, position: 42.31);
        session.startFile(7);
        await settle();
        expect(lastSeek(), ['seek', '42.310000', 'absolute']);
        expect(player.state.playback.position.inMilliseconds, 42310);
        session.endFile(7, reason: _error, error: -13, openCause: 1);
        await settle();
        session.commands.clear();
        timers.fire();
        await settle();
        session.startFile(7);
        await settle();
        expect(lastSeek(), ['seek', '42.310000', 'absolute']);
      });

      test('unless that is before the place it goes to', () async {
        await reopens();
        session.endFile(7, reason: 2, position: 0);
        session.startFile(7);
        await settle();
        expect(lastSeek(), ['seek', '42.000000', 'absolute']);
      });

      test('unless the user moved it meanwhile', () async {
        await reopens();
        await player.seek(const Duration(seconds: 10));
        session.endFile(7, reason: 2, position: 42.31);
        session.startFile(7);
        await settle();
        expect(lastSeek(), ['seek', '10.000000', 'absolute']);
      });
    });

    group('of what the app set on it', () {
      const chapter = Chapter(time: Duration(seconds: 3), title: 'mine');
      Map<String, Object?> track(int id, {bool plays = false, String? file}) =>
          {
            'id': id,
            'type': 'audio',
            'selected': plays,
            'external': file != null,
            'external-filename': ?file,
          };

      Future<void> sets() async {
        await player.setAbLoopA(const Duration(seconds: 3));
        await player.setAbLoopB(const Duration(seconds: 9));
        session.emit(
          MpvEventPropertyNode('track-list', [
            track(1),
            track(2, plays: true, file: '/dub.flac'),
            track(3, file: 'fd://9'),
          ]),
        );
        session.emit(
          MpvEventPropertyNode('chapter-list', [
            {'time': 3.0, 'title': 'mine'},
          ]),
        );
        await settle();
      }

      // What mpv puts back when the file ends.
      void clears() {
        session.emit(MpvEventPropertyString('ab-loop-a', 'no'));
        session.emit(MpvEventPropertyString('ab-loop-b', 'no'));
        session.emit(MpvEventPropertyNode('track-list', const <Object?>[]));
        session.emit(MpvEventPropertyNode('chapter-list', const <Object?>[]));
      }

      test('gets it back, also after an open that failed', () async {
        await sets();
        final points = <Duration?>[];
        player.stream.abLoopA.listen(points.add);
        await reopens();
        points.clear();
        session.endFile(7, reason: 2);
        clears();
        session.startFile(7);
        session.endFile(7, reason: _error, error: -13, openCause: 1);
        clears();
        session.properties.clear();
        session.nodes.clear();
        timers.fire();
        await settle();
        session.startFile(7);
        await settle();
        expect(session.properties['ab-loop-a'], '3.000000');
        expect(session.properties['ab-loop-b'], '9.000000');
        session.emit(MpvEventPropertyString('ab-loop-a', '3.000000'));
        session.emit(MpvEventPropertyString('ab-loop-b', '9.000000'));
        expect(session.nodes['file-local-options/audio-files'], ['/dub.flac']);
        expect(session.properties['file-local-options/aid'], '2');
        session.emit(
          MpvEventFileLoaded(timePos: 0, chapterList: const <Object?>[]),
        );
        await settle();
        expect(session.nodes['chapter-list'], [
          {'title': 'mine', 'time': 3.0},
        ]);
        session.emit(MpvEventPlaybackRestart(timePos: 42));
        await settle();
        expect(points, isEmpty);
        expect(player.state.playback.abLoopB, const Duration(seconds: 9));
      });

      test('leaves its own chapters as they are', () async {
        await sets();
        await reopens();
        session.nodes.clear();
        session.endFile(7, reason: 2);
        clears();
        session.startFile(7);
        session.emit(
          MpvEventFileLoaded(
            timePos: 0,
            chapterList: [
              {'time': 3.0, 'title': 'mine'},
            ],
          ),
        );
        await settle();
        expect(session.nodes, isNot(contains('chapter-list')));
        expect(player.state.file.chapters, [chapter]);
      });

      test('gives the entry after it none', () async {
        await sets();
        await reopens();
        session.properties.clear();
        session.nodes.clear();
        session.endFile(7, reason: 2);
        clears();
        session.startFile(8);
        session.emit(
          MpvEventFileLoaded(timePos: 0, chapterList: const <Object?>[]),
        );
        await settle();
        expect(session.properties, isNot(contains('ab-loop-a')));
        expect(session.nodes, isEmpty);
        expect(player.state.playback.abLoopA, isNull);
        expect(player.state.playback.abLoopB, isNull);
      });
    });

    test('adds up the segments it left out', () async {
      final skipped = <int?>[];
      player.stream.endFile.listen((e) => skipped.add(e.skippedSegments));
      // The new open has none missing at its start.
      session.reads['demuxer-skipped-segments'] = (0, '0');
      await reopens();
      await opened();
      session.emit(MpvEventPlaybackRestart(timePos: 42));
      await settle();
      session.endFile(7, reason: _eof, skippedSegments: 1);
      // Another run of it starts from none.
      session.startFile(7);
      session.endFile(7, reason: _eof, skippedSegments: 1);
      await settle();
      expect(skipped, [2, 3, 1]);
    });
  });

  group('a server at another address', () {
    final asked = <bool>[];
    late FutureOr<String?> Function() answer;
    final probed = <(String, String)>[];
    late bool Function() reachable;

    List<List<String>> opens() => [
      for (final c in session.commands)
        if (c.first == 'playlist-play-index') c,
    ];

    setUp(() async {
      asked.clear();
      probed.clear();
      reachable = () => true;
      serverProbe = (url, {proxy = ''}) async {
        probed.add((url, proxy));
        return reachable();
      };
      addTearDown(() => serverProbe = canReachServer);
      answer = () => 'https://new.host/7.flac?token=2';
      session.emit(MpvEventPropertyNode('playlist', _playlist([7, 8])));
      session.reads['stream-open-filename'] = (0, 'http://host/7.flac?token=1');
      session.reads['path'] = (0, 'http://host/7.flac');
      await player.setSourceResolver((r) async {
        asked.add(r.isRetry);
        return await answer();
      });
    });

    // Held for [cause], an attempt failed and the next one goes out.
    Future<void> attempt({String cause = 'network'}) async {
      await heldWith(cause: cause);
      session.reads['playlist'] = (0, _playlist([7, 8]));
      timers.fire();
      await settle();
      expect(asked, isEmpty, reason: 'a blip asks nothing');
      timers.fire();
      await settle();
    }

    // The attempt in course gets no answer by its deadline.
    Future<void> fails() async {
      timers.fire();
      await settle();
    }

    // The attempt in course fails, and the one after it, made since the answer.
    Future<void> bothFail() async {
      await fails();
      expect(opens(), isEmpty, reason: 'one more at the old address');
      await fails();
    }

    test('opens again there where it stopped, with the answer it '
        'has', () async {
      await attempt();
      expect(asked, [false]);
      expect(opens(), isEmpty, reason: 'the old address first');
      await bothFail();
      expect(probed, [('https://new.host/7.flac?token=2', '')]);
      expect(opens(), [
        ['playlist-play-index', '0'],
      ]);
      session.reads['stream-open-filename'] = (0, 'http://host/7.flac');
      session.startFile(7);
      session.emit(MpvEventHookFired(1, 'on_load'));
      await settle();
      expect(
        session.commands,
        anyElement(equals(['seek', '42.000000', 'absolute'])),
      );
      expect(
        session.properties['stream-open-filename'],
        'https://new.host/7.flac?token=2',
      );
      expect(asked, [false], reason: 'the load asks no second time');
      // Not there either: the one retry of the load, as for any.
      session.emit(MpvEventHookFired(2, 'on_load_fail'));
      await settle();
      expect(asked, [false, true]);
    });

    for (final (name, reply) in <(String, FutureOr<String?> Function())>[
      (
        'the same server with another path and token',
        () {
          return 'http://host:80/v2/7.flac?token=2';
        },
      ),
      ('no answer', () => null),
      ('an exception', () => throw StateError('no')),
    ]) {
      test('$name changes nothing: the attempts go on', () async {
        answer = reply;
        await attempt();
        await fails();
        expect(opens(), isEmpty);
        expect(asked, [false]);
        expect(
          session.requests.where((r) => r == 'set demuxer-read-retry'),
          hasLength(3),
        );
      });
    }

    for (final (moment, settled) in [
      ('as the open is asked for', false),
      ('once the core has it', true),
    ]) {
      test('a hold of the file that closes, told $moment, is none of the one '
          'that opens', () async {
        await attempt();
        await fails();
        session.emit(MpvEventPropertyInt('network-held', 0));
        session.emit(MpvEventPropertyInt('demuxer-read-error', 1));
        if (settled) await settle();
        session.emit(MpvEventPropertyInt('network-held', 1));
        await settle();
        expect(opens(), hasLength(1));
        session.endFile(7, reason: 2, position: 42);
        session.startFile(7);
        session.emit(MpvEventFileLoaded());
        session.emit(MpvEventPlaybackRestart(timePos: 42));
        session.emit(MpvEventPropertyDouble('time-pos', 42.5));
        await settle();
        expect(player.state.network.wait, NetworkWait.none);
        expect(timers.live, isEmpty, reason: 'it plays: nothing to try');
      });
    }

    test('what the output plays after the hold is not taken back', () async {
      await attempt();
      session.emit(MpvEventPropertyDouble('time-pos', 42.2));
      await settle();
      final positions = <Duration>[];
      player.stream.position.listen(positions.add);
      await bothFail();
      expect(opens(), hasLength(1));
      session.endFile(7, reason: 2, position: 42.3);
      session.startFile(7);
      await settle();
      expect([for (final p in positions) p.inMilliseconds], [42200, 42300]);
    });

    test('a slow answer holds up no attempt', () async {
      final slow = Completer<String>();
      answer = () => slow.future;
      await attempt();
      await fails();
      expect(player.state.network.wait.attempt, 3);
      expect(opens(), isEmpty);
      slow.complete('http://new.host/7.flac');
      await settle();
      expect(opens(), isEmpty);
      await bothFail();
      expect(opens(), hasLength(1));
    });

    test('one that cannot be reached is not gone to: with no network at all '
        'the entry keeps what it read', () async {
      reachable = () => false;
      await player.setHttpProxy('http://proxy:3128');
      late void Function() again;
      final waits = <Duration>[];
      await runZoned(
        attempt,
        zoneSpecification: ZoneSpecification(
          createTimer: (self, parent, zone, d, f) {
            if (d != const Duration(seconds: 5)) {
              return parent.createTimer(zone, d, f);
            }
            waits.add(d);
            again = f;
            return parent.createTimer(zone, const Duration(days: 1), () {});
          },
        ),
      );
      for (var n = 0; n < 4; n++) {
        await fails();
      }
      expect(opens(), isEmpty);
      expect(waits, hasLength(1));
      expect(probed.last.$2, 'http://proxy:3128');
      // The network is back, and only the new address has the track.
      reachable = () => true;
      again();
      await settle();
      expect(asked, [false], reason: 'the app is not asked again for it');
      await bothFail();
      expect(opens(), hasLength(1));
    });

    test('one that never comes is given up after ten seconds', () async {
      answer = () => Completer<String>().future;
      final limits = <Duration>[];
      await runZoned(
        attempt,
        zoneSpecification: ZoneSpecification(
          createTimer: (self, parent, zone, d, f) {
            if (d > const Duration(seconds: 1)) limits.add(d);
            return parent.createTimer(zone, Duration.zero, f);
          },
        ),
      );
      await settle();
      expect(limits, [const Duration(seconds: 10)]);
      await fails();
      expect(opens(), isEmpty);
    });

    for (final (name, call) in <(String, Future<void> Function())>[
      ('a seek', () => player.seek(const Duration(seconds: 10))),
      ('another entry', () async => session.startFile(8)),
      ('stop()', () => player.stop()),
      ('dispose()', () => player.dispose()),
      (
        'the network back',
        () async {
          session.emit(MpvEventPropertyInt('network-held', 0));
          session.emit(MpvEventPropertyDouble('time-pos', 43));
        },
      ),
      ('no resolver any more', () => player.setSourceResolver(null)),
    ]) {
      test('an answer after $name comes too late', () async {
        final slow = Completer<String>();
        answer = () => slow.future;
        await attempt();
        await call();
        await settle();
        slow.complete('http://new.host/7.flac');
        await settle();
        for (var n = 0; n < 3 && timers.live.isNotEmpty; n++) {
          await fails();
        }
        expect(opens(), isEmpty);
      });
    }

    test('found while paused, it opens at play()', () async {
      final slow = Completer<String>();
      answer = () => slow.future;
      await attempt();
      await player.pause();
      slow.complete('http://new.host/7.flac');
      await settle();
      await fails();
      expect(opens(), isEmpty);
      expect(player.state.playback.playWhenReady, isFalse);
      await player.play();
      await settle();
      await fails();
      expect(opens(), hasLength(1));
    });

    test('is asked for when the server is busy, not at the first read while '
        'the cache plays', () async {
      await playsWithCache();
      session.emit(MpvEventPropertyInt('demuxer-read-error', 1));
      await settle();
      timers.fire();
      await settle();
      expect(asked, isEmpty);
      await attempt(cause: 'server');
      expect(asked, [false]);
    });

    test('the URL of a prefetch before it is not taken for it', () async {
      answer = () => 'http://cdn/8.flac';
      session.reads['prefetch-open-filename'] = (0, 'http://host/8.flac');
      session.reads['prefetch-playlist-entry-id'] = (0, 8);
      session.emit(MpvEventHookFired(1, 'on_prefetch'));
      await settle();
      answer = () => 'http://new.host/7.flac';
      asked.clear();
      await attempt();
      await bothFail();
      session.reads['stream-open-filename'] = (0, 'http://host/7.flac');
      session.startFile(7);
      session.emit(MpvEventHookFired(2, 'on_load'));
      await settle();
      expect(
        session.properties['stream-open-filename'],
        'http://new.host/7.flac',
      );
      expect(asked, [false]);
    });

    test('is not asked for with the recovery off', () async {
      await player.setNetworkRecovery(NetworkRecovery.off);
      await heldWith();
      expect(timers.live, isEmpty);
      expect(asked, isEmpty);
    });
  });

  group('a command while an attempt reads the playlist: the entry that '
      'waited does not open', () {
    for (final (name, call) in <(String, Future<void> Function(Player))>[
      ('stop()', (p) => p.stop()),
      ('stop(keepPlaylist: true)', (p) => p.stop(keepPlaylist: true)),
      ('open()', (p) => p.open(const Media('http://host/z.flac'))),
    ]) {
      test(name, () async {
        session.reads['playlist'] = (0, _playlist([5, 6]));
        session.reads['playlist-count'] = (0, 2);
        await openFails(5, _causeNetwork);
        session.commands.clear();
        session.hold();
        timers.fire();
        await settle();
        final done = call(player);
        await settle();
        session.release();
        await done.timeout(const Duration(seconds: 5), onTimeout: () {});
        await settle();
        expect(
          session.commands.where((c) => c.first == 'playlist-play-index'),
          isEmpty,
        );
      });
    }
  });

  test('with the recovery off FFmpeg tries a failed connection again, as '
      'before 0.9', () async {
    session.commands.clear();
    await player.setNetworkRecovery(NetworkRecovery.off);
    expect(session.commands, [
      ['change-list', 'stream-lavf-o', 'add', 'reconnect_on_network_error=1'],
    ]);
    session.commands.clear();
    await player.setNetworkRecovery(NetworkRecovery.off);
    expect(session.commands, isEmpty);
    await player.setNetworkRecovery(const NetworkRecovery());
    expect(session.commands, [
      ['change-list', 'stream-lavf-o', 'remove', 'reconnect_on_network_error'],
    ]);
  });
}
