// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

// The cases as the page of a browser, built with dart2js as an app is:
// scripts/ci/cases_browser.sh. The address has the server of the cases, and
// each line goes to the server of the page, since not every browser hands
// over its console.

import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter/widgets.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';

import 'cases.dart';
import 'host_web.dart';

@JS('fetch')
external JSPromise<JSAny?> _fetch(JSString url, JSObject init);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ColoredBox(color: Color(0xFF000000)));
  MpvAudioKit.ensureInitialized();
  var posts = Future<void>.value();
  void say(String line) => posts = posts.then((_) async {
    final init = JSObject()
      ..['method'] = 'POST'.toJS
      ..['body'] = line.toJS;
    await _fetch('mak-result'.toJS, init).toDart;
  });
  await runCases(
    WebCaseHost(
      server: Uri.base.queryParameters['server']!,
      fixtures: Uri.base.resolve('assets/assets/fixtures').toString(),
    ),
    say,
  );
  await posts;
}
