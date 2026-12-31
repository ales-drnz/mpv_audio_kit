// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

// The runner tells what `flutter test` would, and goes on after a test that
// took the process with it.

@TestOn('vm')
library;

import 'dart:async';

import 'package:test/test.dart';

import 'runner.dart';

/// What a run of [files] says of its tests: name, result, and for the ones
/// that did not simply pass why.
Future<(List<String>, bool)> _run(
  List<SuiteFile> files, {
  int after = 0,
  String? stopAt,
}) async {
  final lines = <String>[];
  final names = <Object?, String>{};
  final why = <Object?, String>{};
  final stopped = Completer<bool>();
  // In the root zone, or the declarer and the invoker of this test would be
  // the ones of the run.
  final over = Zone.root.run(
    () => runSuite(files, (e) async {
      final id = e['testID'];
      switch (e) {
        case {'type': 'suite', 'suite': {'path': final String path}}:
          lines.add('= $path');
        case {
          'type': 'testStart',
          'test': {'id': final Object id, 'name': final String name},
        }:
          names[id] = '$id $name';
          if (name == stopAt) {
            lines.add('${names[id]}: ended the process');
            stopped.complete(false);
            // Never answers.
            await Completer<void>().future;
          }
        case {'type': 'error', 'error': final String error}:
          why[id] = error.split('\n').first;
        case {'type': 'print', 'message': final String message}:
          why[id] = message;
        case {'type': 'testDone', 'hidden': true}:
          break;
        case {'type': 'testDone', 'skipped': final bool skipped}:
          final result = skipped ? 'skipped' : e['result'];
          lines.add(['${names[id]}: $result', ?why.remove(id)].join(', '));
        case {'type': 'done'}:
          lines.add('done');
      }
    }, after: after),
  );
  return (lines, await Future.any([over, stopped.future]));
}

void main() {
  test('each result is told, and a file that fails stops no other', () async {
    final (lines, over) = await _run([
      SuiteFile('a', () {
        test('passes', () {});
        test('fails', () => expect(1, 2));
        test('throws', () => throw StateError('no'));
        test('is late', () {
          Timer.run(() => throw StateError('late'));
          return Future<void>.delayed(const Duration(milliseconds: 20));
        });
        test('skips itself', () => markTestSkipped('no device'));
        group('group', () {
          setUpAll(() => throw StateError('never'));
          test('skipped', () {});
        }, skip: 'not here');
        test('elsewhere', () {}, testOn: 'browser');
      }),
      SuiteFile('b', () {
        group('broken', () {
          setUpAll(() => throw StateError('no server'));
          test('one', () {});
          group('inner', () {
            setUpAll(() => throw StateError('never'));
            test('two', () {});
          });
        });
        test('three', () {});
      }),
      SuiteFile('c', () => throw StateError('no such thing')),
    ]);
    expect(lines, [
      '= a',
      '1 passes: success',
      '2 fails: failure, Expected: <2>',
      '3 throws: error, Bad state: no',
      '4 is late: error, Bad state: late',
      '5 skips itself: skipped, no device',
      '6 group skipped: skipped, Skip: not here',
      '= b',
      '10001 broken (setUpAll): error, Bad state: no server',
      '10002 broken one: error, its setUpAll failed',
      '10004 broken inner two: error, its setUpAll failed',
      '10007 three: success',
      '= c',
      '20001 loading c: error, Bad state: no such thing',
      'done',
    ]);
    expect(over, isTrue);
  });

  test('the time limit of the file holds, and the next test runs', () async {
    final (lines, _) = await _run([
      SuiteFile('a', timeout: const Timeout(Duration(milliseconds: 50)), () {
        test('hangs', () => Completer<void>().future);
        test('next', () {});
      }),
    ]);
    expect(lines[1], startsWith('1 hangs: error, TimeoutException'));
    expect(lines.skip(2), ['2 next: success', 'done']);
  });

  group('a new process', () {
    final ran = <String>[];
    setUp(ran.clear);
    // A group with a setUpAll has a tearDownAll too, and a number for it.
    final files = [
      SuiteFile('a', () => test('a', () => ran.add('a'))),
      SuiteFile('b', () {
        group('over', () {
          setUpAll(() => ran.add('up over'));
          test('b1', () => ran.add('b1'));
        });
        group('open', () {
          setUpAll(() => ran.add('up open'));
          tearDownAll(() => ran.add('down open'));
          test('crashes', () => ran.add('crashes'));
          test('b2', () => ran.add('b2'));
        });
      }),
    ];

    test('goes on after the test that ended the last one', () async {
      final (first, over) = await _run(files, stopAt: 'open crashes');
      expect(over, isFalse);
      expect(first.last, '10005 open crashes: ended the process');
      ran.clear();
      final (second, _) = await _run(files, after: 10005);
      expect(second, ['= b', '10006 open b2: success', 'done']);
      expect(ran, ['up open', 'b2', 'down open']);
    });

    test('does not try again a setUpAll that ended the last one', () async {
      final (lines, _) = await _run(files, after: 10004);
      expect(lines, [
        '= b',
        '10004 open (setUpAll): error, it ended the process',
        '10005 open crashes: error, its setUpAll failed',
        '10006 open b2: error, its setUpAll failed',
        'done',
      ]);
      expect(ran, ['down open']);
    });

    test('is asked for before and after a file that is alone', () async {
      final files = [
        SuiteFile('a', () => test('a', () {})),
        SuiteFile('b', alone: true, () => test('b', () {})),
        SuiteFile('c', () => test('c', () {})),
      ];
      final starts = [
        for (final after in [0, 1, 10001]) await _run(files, after: after),
      ];
      expect(
        [for (final (lines, _) in starts) lines],
        [
          ['= a', '1 a: success'],
          ['= a', '= b', '10001 b: success'],
          ['= b', '= c', '20001 c: success', 'done'],
        ],
      );
      expect([for (final (_, over) in starts) over], [false, false, true]);
    });
  });
}
