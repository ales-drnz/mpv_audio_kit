// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

/// The `dart` processes the tests start.
///
/// A `dart` run inside the package root first runs the build hooks of the
/// package and rewrites `.dart_tool/native_assets.yaml`, which its compiler
/// then reads. Two such runs at once, from test files running in parallel,
/// can read the file while the other writes it: the run then ends with exit
/// 254 and "File not formatted as yaml" (Test (Linux) of the 0.8.0 push).
/// [runOutsidePackage] keeps a run out of the root, for a script that needs
/// no native asset. [withPackageDartLock] takes turns, for one that does.
library;

import 'dart:convert';
import 'dart:io';

import 'dart_probe.dart' show dartExecutable;

/// The package root, which the tests run in.
final String packageRoot = Directory.current.path;

/// Runs [script], a path relative to the package root or absolute, with
/// [args], in a `dart` process started outside the package root: it runs
/// no build hook and reads no native asset. The packages still resolve
/// through the package config of the root.
Future<ProcessResult> runOutsidePackage(
  String script, {
  List<String> args = const [],
  Map<String, String>? environment,
}) {
  final path = File(script).isAbsolute ? script : '$packageRoot/$script';
  final dart = dartExecutable();
  return Process.run(
    dart,
    ['--packages=$packageRoot/.dart_tool/package_config.json', path, ...args],
    workingDirectory: Directory.systemTemp.path,
    environment: environment,
    // dart.bat when the SDK is the one on PATH.
    runInShell: Platform.isWindows && dart == 'dart',
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
}

/// Runs [body] while no other test process runs a `dart` of the package
/// root through this lock, so no two of them rewrite and read
/// `.dart_tool/native_assets.yaml` at once.
Future<T> withPackageDartLock<T>(Future<T> Function() body) async {
  final file = File('$packageRoot/.dart_tool/mak_test_dart.lock')
    ..createSync(recursive: true);
  final lock = await file.open(mode: FileMode.append);
  try {
    await lock.lock(FileLock.blockingExclusive);
    return await body();
  } finally {
    await lock.close();
  }
}
