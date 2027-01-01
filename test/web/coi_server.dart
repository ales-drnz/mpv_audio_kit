// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.
//
// Serves a directory on loopback with COOP and COEP on every response, as
// a host of a cross-origin isolated app must, for dart2js_smoke.sh and
// scripts/ci/cases_browser.sh. A POST to /mak-result is the page's outcome:
// its body goes to stdout. Beside it, on a port of its own, the server of the
// cases (test/_helpers/cases/case_server.dart).
//
//   dart run test/web/coi_server.dart <directory>
//
// Prints `MAK_WEB_CASES=<base URL>` of that one and `MAK_COI=<base URL>` of
// this one once they listen, then `MAK_RESULT <body>` for
// each outcome, and serves until killed.

import 'dart:convert';
import 'dart:io';

import '../_helpers/cases/case_server.dart';

const _types = {
  'html': 'text/html',
  'js': 'text/javascript',
  'mjs': 'text/javascript',
  'wasm': 'application/wasm',
  'json': 'application/json',
  'wav': 'audio/wav',
  'flac': 'audio/flac',
};

Future<void> main(List<String> args) async {
  final root = Directory(args.single).absolute.path;
  final fragments = File.fromUri(
    Platform.script.resolve('../fixtures/fragments_8s.mp4'),
  );
  final cases = await CaseServer.start(fragments.readAsBytesSync());
  stdout.writeln('MAK_WEB_CASES=${cases.url}');
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  stdout.writeln('MAK_COI=http://127.0.0.1:${server.port}/');
  serve(server, root);
}

/// Answers each request of [server] with the files of [root], on its own: a
/// browser may leave one answer half read and ask for something else.
void serve(HttpServer server, String root) => server.listen(
  // A page that goes away breaks its answers.
  (request) => _answer(request, root).catchError((Object _) {}),
);

Future<void> _answer(HttpRequest request, String root) async {
  final response = request.response
    ..headers.set('Cross-Origin-Opener-Policy', 'same-origin')
    ..headers.set('Cross-Origin-Embedder-Policy', 'require-corp')
    ..headers.set('Cross-Origin-Resource-Policy', 'same-origin');
  var path = Uri.decodeComponent(request.uri.path);
  if (request.method == 'POST' && path == '/mak-result') {
    final body = await utf8.decoder.bind(request).join();
    stdout.writeln('MAK_RESULT ${body.replaceAll('\n', ' ')}');
    return response.close();
  }
  if (path.endsWith('/')) path += 'index.html';
  final file = File('$root$path');
  if (path.contains('..') || !file.existsSync()) {
    response.statusCode = 404;
  } else {
    final ext = path.substring(path.lastIndexOf('.') + 1);
    response.headers.contentType = ContentType.parse(
      _types[ext] ?? 'application/octet-stream',
    );
    response.headers.contentLength = file.lengthSync();
    if (request.method != 'HEAD') await response.addStream(file.openRead());
  }
  await response.close();
}
