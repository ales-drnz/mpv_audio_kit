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

import 'package:test/test.dart' show setUpAll, tearDownAll;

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

/// [runOutsidePackage] of [script] compiled to a kernel file first, once
/// for each script of a test file: from its source, every start compiles it
/// again, about a second each. hook_ios_version_test runs the hook from
/// its source, as the build does.
Future<ProcessResult> runCompiled(
  String script, {
  List<String> args = const [],
  Map<String, String>? environment,
}) async => runOutsidePackage(
  await (_kernels[script] ??= _compile(script)),
  args: args,
  environment: environment,
);

final Map<String, Future<String>> _kernels = {};
Directory? _kernelDir;

/// The directory of the kernels of [runCompiled], for the tests of the file:
/// call it first in its `main`.
void useCompiledScripts() {
  setUpAll(
    () => _kernelDir = Directory.systemTemp.createTempSync(
      'mpv_audio_kit_kernel_',
    ),
  );
  tearDownAll(() => _kernelDir?.deleteSync(recursive: true));
}

Future<String> _compile(String script) async {
  final kernel = '${_kernelDir!.path}/${script.split('/').last}.dill';
  final dart = dartExecutable();
  final run = await Process.run(dart, [
    'compile',
    'kernel',
    '--packages=$packageRoot/.dart_tool/package_config.json',
    '-o',
    kernel,
    '$packageRoot/$script',
  ], runInShell: Platform.isWindows && dart == 'dart');
  if (run.exitCode != 0) {
    throw StateError('$script does not compile:\n${run.stdout}${run.stderr}');
  }
  return kernel;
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
