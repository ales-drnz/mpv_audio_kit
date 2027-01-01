// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

// The server of the pages (test/web/coi_server.dart) goes on answering while
// a browser leaves one answer half read.

@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../web/coi_server.dart';

void main() {
  test('an answer nobody reads holds no other one', () async {
    final root = Directory.systemTemp.createTempSync('coi_server');
    addTearDown(() => root.deleteSync(recursive: true));
    // More than the buffers of a socket take.
    File('${root.path}/big.wasm').writeAsBytesSync(List.filled(32 << 20, 0));
    File('${root.path}/index.html').writeAsStringSync('page');
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    serve(server, root.path);

    final stuck = await Socket.connect('127.0.0.1', server.port);
    addTearDown(stuck.destroy);
    final sub = stuck.listen((_) {}, onError: (Object _) {});
    stuck.write('GET /big.wasm HTTP/1.1\r\nHost: a\r\n\r\n');
    addTearDown(sub.cancel);
    sub.pause();
    await Future<void>.delayed(const Duration(milliseconds: 200));

    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    final reply = await client
        .get('127.0.0.1', server.port, '/')
        .then((request) => request.close())
        .timeout(const Duration(seconds: 10));
    expect(reply.statusCode, 200);
  });
}
