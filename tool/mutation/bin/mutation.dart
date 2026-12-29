// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

// Runs mutation_test on the hot files of hot_files.xml, from the root of
// the package (README.md next to this folder):
//
//   dart tool/mutation/bin/mutation.dart [--dry] [--coverage coverage/lcov.info]
//       [--only lib/src/...dart]
//
// Writes the html report to mutation-test-report. Never fails: the score
// is read, not gated. MAK_MUTATION_CONFIG names another configuration.
// --only keeps one file of the configuration: the workflow runs a job per
// file. A file the configuration does not hold exits 2. A file of
// [fileTests] runs its own tests in place of the command's.
//
// --tests <file> prints the tests the mutants of that file run, and
// --limit the timeout in seconds, for the steps that measure them first.
//
// --score <log> reads the output of a run and prints the mutants detected,
// a timeout among them: a mutant that hangs the tests past the timeout of
// hot_files.xml was caught, though mutation_test counts it as undetected.
// With GITHUB_STEP_SUMMARY set, the line goes there too.

import 'dart:io';

import 'package:mutation_test/mutation_test.dart';

/// The files whose own tests pin them: a pass takes seconds, and the rest of
/// the suite does not read them.
const fileTests = {
  'lib/src/internals/transport/entry_table.dart':
      'test/unit/internals/entry_table_test.dart',
  'lib/src/internals/transport/recovery_machine.dart':
      'test/unit/internals/recovery_machine_test.dart '
      'test/unit/player/network_recovery_driver_test.dart',
  'lib/src/player/recovery_driver.part.dart':
      'test/unit/player/network_recovery_driver_test.dart',
};

Future<void> main(List<String> args) async {
  final scoreAt = args.indexOf('--score');
  if (scoreAt >= 0) {
    final s = score(File(args[scoreAt + 1]).readAsStringSync());
    if (s == null) {
      stderr.writeln('mutation: no report in ${args[scoreAt + 1]}');
      exit(2);
    }
    final line =
        'Detected ${s.detected} of ${s.total} mutants, '
        '${s.hung} by a timeout; ${s.lived} lived, '
        '${s.notCovered} not reached by the tests.';
    stdout.writeln(line);
    final summary = Platform.environment['GITHUB_STEP_SUMMARY'];
    if (summary != null) {
      File(summary).writeAsStringSync('$line\n', mode: FileMode.append);
    }
    return;
  }
  final at = args.indexOf('--coverage');
  var config =
      Platform.environment['MAK_MUTATION_CONFIG'] ??
      'tool/mutation/hot_files.xml';
  final testsAt = args.indexOf('--tests');
  if (testsAt >= 0 || args.contains('--limit')) {
    final (:tests, :limit) = command(File(config).readAsStringSync());
    stdout.writeln(testsAt < 0 ? limit : fileTests[args[testsAt + 1]] ?? tests);
    return;
  }
  final only = args.indexOf('--only');
  if (only >= 0) {
    final kept = onlyFile(File(config).readAsStringSync(), args[only + 1]);
    if (kept == null) {
      stderr.writeln('mutation: ${args[only + 1]} is not a file of $config');
      exit(2);
    }
    final dir = Directory.systemTemp.createTempSync('mak_mutation');
    config = '${dir.path}/only.xml';
    File(config).writeAsStringSync(kept);
  }
  final mutations = MutationTest(
    [config],
    'mutation-test-report',
    false,
    args.contains('--dry'),
    ReportFormat.HTML,
    coverage: at >= 0 ? args[at + 1] : null,
    excludeStrings: true,
  );
  await mutations.runMutationTest();
  if (!args.contains('--dry')) {
    stdout.writeln(
      'mutation: the mutants that lived are in mutation-test-report',
    );
  }
}

/// The configuration [xml] with [path] its one file, or null when it does
/// not hold [path].
String? onlyFile(String xml, String path) {
  final files = RegExp(r'<files>.*?</files>', dotAll: true);
  final block = files.firstMatch(xml);
  if (block == null || !block[0]!.contains('<file>$path</file>')) return null;
  final kept = xml.replaceRange(
    block.start,
    block.end,
    '<files>\n    <file>$path</file>\n  </files>',
  );
  final own = fileTests[path];
  return own == null ? kept : kept.replaceFirst(command(xml).tests, own);
}

/// The test files of the command of the configuration [xml], and its
/// timeout in seconds.
({String tests, int limit}) command(String xml) {
  final m = RegExp(
    r'<command [^>]*timeout="(\d+)"[^>]*>flutter test (?:-x \S+ )?([^<]+)<',
  ).firstMatch(xml)!;
  return (tests: m[2]!, limit: int.parse(m[1]!));
}

/// The mutants of a run, from its output [log]: every one, the detected
/// (a timeout counted in), the timeouts, those that lived and those no
/// test reaches, which mutation_test counts as undetected too. Null when
/// [log] holds no report.
({int total, int detected, int hung, int lived, int notCovered})? score(
  String log,
) {
  int? read(String label) {
    final m = RegExp('^$label: (\\d+)', multiLine: true).firstMatch(log);
    return m == null ? null : int.parse(m[1]!);
  }

  final total = read('Total tests');
  final undetected = read('Undetected Mutations');
  final hung = read('Timeouts');
  final notCovered = read('Not covered by tests');
  if (total == null || undetected == null || hung == null) return null;
  if (notCovered == null) return null;
  final lived = undetected - hung - notCovered;
  return (
    total: total,
    detected: total - lived - notCovered,
    hung: hung,
    lived: lived,
    notCovered: notCovered,
  );
}
