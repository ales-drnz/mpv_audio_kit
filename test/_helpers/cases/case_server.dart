// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

// The server of the network cases: sources that stop in the middle of a
// track, a live one, and the same over HTTPS. It needs dart:io and the bytes
// of fragments_8s.mp4 only, so the app under test starts it itself, on a
// phone or a TV, and test/web/net_server.dart serves the same paths to a
// browser. What it answers depends on the path
// alone, but for the live list, so no case waits for a moment to change
// something.
//
//   /hls/<n>/a.m3u8    eight segments of a second; from <n> on they answer
//                      404. With 8 all are there.
//   /cut/<status>/<f>  a WAV file of 8 s that breaks in the middle, and
//                      then answers <status>; with 0 it hangs up.
//   /file/<seconds>/<f>  a WAV file, whole.
//   /live/<name>/a.m3u8  the segments as a live broadcast: three of them,
//                      one more at each request, and the end after the last.
//   /event/<name>/a.m3u8  the same, of the type EVENT.

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

const goneSegments = 8;

/// The initialization part and the one-second fragments of an MP4 [file],
/// each fragment a `moof` box and what follows it.
List<Uint8List> mp4Fragments(Uint8List file) {
  final cuts = <int>[0];
  for (var i = 0; i < file.length;) {
    final size = ByteData.sublistView(file, i).getUint32(0);
    if (String.fromCharCodes(file, i + 4, i + 8) == 'moof') cuts.add(i);
    i += size;
  }
  cuts.add(file.length);
  return [
    for (var i = 0; i + 1 < cuts.length; i++)
      Uint8List.sublistView(file, cuts[i], cuts[i + 1]),
  ];
}

/// The HLS playlist of [goneSegments] such fragments, `0.m4s` on.
String hlsPlaylist({
  bool ended = true,
  String? type = 'VOD',
  int segments = goneSegments,
}) =>
    '#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:2\n'
    '#EXT-X-MEDIA-SEQUENCE:0\n'
    '${type == null ? '' : '#EXT-X-PLAYLIST-TYPE:$type\n'}#EXT-X-MAP:URI="init.mp4"\n'
    '${[for (var i = 0; i < segments; i++) '#EXTINF:1.0,\n$i.m4s\n'].join()}'
    '${ended ? '#EXT-X-ENDLIST\n' : ''}';

/// The answers of the server, for the [fragments] of fragments_8s.mp4.
final class CaseServer {
  CaseServer(Uint8List fragments) : _parts = mp4Fragments(fragments);

  /// Starts a server of its own on loopback, over HTTPS with [tls].
  static Future<CaseServer> start(
    Uint8List fragments, {
    SecurityContext? tls,
  }) async {
    final server = CaseServer(fragments);
    final local = InternetAddress.loopbackIPv4;
    final http = tls == null
        ? await HttpServer.bind(local, 0)
        : await HttpServer.bindSecure(local, 0, tls);
    server._scheme = tls == null ? 'http' : 'https';
    http.listen((r) => server.answer(r).catchError((Object _) {}));
    server._http = http;
    return server;
  }

  final List<Uint8List> _parts;
  final Map<String, int> _lists = {};
  String _scheme = 'http';
  HttpServer? _http;

  /// The address of a server that [start] made.
  String get url => '$_scheme://127.0.0.1:${_http!.port}';

  Future<void> close() async => _http?.close(force: true);

  Future<void> answer(HttpRequest request) async {
    final reply = request.response;
    // A page is on another port, so another origin.
    reply.headers
      ..set('Access-Control-Allow-Origin', '*')
      ..set('Access-Control-Allow-Headers', '*');
    switch (request.uri.pathSegments) {
      case _ when request.method == 'OPTIONS':
        break;
      case ['hls', final from, final name]:
        _send(
          reply,
          name == 'a.m3u8'
              ? _text(hlsPlaylist())
              : _part(name, int.parse(from)),
        );
      case [('live' || 'event') && final kind, final broadcast, final name]:
        _send(reply, name == 'a.m3u8' ? _live(kind, broadcast) : _part(name));
      case ['cut', final status, _]:
        return _file(request, 8, thenStatus: int.parse(status));
      case ['file', final seconds, _]:
        return _file(request, int.parse(seconds));
      default:
        reply.statusCode = 404;
    }
    await reply.close();
  }

  void _send(HttpResponse reply, Uint8List? body) {
    if (body == null) {
      reply.statusCode = 404;
      return;
    }
    reply.headers.contentType = ContentType.binary;
    reply
      ..contentLength = body.length
      ..add(body);
  }

  Uint8List _live(String kind, String broadcast) {
    final segments = math.min((_lists[broadcast] ?? 2) + 1, goneSegments);
    final ended = _lists[broadcast] == goneSegments;
    _lists[broadcast] = segments;
    return _text(
      hlsPlaylist(
        ended: ended,
        type: kind == 'event' ? 'EVENT' : null,
        segments: segments,
      ),
    );
  }

  static Uint8List _text(String s) => Uint8List.fromList(s.codeUnits);

  Uint8List? _part(String name, [int missingFrom = goneSegments]) {
    if (name == 'init.mp4') return _parts.first;
    final n = int.parse(name.split('.').first);
    return n < missingFrom ? _parts[n + 1] : null;
  }

  Future<void> _file(
    HttpRequest request,
    int seconds, {
    int? thenStatus,
  }) async {
    final reply = request.response;
    final body = _wav(seconds);
    final range = request.headers.value('range');
    final from = RegExp(r'bytes=(\d+)-').firstMatch(range ?? '')?.group(1);
    final start = int.parse(from ?? '0');
    // The first read gets a half, and every read after it is refused.
    if (thenStatus != null && start > 0) {
      if (thenStatus == 0) {
        (await reply.detachSocket(writeHeaders: false)).destroy();
        return;
      }
      reply.statusCode = thenStatus;
      await reply.close();
      return;
    }
    reply
      ..statusCode = range == null ? 200 : 206
      ..contentLength = body.length - start;
    reply.headers
      ..contentType = ContentType('audio', 'wav')
      ..set('Accept-Ranges', 'bytes');
    if (range != null) {
      reply.headers.set(
        'Content-Range',
        'bytes $start-${body.length - 1}/${body.length}',
      );
    }
    if (thenStatus == null) {
      reply.add(Uint8List.sublistView(body, start));
      await reply.close();
      return;
    }
    final socket = await reply.detachSocket();
    socket.add(Uint8List.sublistView(body, 0, body.length ~/ 2));
    await socket.flush();
    // Chrome drops what the page has not read yet of a body that breaks.
    await Future<void>.delayed(const Duration(seconds: 2));
    socket.destroy();
  }
}

/// [seconds] of silence, mono 16-bit at 24 kHz.
Uint8List _wav(int seconds) {
  const rate = 24000;
  final data = rate * 2 * seconds;
  final out = Uint8List(44 + data);
  final header = ByteData.sublistView(out)
    ..setUint32(4, 36 + data, Endian.little)
    ..setUint32(16, 16, Endian.little)
    ..setUint16(20, 1, Endian.little)
    ..setUint16(22, 1, Endian.little)
    ..setUint32(24, rate, Endian.little)
    ..setUint32(28, rate * 2, Endian.little)
    ..setUint16(32, 2, Endian.little)
    ..setUint16(34, 16, Endian.little)
    ..setUint32(40, data, Endian.little);
  assert(header.lengthInBytes == out.length);
  out
    ..setAll(0, 'RIFF'.codeUnits)
    ..setAll(8, 'WAVEfmt '.codeUnits)
    ..setAll(36, 'data'.codeUnits);
  return out;
}
