// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

// The timeline of RangeHttpServer: what the server did, in order, which
// the network tests read a recovery from.

import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';

import '../../_helpers/range_http_server.dart';
import '../../_helpers/wait_until.dart';

void main() {
  final file = Uint8List.fromList(List.generate(100000, (i) => i & 0xff));
  late RangeHttpServer server;
  late HttpClient client;

  setUp(() async {
    server = await RangeHttpServer.start({'a.bin': file});
    client = HttpClient();
  });

  tearDown(() async {
    client.close(force: true);
    await server.close();
  });

  // Reads the body of a GET of a.bin, from [from] when given; the bytes
  // that came, or -1 when the connection broke.
  Future<int> get({int? from}) async {
    try {
      final request = await client.getUrl(Uri.parse(server.url('a.bin')));
      if (from != null) request.headers.set('range', 'bytes=$from-');
      final response = await request.close();
      var n = 0;
      await for (final chunk in response) {
        n += chunk.length;
      }
      return n;
    } on IOException {
      return -1;
    }
  }

  List<String> kinds() => [
    for (final e in server.timeline)
      '${e.kind.name}${e.request == null ? '' : ' #${e.request}'}',
  ];

  test('a whole answer and a range', () async {
    expect(await get(), file.length);
    expect(await get(from: 1000), file.length - 1000);
    await waitUntil(() => kinds().contains('completed #1'));
    expect(kinds(), [
      'requested #0',
      'answered #0',
      'completed #0',
      'requested #1',
      'answered #1',
      'completed #1',
    ]);
    final answers = server.timeline.where(
      (e) => e.kind == ServerEventKind.answered,
    );
    expect(answers.map((e) => e.status), [200, 206]);
    expect(server.timeline.last.bytes, file.length - 1000);
  });

  test(
    'a cut, the server down, a refused reconnect, then the resume',
    () async {
      server
        ..dropAfterBytes = 40000
        ..outageAfterDrop = true;
      expect(await get(), lessThan(file.length));
      expect(await get(from: 40000), -1);
      server.comeBack();
      expect(await get(from: 40000), file.length - 40000);
      // The server notes the completion once its socket has flushed, which
      // can be after the client read the last byte (seen on Windows).
      await waitUntil(
        () => kinds().contains('completed #1'),
        reason: server.describeTimeline(),
      );
      expect(kinds(), [
        'requested #0',
        'answered #0',
        'cut #0',
        'down',
        'refused',
        'up',
        'requested #1',
        'answered #1',
        'completed #1',
      ], reason: server.describeTimeline());
      final cut = server.timeline.firstWhere(
        (e) => e.kind == ServerEventKind.cut,
      );
      expect(cut.bytes, 40000);
    },
  );

  // A file of two chunks came at once: the pace began after the first one.
  test('a slow server is slow from its first byte', () async {
    await server.close();
    server = await RangeHttpServer.start({
      'a.bin': Uint8List(16680),
    }, bytesPerSecond: 40000);
    final clock = Stopwatch()..start();
    expect(await get(), 16680);
    expect(clock.elapsedMilliseconds, greaterThan(350));
  });

  test('the times only go forward', () async {
    await get();
    await get(from: 10);
    final times = [for (final e in server.timeline) e.at];
    expect(times, orderedEquals([...times]..sort()));
  });
}
