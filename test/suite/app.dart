// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

// The suite inside an app (scripts/ci/suite_app.py): it gives the test files
// what they find under `flutter test`, and runs them.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:mpv_audio_kit/src/internals/library/orphan_handle_tracker.dart';

import 'runner.dart';

/// The binding the files find when they ask for one. The one they would make
/// answers every HTTP request with 400.
final class _Binding extends LiveTestWidgetsFlutterBinding {
  @override
  bool get overrideHttpClient => false;
}

/// Runs [files] and leaves. The events of the runner go to the host and port
/// of the define MAK_SUITE, where scripts/ci/suite_run.py says which test the
/// process before this one started last.
Future<void> suiteApp(List<SuiteFile> files) async {
  final to = Uri.parse('tcp://${const String.fromEnvironment('MAK_SUITE')}');
  final host = await Socket.connect(to.host, to.port);
  host.setOption(SocketOption.tcpNoDelay, true);
  final said = StreamIterator(
    host
        .cast<List<int>>()
        .transform(utf8.decoder)
        .transform(const LineSplitter()),
  );
  await said.moveNext();
  _Binding();
  await _unpack();
  await runSuite([for (final file in files) _inApp(file)], (event) {
    host.writeln(jsonEncode(event));
    return host.flush();
  }, after: int.parse(said.current));
  await host.close();
  exit(0);
}

/// The files of the kit that tests open, from the assets to a folder that
/// becomes the current one.
Future<void> _unpack() async {
  final root = Directory('${Directory.systemTemp.path}/mak_suite');
  if (root.existsSync()) root.deleteSync(recursive: true);
  const prefix = 'assets/suite/';
  final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
  for (final asset in manifest.listAssets()) {
    if (!asset.startsWith(prefix)) continue;
    final bytes = await rootBundle.load(asset);
    File('${root.path}/${asset.substring(prefix.length)}')
      ..createSync(recursive: true)
      ..writeAsBytesSync(Uint8List.sublistView(bytes));
  }
  Directory.current = root;
  // mpv completes a relative path with PWD when there is one (mp_getcwd): the
  // folder of the shell that started the app.
  ProcessEnvironment.native().set('PWD', Directory.current.path);
}

/// [file] on the platform `flutter test` gives on every host, and with the
/// kit initialized as its suites do, whichever file is the first.
SuiteFile _inApp(SuiteFile file) => SuiteFile(
  file.path,
  () {
    void platform() => debugDefaultTargetPlatformOverride = .android;
    setUpAll(() {
      platform();
      if (!file.alone) MpvAudioKit.ensureInitialized(hotRestartCleanup: false);
    });
    setUp(platform);
    file.main();
  },
  timeout: file.timeout,
  alone: file.alone,
);
