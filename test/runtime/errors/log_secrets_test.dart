// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

// The credentials of a source stay out of the logs and the errors of the
// player, at every level, with the lines the shipped libmpv writes.
@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';

import '../../_helpers/setter_test_helpers.dart';

void main() {
  final fixture = defaultFixturePath();
  runtimeSuite(fixturePath: fixture, () {
    late HttpServer server;
    setUpAll(() async {
      final bytes = File(fixture).readAsBytesSync();
      server = await HttpServer.bind('127.0.0.1', 0);
      server.listen((request) async {
        final response = request.response;
        switch (request.uri.path) {
          case '/ok.wav':
            response.contentLength = bytes.length;
            response.add(bytes);
          case '/list.m3u8':
            response.headers.set(
              'content-type',
              'application/vnd.apple.mpegurl',
            );
            response.write(
              '#EXTM3U\n#EXT-X-TARGETDURATION:4\n#EXTINF:4,\n'
              '/none.ts?api_key=SECRET\n#EXT-X-ENDLIST\n',
            );
          case '/moved':
            response.statusCode = 302;
            response.headers.set('location', '/none?api_key=SECRET');
          default:
            response.statusCode = 404;
        }
        await response.close();
      });
    });
    tearDownAll(() => server.close(force: true));

    for (final level in [LogLevel.warn, LogLevel.trace]) {
      test('no credential at ${level.name}', () async {
        final player = await buildPlayer();
        addTearDown(player.dispose);
        final seen = <String>[];
        player.stream.log.listen((e) => seen.add(e.text));
        player.stream.internalLog.listen((e) => seen.add(e.text));
        player.stream.error.listen((e) => seen.add('$e ${e.message}'));
        player.setLogLevel(level);
        await player.setNetworkRecovery(NetworkRecovery.off);
        final host = 'http://me:SECRET@127.0.0.1:${server.port}';
        for (final url in [
          '$host/ok.wav?api_key=SECRET',
          '$host/none?api_key=SECRET&p=SECRET',
          '$host/list.m3u8?api_key=SECRET',
          '$host/moved?SECRET',
          'smb2://me:SECRET@127.0.0.1:9/share/a.flac',
          'none://me:SECRET@host/a?t=SECRET',
        ]) {
          await player.open(
            Media(
              url,
              httpHeaders: const {
                'Authorization': 'Bearer SECRET',
                'X-Plex-Token': 'SECRET',
              },
            ),
          );
          await Future<void>.delayed(const Duration(milliseconds: 700));
        }
        expect(seen.where((l) => l.contains('REDACTED')), isNotEmpty);
        expect(seen.where((l) => l.contains('SECRET')), isEmpty);
      });
    }
  });
}
