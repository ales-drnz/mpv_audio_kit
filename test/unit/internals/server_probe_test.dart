// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

// The probe that tells whether the server of a new address can be reached.
@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mpv_audio_kit/src/internals/sources/server_probe_io.dart';

void main() {
  test('a server that listens is reached, with no request sent', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    final received = server.first.then(
      (socket) => socket.fold<int>(0, (n, bytes) => n + bytes.length),
    );
    expect(await canReachServer('http://127.0.0.1:${server.port}/a'), isTrue);
    expect(await received, 0);
  });

  test('one that no longer listens is not', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final url = 'http://127.0.0.1:${server.port}/a';
    await server.close();
    expect(await canReachServer(url), isFalse);
    // Only the proxy knows.
    expect(await canReachServer(url, proxy: 'http://proxy:1'), isTrue);
  });

  test('what has no server to ask counts as reached', () async {
    for (final url in [
      '/music/a.flac',
      'content://media/1',
      'other://host/a',
    ]) {
      expect(await canReachServer(url), isTrue, reason: url);
    }
  });
}
