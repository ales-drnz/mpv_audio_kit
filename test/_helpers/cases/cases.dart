// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

// The cases that run on every platform, and how a run tells what came of
// them. It says one line before the first case and one after each:
//
//   MAK_CASES C1,C2,...
//   MAK_CASE {"id":"C1","name":"...","result":"pass","why":"","ms":1234}
//
// and scripts/ci/case_report.py makes the file of the release gate of them.
// The lines are ASCII and short, since some system logs cut them.

import 'dart:async';
import 'dart:convert';

import 'case.dart';
import 'file_cases.dart';
import 'network_cases.dart';
import 'sound_cases.dart';
import 'transport_cases.dart';

/// Every case. A new one goes here through its file, and it runs on every
/// platform of test/case_platforms.tsv from then on.
const cases = [...transportCases, ...soundCases, ...fileCases, ...networkCases];

/// The line before the first case: a case that never ends is known by it.
String get announcement => 'MAK_CASES ${cases.map((c) => c.id).join(',')}';

/// What came of a case.
typedef CaseResult = ({String result, String why, Duration time});

/// Runs [c] on [host], and gives what came of it.
Future<CaseResult> runCase(Case c, CaseHost host) async {
  final time = Stopwatch()..start();
  final run = CaseRun(host);
  var result = 'pass';
  var why = '';
  try {
    if (host.isWeb && c.notOnWeb != null) throw CaseSkipped(c.notOnWeb!);
    if (c.release > 0) await _needs(run, c.release);
    await c
        .run(run)
        .timeout(
          const Duration(minutes: 6),
          onTimeout: () => run.check(false, 'no end in 6 minutes'),
        );
  } on CaseSkipped catch (e) {
    (result, why) = ('skip', e.why);
  } catch (e) {
    (result, why) = ('fail', '$e');
  }
  try {
    await run.close().timeout(const Duration(minutes: 2));
  } catch (e) {
    (result, why) = ('fail', '$why\nthe players did not go: $e');
  }
  return (result: result, why: why, time: time.elapsed);
}

/// The line of [c].
String caseLine(Case c, CaseResult r) {
  final why = r.why.replaceAll(RegExp(r'[^\n\x20-\x7e]'), '?');
  return 'MAK_CASE ${jsonEncode({'id': c.id, 'name': c.name, 'result': r.result, 'why': why.length > 400 ? '${why.substring(0, 400)}...' : why, 'ms': r.time.inMilliseconds})}';
}

/// Runs every case, for an app with no test framework. [say] gets the lines.
Future<void> runCases(CaseHost host, void Function(String line) say) async {
  say(announcement);
  for (final c in cases) {
    say(caseLine(c, await runCase(c, host)));
  }
  say('MAK_CASES_END');
}

/// Skips the case on a libmpv before libmpv-r[release]. One that should
/// have the fix and has not is a skip the release gate does not expect.
Future<void> _needs(CaseRun run, int release) async {
  final player = await run.player();
  final version = await player.getRawProperty('mpv-version') ?? '';
  await player.dispose();
  final found = RegExp(r'\+r(\d+)').firstMatch(version)?.group(1);
  if (found != null && int.parse(found) < release) {
    throw CaseSkipped('needs libmpv-r$release, this is r$found');
  }
}
