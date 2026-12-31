// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

// Runs test files one after the other in one process, for the platforms
// where `flutter test` cannot run them. What happens is told as the events
// of `flutter test --file-reporter json`, so scripts/ci/skips_report.py
// reads both.

import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:test_api/scaffolding.dart' show Timeout;
// Its backend library exports half of these, and none on Flutter 3.41.
import 'package:test_api/src/backend/declarer.dart';
import 'package:test_api/src/backend/group.dart';
import 'package:test_api/src/backend/invoker.dart';
import 'package:test_api/src/backend/live_test.dart';
import 'package:test_api/src/backend/message.dart';
import 'package:test_api/src/backend/metadata.dart';
import 'package:test_api/src/backend/operating_system.dart';
import 'package:test_api/src/backend/runtime.dart';
import 'package:test_api/src/backend/state.dart';
import 'package:test_api/src/backend/suite.dart';
import 'package:test_api/src/backend/suite_platform.dart';
import 'package:test_api/src/backend/test.dart';

/// Takes an event. The run goes on when it has answered.
typedef Say = Future<void> Function(Map<String, Object?> event);

/// A test file.
final class SuiteFile {
  /// The file at [path], whose `main` is [main].
  const SuiteFile(this.path, this.main, {this.timeout, this.alone = false});

  /// From the root of the package.
  final String path;

  /// Declares the tests.
  final void Function() main;

  /// Its `@Timeout`, which only the loader of `flutter test` reads.
  final Timeout? timeout;

  /// Whether it needs a process that ran no other file, and leaves one no
  /// other file can use.
  final bool alone;
}

/// Runs [files] and tells [say] what happens. Each test, `setUpAll` and
/// `tearDownAll` has a number, the same at every start.
///
/// [after] goes on past a test that took the process with it, or past the
/// last one of a process that ended: it is the number of the last test that
/// started. That test has no `testDone` then, and its report is red.
///
/// Whether the files are over. When not, the next one needs a new process.
Future<bool> runSuite(List<SuiteFile> files, Say say, {int after = 0}) =>
    // Without the guard the first test that fails ends the process.
    Invoker.guard(() => _Run(say, after).all(files))!;

/// The numbers a file has for its tests.
const _perFile = 10000;

/// A test and the groups it is in. A `setUpAll` or a `tearDownAll` is
/// [hidden]: it is told, and counted only when it fails.
typedef _Step = ({Test test, List<Group> groups, bool hidden});

final class _Run {
  _Run(this._say, this._after);

  final Say _say;
  final int _after;
  final _platform = SuitePlatform(
    Runtime.vm,
    os: OperatingSystem.findByIoName(Platform.operatingSystem),
  );

  /// What was not told yet.
  final _events = <Map<String, Object?>>[];

  Future<bool> all(List<SuiteFile> files) async {
    SuiteFile? ran;
    for (final (i, file) in files.indexed) {
      if ((i + 1) * _perFile <= _after) continue;
      if (ran != null && (ran.alone || file.alone)) {
        await _tell();
        return false;
      }
      _events.add({
        'type': 'suite',
        'suite': {'id': i, 'platform': 'vm', 'path': file.path},
      });
      if (await _file(file, i)) ran = file;
    }
    _events.add({'type': 'done', 'success': true});
    await _tell();
    return true;
  }

  /// Runs what is left of [file], and whether there was anything.
  Future<bool> _file(SuiteFile file, int index) async {
    final root = _declare(file);
    if (root == null) return false;
    final suite = Suite(root, _platform, path: file.path);
    final steps = _steps(root, const []).toList();
    final first = index * _perFile + 1;
    final left = steps.skip(max(0, _after + 1 - first));
    final broken = <Group>{};
    for (final (i, (:test, :groups, :hidden)) in steps.indexed) {
      final id = first + i;
      final group = groups.last;
      final isSetUp = test == group.setUpAll;
      if (hidden && groups.any((g) => g != group && broken.contains(g))) {
        continue;
      }
      if (isSetUp ? !left.any((s) => s.groups.contains(group)) : id <= _after) {
        continue;
      }
      await _start(id, test.name);
      // One that ended the process would do it again.
      final why = isSetUp && id == _after
          ? 'it ended the process'
          : !hidden && groups.any(broken.contains)
          ? 'its setUpAll failed'
          : null;
      final Result result;
      if (!hidden && test.metadata.skip) {
        _skip(id, 'Skip: ${test.metadata.skipReason}');
        result = Result.skipped;
      } else if (why != null) {
        _error(id, why);
        result = Result.error;
      } else {
        result = await _run(id, test.load(suite, groups: groups));
      }
      _done(id, result, hidden: hidden && result.isPassing);
      if (isSetUp && !result.isPassing) broken.add(group);
    }
    return left.isNotEmpty;
  }

  /// Runs [test], and tells of an error that comes after its end too.
  Future<Result> _run(int id, LiveTest test) async {
    var over = false;
    test.onMessage.listen((m) {
      if (m.type == MessageType.skip) _skip(id, m.text);
    });
    test.onError.listen((e) {
      _error(id, '${e.error}\n${e.stackTrace}');
      if (over) _done(id, Result.error);
    });
    await test.run();
    over = true;
    return test.state.result;
  }

  /// The tests of [file] for this platform. A main that throws declares one
  /// that does.
  Group? _declare(SuiteFile file) {
    final declarer = Declarer(metadata: Metadata(timeout: file.timeout));
    try {
      declarer.declare(file.main);
    } catch (e, s) {
      declarer.test(
        'loading ${file.path}',
        () => Error.throwWithStackTrace(e, s),
      );
    }
    return declarer.build().forPlatform(_platform);
  }

  /// The tests of [group] in the order they run. A group that is skipped
  /// has no setUpAll and no tearDownAll.
  Iterable<_Step> _steps(Group group, List<Group> above) sync* {
    final groups = [...above, group];
    final all = !group.metadata.skip;
    if (group.setUpAll case final test? when all) {
      yield (test: test, groups: groups, hidden: true);
    }
    for (final entry in group.entries) {
      if (entry is Group) {
        yield* _steps(entry, groups);
      } else {
        yield (test: entry as Test, groups: groups, hidden: false);
      }
    }
    if (group.tearDownAll case final test? when all) {
      yield (test: test, groups: groups, hidden: true);
    }
  }

  /// Told before the test runs, so whoever listens knows which one ended the
  /// process.
  Future<void> _start(int id, String name) {
    _events.add({
      'type': 'testStart',
      'test': {'id': id, 'suiteID': id ~/ _perFile, 'name': name},
    });
    return _tell();
  }

  void _skip(int id, String why) => _events.add({
    'type': 'print',
    'testID': id,
    'messageType': 'skip',
    'message': why,
  });

  void _error(int id, String error) =>
      _events.add({'type': 'error', 'testID': id, 'error': error});

  void _done(int id, Result result, {bool hidden = false}) => _events.add({
    'type': 'testDone',
    'testID': id,
    'result': result == Result.skipped ? 'success' : result.name,
    'skipped': result == Result.skipped,
    'hidden': hidden,
  });

  Future<void> _tell() async {
    while (_events.isNotEmpty) {
      await _say(_events.removeAt(0));
    }
  }
}
