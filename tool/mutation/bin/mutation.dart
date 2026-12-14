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
// file. A file the configuration does not hold exits 2.

import 'dart:io';

import 'package:mutation_test/mutation_test.dart';

Future<void> main(List<String> args) async {
  final at = args.indexOf('--coverage');
  var config =
      Platform.environment['MAK_MUTATION_CONFIG'] ??
      'tool/mutation/hot_files.xml';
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
  return xml.replaceRange(
    block.start,
    block.end,
    '<files>\n    <file>$path</file>\n  </files>',
  );
}
