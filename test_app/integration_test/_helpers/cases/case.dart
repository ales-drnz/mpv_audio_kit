// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

// A case that runs on every platform, and what it runs on. Nothing here
// needs dart:io or a test framework: the apps of the TV workflows and the
// page of a browser run the same list (cases.dart) as the integration tests.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';

/// One case. The [id] is the same on every platform and never used again
/// for another one: the release gate compares them.
final class Case {
  /// A case that needs libmpv-r[release], 0 for any.
  const Case(this.id, this.name, this.run, {this.release = 0, this.notOnWeb});

  /// Letters and digits.
  final String id;

  /// What holds when it passes.
  final String name;

  /// Throws when it does not hold.
  final Future<void> Function(CaseRun run) run;

  /// The libmpv-scripts release it needs.
  final int release;

  /// Why a browser cannot run it.
  final String? notOnWeb;
}

/// What a platform gives the cases.
abstract interface class CaseHost {
  /// As test/case_platforms.tsv names it, or at least the system.
  String get platform;

  /// Whether the player is the web one.
  bool get isWeb;

  /// The base URL of case_server.dart.
  String get server;

  /// The base URL of its HTTPS twin, with the certificate of
  /// `tls_cert.pem`; empty in a browser.
  String get tlsServer;

  /// The address of a file of test_app/assets/fixtures.
  Future<String> fixture(String name);

  /// The same file at an address mpv opens as it is, as a source resolver
  /// must give: no asset and no `blob:` URL.
  Future<String> resolved(String name);

  /// Puts [bytes] in a file called [name] and gives its address: a path, or
  /// a `blob:` URL in a browser.
  Future<String> file(String name, Uint8List bytes);
}

/// A case that cannot run here.
final class CaseSkipped implements Exception {
  /// Says why.
  const CaseSkipped(this.why);

  /// The reason, as the table of the release gate shows it.
  final String why;
}

/// One run of a case: its players, what they reported, and the checks.
final class CaseRun {
  /// A run on [host].
  CaseRun(this.host);

  /// The platform.
  final CaseHost host;

  /// The errors of every player of the run, log lines included.
  final List<PlayerError> errors = [];

  /// The files that ended.
  final List<MpvFileEndedEvent> ended = [];

  final List<Player> _players = [];
  final List<StreamSubscription<Object?>> _subs = [];
  final Stopwatch _clock = Stopwatch()..start();

  /// A new player. The null output runs in real time and is heard by
  /// nobody; the real one ([silent] false) is muted.
  Future<Player> player({
    bool silent = true,
    PlayerConfiguration configuration = const PlayerConfiguration(),
  }) async {
    final player = Player(configuration: configuration);
    _players.add(player);
    _subs
      ..add(player.stream.error.listen(errors.add))
      ..add(player.stream.endFile.listen(ended.add));
    await player.initialized;
    if (silent) {
      await player.setRawProperty('ao', 'null');
    } else {
      await player.setMute(true);
    }
    return player;
  }

  /// Takes [sub] away with the players.
  void until(StreamSubscription<Object?> sub) => _subs.add(sub);

  /// Fails with [what] unless [ok].
  void check(bool ok, String what) {
    if (!ok) throw StateError('$what\n${describe()}');
  }

  /// Waits for [condition] as long as the slowest emulator needs, and fails
  /// with [what], and what [seen] tells, when it never comes.
  Future<void> wait(
    bool Function() condition,
    String what, {
    Object? Function()? seen,
    Duration limit = const Duration(seconds: 90),
  }) async {
    final deadline = _clock.elapsed + limit;
    while (!condition()) {
      if (_clock.elapsed > deadline) {
        check(false, 'never: $what${seen == null ? '' : ', but ${seen()}'}');
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  /// The errors and the ends so far.
  String describe() => 'errors: $errors\nended: $ended';

  /// Disposes every player.
  Future<void> close() async {
    for (final sub in _subs) {
      await sub.cancel();
    }
    await Future.wait([for (final player in _players) player.dispose()]);
  }
}
