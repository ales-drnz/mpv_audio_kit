// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.
//
// A loopback HTTP/1.1 server for the network runtime tests. It serves
// in-memory files with byte-range support and logs every request, so a
// test can count how many times mpv (or the analysis beside it) opened a
// URL and how much it downloaded. It runs on raw sockets rather than
// `HttpServer` to control what reaches the wire: a body cut after N
// bytes, a chunked body with no length, a throttled body.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// How [RangeHttpServer] answers a request.
enum ServeMode {
  /// `Accept-Ranges: bytes` and a `Content-Length`; a `Range` request is
  /// answered with 206 and its `Content-Range`.
  ranges,

  /// Byte ranges as in [ranges], but the total size is hidden: no
  /// `Content-Length`, the end of the body marked by closing the
  /// connection, a read from the start answered with 200 and a later range
  /// with 206 and a `Content-Range` ending in `/*`.
  rangesUnknownSize,

  /// 200 with a chunked body, no `Content-Length` and no `Accept-Ranges`;
  /// a `Range` header is ignored, as by a server streaming a transcode.
  chunked,

  /// 200 from the first byte with a `Content-Length` and no
  /// `Accept-Ranges`; a `Range` header is ignored, as by a server without
  /// range support.
  noRanges,

  /// 200 from the first byte with no `Content-Length`, no `Accept-Ranges`
  /// and no chunked encoding: the end of the body is marked by closing the
  /// connection, as by an HTTP/1.0 server.
  closeDelimited,
}

/// One request [RangeHttpServer] received.
final class ServedRequest {
  ServedRequest._(
    this.method,
    this.path,
    this.range,
    this.at,
    this.headers,
    this._note,
  );

  final void Function(ServedRequest request, ServerEventKind kind) _note;

  /// `GET`, `HEAD`, ...
  final String method;

  /// The request target, e.g. `/track.wav`.
  final String path;

  /// The raw `Range` header, or `null` when the request had none.
  final String? range;

  /// When the request arrived.
  final DateTime at;

  /// The request headers, with lowercase names.
  final Map<String, String> headers;

  /// The status the server answered with.
  int get status => _status;
  set status(int value) {
    _status = value;
    _note(this, ServerEventKind.answered);
  }

  int _status = 0;

  /// The first byte of the file the answer started from.
  int start = 0;

  /// Body bytes written to the socket (they may still sit in a kernel
  /// buffer when the client hangs up).
  int bytesSent = 0;

  /// The whole answer was written.
  bool get completed => _completed;
  set completed(bool value) {
    _completed = value;
    if (value) _note(this, ServerEventKind.completed);
  }

  bool _completed = false;

  /// The server cut the body on purpose ([RangeHttpServer.dropAfterBytes]).
  bool get dropped => _dropped;
  set dropped(bool value) {
    _dropped = value;
    if (value) _note(this, ServerEventKind.cut);
  }

  bool _dropped = false;

  /// The client went away before the body was complete.
  bool get aborted => _aborted;
  set aborted(bool value) {
    _aborted = value;
    if (value) _note(this, ServerEventKind.aborted);
  }

  bool _aborted = false;

  @override
  String toString() =>
      '$method $path range=${range ?? '-'} -> $status from $start, '
      '$bytesSent B${completed ? '' : ' (incomplete)'}'
      '${dropped ? ' dropped' : ''}${aborted ? ' aborted' : ''}';
}

/// What a [ServerEvent] tells.
enum ServerEventKind {
  /// A request arrived.
  requested,

  /// Its status was decided: [ServerEvent.status].
  answered,

  /// Its whole answer was written.
  completed,

  /// The server cut its body on purpose: [ServerEvent.bytes] went out.
  cut,

  /// The client went away before the body was complete.
  aborted,

  /// A connection was closed unanswered: the server was down.
  refused,

  /// The server went down, after a cut or by [RangeHttpServer.goDown].
  down,

  /// The server came back ([RangeHttpServer.comeBack]).
  up,
}

/// One thing the server did, at [at] from its start on a monotonic clock.
/// [request] is the index of the request in arrival order, `null` for the
/// events of the server itself.
final class ServerEvent {
  ServerEvent._(
    this.at,
    this.kind,
    this.request,
    this.path,
    this.status,
    this.bytes,
  );

  /// When, from the start of the server.
  final Duration at;

  /// What happened.
  final ServerEventKind kind;

  /// The request it belongs to, by arrival order.
  final int? request;

  /// The path of that request.
  final String? path;

  /// Its status, once answered.
  final int? status;

  /// Its body bytes sent so far.
  final int? bytes;

  @override
  String toString() =>
      '${at.inMilliseconds} ms ${kind.name}'
      '${request == null ? '' : ' #$request $path'}'
      '${kind == ServerEventKind.answered ? ' $status' : ''}'
      '${kind == ServerEventKind.cut || kind == ServerEventKind.aborted || kind == ServerEventKind.completed ? ' $bytes B' : ''}';
}

/// SO_SNDBUF of Linux.
const _soSndbuf = 7;

/// A loopback server for in-memory files. See the file comment.
final class RangeHttpServer {
  RangeHttpServer._(this._socket, this._files, this.mode)
    : _port = _socket.port;

  ServerSocket _socket;
  final Map<String, Uint8List> _files;

  /// How every request is answered.
  ServeMode mode;

  /// Body bytes per second for every answer, or `null` for no limit. Read
  /// on each chunk, so a test can lift it while a body is being sent.
  int? bytesPerSecond;

  /// The send buffer of every connection from now on, in bytes, or `null`
  /// for the one of the system, which takes megabytes a client never reads.
  /// With a small one and [bytesPerSecond], [ServedRequest.bytesSent] is
  /// near what the client got. Linux only.
  int? sendBuffer;

  /// When set, the next GET has its connection closed after this many body
  /// bytes; the GETs after it are served in full.
  int? dropAfterBytes;

  /// When set, the first GET whose body reaches this byte of the file has
  /// its connection closed there, whatever offset it started from: a cut
  /// at a point of the file, not of a request (the open of a WAV reads a
  /// first block and seeks back, so its first GET never gets that far).
  /// What follows a [dropAfterBytes] cut follows this one too. With no
  /// [bytesPerSecond] a GET the client left can reach it in the socket
  /// buffers.
  int? cutAtOffset;

  /// After a [dropAfterBytes] cut, answer 503 to every GET that tries to
  /// resume the body from where it was cut, so the client cannot complete
  /// that download; a GET from anywhere else is served.
  bool refuseResume = false;

  /// When set, every request waits for it before it is answered, so a test
  /// can keep mpv's open from completing until it has done something during
  /// the load. The requests are logged as they arrive.
  Future<void>? hold;

  /// After a [dropAfterBytes] cut, every connection is closed as soon as it
  /// is accepted for this long, as by a server that went down: the client
  /// gets a network error, not an HTTP answer.
  Duration? downAfterDrop;

  /// After a [dropAfterBytes] cut, every connection is closed as soon as it
  /// is accepted until [comeBack], as by a server that went down and stays
  /// down: no request after the cut gets an answer, from any offset.
  bool outageAfterDrop = false;

  /// After a [dropAfterBytes] cut, every connection is accepted and never
  /// answered until [comeBack], as by a host that drops the packets.
  bool blackholeAfterDrop = false;

  /// After a [dropAfterBytes] cut, every GET, from any offset, is answered
  /// with this status, an empty body and [retryAfter], until [comeBack]: a
  /// signed URL that expired (403), a file removed (404), a server that
  /// sheds load (503).
  int? statusAfterDrop;

  /// The next GET of each path here is answered with that status and an
  /// empty body; the GETs after it are served.
  final Map<String, int> statusOnce = {};

  /// Called when the next GET of each path here comes, before its answer.
  final Map<String, void Function()> onceAsked = {};

  /// The next GET of each path here has its connection closed after that
  /// many body bytes; the GETs after it are served in full.
  final Map<String, int> cutOnce = {};

  /// The cut of the path here (a key of [cutOnce]) waits until a GET of the
  /// path it maps to was answered in full: the segment a client reads ahead
  /// is then always there before the server goes, not when the two happen to
  /// fall in that order.
  final Map<String, String> cutAfterGet = {};

  /// The next GETs of each path here are answered with these statuses, one
  /// each, in order, and an empty body; the GETs after them are served.
  final Map<String, List<int>> statuses = {};

  /// A `Retry-After` value sent with every status from [statuses].
  String? retryAfter;

  /// Every GET of these paths is answered 200 with an HTML login page, as
  /// by a captive portal, until the path is removed.
  final Set<String> captive = {};

  /// Every connection is accepted and never answered until [comeBack], as
  /// by a host that drops the packets: the client waits for its timeout.
  bool blackhole = false;

  /// Answer with `HTTP/1.0` in the status line instead of `HTTP/1.1`.
  bool http10 = false;

  /// With [ServeMode.chunked], a cut ([dropAfterBytes], [cutOnce]) closes
  /// the connection inside a chunk, which announced more bytes than came,
  /// instead of after the last whole chunk.
  bool cutInsideChunk = false;

  /// Connections closed unanswered while the server was down
  /// ([downAfterDrop], [outageAfterDrop]).
  int refused = 0;

  int? _cutAt;
  DateTime? _downUntil;
  bool _outage = false;
  int? _status;

  final List<ServedRequest> _requests = [];
  final Stopwatch _clock = Stopwatch()..start();
  final List<ServerEvent> _timeline = [];

  /// Everything the server did, in order: the requests and what came of
  /// each, the refused connections, the down times. A test reads the
  /// order of a recovery from it (a cut, the server down, a refused
  /// reconnect, the resume from the cut).
  List<ServerEvent> get timeline => List.unmodifiable(_timeline);

  /// The [timeline] as text, one event a line, for failure messages.
  String describeTimeline() =>
      _timeline.isEmpty ? '(nothing)' : _timeline.map((e) => '  $e').join('\n');

  void _event(ServerEventKind kind, [ServedRequest? request]) {
    _timeline.add(
      ServerEvent._(
        _clock.elapsed,
        kind,
        request == null ? null : _requests.indexOf(request),
        request?.path,
        request?.status,
        request?.bytesSent,
      ),
    );
  }

  final Set<Socket> _open = {};

  /// The GET requests for [path], in arrival order.
  List<ServedRequest> gets(String path) =>
      _requests.where((r) => r.method == 'GET' && r.path == path).toList();

  /// The body bytes sent for [path] across all its requests.
  int bytesSent(String path) => _requests
      .where((r) => r.path == path)
      .fold(0, (sum, r) => sum + r.bytesSent);

  /// A readable dump of the log, for failure messages.
  String describe() =>
      '${_requests.isEmpty ? '(no requests)' : _requests.map((r) => '  $r').join('\n')}'
      '${refused > 0 ? '\n  $refused connections refused' : ''}';

  /// Starts a server for [files], keyed by name (served at `/<name>`).
  static Future<RangeHttpServer> start(
    Map<String, Uint8List> files, {
    ServeMode mode = ServeMode.ranges,
    int? bytesPerSecond,
    int? dropAfterBytes,
  }) async {
    final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final server = RangeHttpServer._(socket, files, mode)
      ..bytesPerSecond = bytesPerSecond
      ..dropAfterBytes = dropAfterBytes;
    socket.listen(server._accept);
    return server;
  }

  /// Closes every connection unanswered for [time] from now, as
  /// [downAfterDrop] does after a cut.
  void goDown(Duration time) {
    _downUntil = DateTime.now().add(time);
    _event(ServerEventKind.down);
  }

  /// Ends a down time ([goDown], [downAfterDrop], [outageAfterDrop]): the
  /// next connection is answered.
  void comeBack() {
    _outage = false;
    _status = null;
    blackhole = false;
    _downUntil = null;
    _event(ServerEventKind.up);
  }

  /// Closes every open connection at once, as a network that went away
  /// does to a download in flight.
  Future<void> closeOpenConnections() async {
    for (final s in _open.toList()) {
      s.destroy();
    }
    _open.clear();
    _event(ServerEventKind.down);
  }

  /// Closes the listening socket, so every connection is refused by the
  /// system (ECONNREFUSED) until [listenAgain].
  Future<void> stopListening() async {
    await _socket.close();
    _event(ServerEventKind.down);
  }

  /// Listens again on the port [stopListening] closed.
  Future<void> listenAgain() async {
    _socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, _port);
    _socket.listen(_accept);
    _event(ServerEventKind.up);
  }

  final int _port;

  /// The URL of the file served as [name].
  String url(String name) => 'http://127.0.0.1:$_port/$name';

  /// Stops accepting connections and closes the open ones.
  Future<void> close() async {
    await _socket.close();
    for (final s in _open.toList()) {
      s.destroy();
    }
    _open.clear();
  }

  void _accept(Socket client) {
    if (blackhole) {
      _open.add(client);
      _event(ServerEventKind.refused);
      client.listen((_) {}, onError: (_) {}, cancelOnError: true);
      return;
    }
    final down = _downUntil;
    if (_outage || (down != null && DateTime.now().isBefore(down))) {
      refused++;
      _event(ServerEventKind.refused);
      client.destroy();
      return;
    }
    _open.add(client);
    if (sendBuffer case final size?) {
      client.setRawOption(
        RawSocketOption.fromInt(RawSocketOption.levelSocket, _soSndbuf, size),
      );
    }
    final head = BytesBuilder(copy: false);
    var handled = false;
    var gone = false;
    final goneSignal = Completer<void>();
    void markGone() {
      gone = true;
      if (!goneSignal.isCompleted) goneSignal.complete();
      _open.remove(client);
    }

    client.listen(
      (data) {
        if (handled) return;
        head.add(data);
        final bytes = head.toBytes();
        final end = _headerEnd(bytes);
        if (end < 0) return;
        handled = true;
        final text = latin1.decode(bytes.sublist(0, end));
        unawaited(
          _answer(client, text, () => gone, goneSignal.future).whenComplete(() {
            _open.remove(client);
            client.destroy();
          }),
        );
      },
      onError: (_) => markGone(),
      onDone: markGone,
      cancelOnError: true,
    );
  }

  static int? _rangeStart(Map<String, String> headers) {
    final m = RegExp(r'^bytes=(\d+)-').firstMatch(headers['range'] ?? '');
    return m == null ? null : int.parse(m.group(1)!);
  }

  static int _headerEnd(Uint8List b) {
    for (var i = 3; i < b.length; i++) {
      if (b[i - 3] == 13 && b[i - 2] == 10 && b[i - 1] == 13 && b[i] == 10) {
        return i + 1;
      }
    }
    return -1;
  }

  Future<void> _answer(
    Socket client,
    String head,
    bool Function() gone,
    Future<void> goneSignal,
  ) async {
    final lines = head.split('\r\n');
    final requestLine = lines.first.split(' ');
    final method = requestLine.isNotEmpty ? requestLine[0] : '';
    final target = requestLine.length > 1 ? requestLine[1] : '/';
    final headers = <String, String>{};
    for (final line in lines.skip(1)) {
      final i = line.indexOf(':');
      if (i > 0) {
        headers[line.substring(0, i).trim().toLowerCase()] = line
            .substring(i + 1)
            .trim();
      }
    }
    final path = Uri.parse(target).path;
    final req = ServedRequest._(
      method,
      path,
      headers['range'],
      DateTime.now(),
      headers,
      (request, kind) => _event(kind, request),
    );
    _requests.add(req);
    _event(ServerEventKind.requested, req);
    final gate = hold;
    if (gate != null) await gate;

    onceAsked.remove(path)?.call();
    final file = _files[path.startsWith('/') ? path.substring(1) : path];
    if (file == null) {
      req.status = 404;
      await _writeHead(client, 404, const {'Content-Length': '0'});
      req.completed = true;
      return;
    }
    if (method == 'GET' && _cutAt != null && _rangeStart(headers) == _cutAt) {
      req.status = 503;
      await _writeHead(client, 503, const {'Content-Length': '0'});
      req.completed = true;
      return;
    }
    final name = path.startsWith('/') ? path.substring(1) : path;
    final queued = statuses[name];
    final fixed = _status;
    if (method == 'GET' &&
        (fixed != null || (queued != null && queued.isNotEmpty))) {
      final status = fixed ?? queued!.removeAt(0);
      req.status = status;
      await _writeHead(client, status, {
        'Content-Length': '0',
        'Retry-After': ?retryAfter,
      });
      req.completed = true;
      return;
    }
    if (method == 'GET' && captive.contains(name)) {
      final page = latin1.encode(
        '<html><body>Sign in to the Wi-Fi</body></html>',
      );
      req.status = 200;
      await _writeHead(client, 200, {
        'Content-Type': 'text/html',
        'Content-Length': '${page.length}',
      });
      client.add(page);
      await _flush(client);
      req.completed = true;
      return;
    }
    final once = method == 'GET' ? statusOnce.remove(name) : null;
    if (once != null) {
      req.status = once;
      await _writeHead(client, once, const {'Content-Length': '0'});
      req.completed = true;
      return;
    }
    final total = file.length;
    final contentType = _contentType(path);

    if (mode == ServeMode.chunked) {
      req.status = 200;
      await _writeHead(client, 200, {
        'Content-Type': contentType,
        'Transfer-Encoding': 'chunked',
      });
      if (method == 'HEAD') {
        req.completed = true;
        return;
      }
      await _sendBody(client, req, name, file, 0, total, gone, goneSignal, (
        chunk,
      ) {
        final out = BytesBuilder(copy: false)
          ..add(latin1.encode('${chunk.length.toRadixString(16)}\r\n'))
          ..add(chunk)
          ..add(latin1.encode('\r\n'));
        return out.toBytes();
      });
      if (req.completed) {
        client.add(latin1.encode('0\r\n\r\n'));
        await _flush(client);
      }
      return;
    }

    if (mode == ServeMode.noRanges || mode == ServeMode.closeDelimited) {
      req.status = 200;
      await _writeHead(client, 200, {
        'Content-Type': contentType,
        if (mode == ServeMode.noRanges) 'Content-Length': '$total',
      });
      if (method == 'HEAD') {
        req.completed = true;
        return;
      }
      await _sendBody(
        client,
        req,
        name,
        file,
        0,
        total,
        gone,
        goneSignal,
        null,
      );
      return;
    }

    var start = 0;
    var end = total - 1;
    var partial = false;
    final range = headers['range'];
    if (range != null) {
      final m = RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(range.trim());
      if (m != null) {
        final a = m.group(1)!;
        final b = m.group(2)!;
        if (a.isEmpty && b.isNotEmpty) {
          start = total - int.parse(b);
          if (start < 0) start = 0;
        } else if (a.isNotEmpty) {
          start = int.parse(a);
          if (b.isNotEmpty) end = int.parse(b);
        }
        if (end > total - 1) end = total - 1;
        partial = true;
      }
    }
    req.start = start;
    if (partial && start >= total) {
      req.status = 416;
      await _writeHead(client, 416, {
        'Content-Range': 'bytes */$total',
        'Content-Length': '0',
      });
      req.completed = true;
      return;
    }
    final known = mode == ServeMode.ranges;
    // Without a known size a read from the start is a plain 200: FFmpeg
    // takes the size of a `Content-Range: bytes 0-N/*` as zero.
    if (!known && start == 0) partial = false;
    final status = partial ? 206 : 200;
    req.status = status;
    await _writeHead(client, status, {
      'Content-Type': contentType,
      'Accept-Ranges': 'bytes',
      if (known) 'Content-Length': '${end - start + 1}',
      if (partial) 'Content-Range': 'bytes $start-$end/${known ? total : '*'}',
    });
    if (method == 'HEAD') {
      req.completed = true;
      return;
    }
    await _sendBody(
      client,
      req,
      name,
      file,
      start,
      end + 1,
      gone,
      goneSignal,
      null,
    );
  }

  Future<void> _sendBody(
    Socket client,
    ServedRequest req,
    String name,
    Uint8List file,
    int from,
    int to,
    bool Function() gone,
    Future<void> goneSignal,
    Uint8List Function(Uint8List chunk)? frame,
  ) async {
    int? drop;
    if (dropAfterBytes != null && req.method == 'GET') {
      drop = dropAfterBytes;
      dropAfterBytes = null;
    } else if (req.method == 'GET') {
      drop = cutOnce.remove(name);
    }
    const chunkSize = 16 * 1024;
    var pos = from;
    final clock = Stopwatch()..start();
    var sentSinceClock = 0;
    var clockRate = bytesPerSecond;
    while (pos < to) {
      if (gone()) {
        req.aborted = true;
        return;
      }
      var n = to - pos < chunkSize ? to - pos : chunkSize;
      final at = cutAtOffset;
      if (at != null && req.method == 'GET' && pos < at && pos + n >= at) {
        // Taken only by the GET that gets there.
        cutAtOffset = null;
        drop = req.bytesSent + (at - pos);
      }
      if (drop != null && req.bytesSent + n > drop) {
        final left = drop - req.bytesSent;
        if (frame != null && cutInsideChunk) {
          // The chunk announces all its n bytes; the connection closes
          // after [left] of them.
          try {
            client.add(latin1.encode('${n.toRadixString(16)}\r\n'));
            client.add(Uint8List.sublistView(file, pos, pos + left));
            await client.flush();
          } catch (_) {
            req.aborted = true;
            return;
          }
          req.bytesSent += left;
          req.dropped = true;
          return;
        }
        n = left;
      }
      if (n > 0) {
        final chunk = Uint8List.sublistView(file, pos, pos + n);
        try {
          client.add(frame != null ? frame(chunk) : chunk);
          await client.flush();
        } catch (_) {
          req.aborted = true;
          return;
        }
        pos += n;
        req.bytesSent += n;
        sentSinceClock += n;
      }
      if (drop != null && req.bytesSent >= drop) {
        final ahead = cutAfterGet[name];
        while (ahead != null &&
            !gone() &&
            !gets('/$ahead').any((r) => r.completed)) {
          await Future<void>.delayed(const Duration(milliseconds: 1));
        }
        req.dropped = true;
        if (refuseResume) _cutAt = from + req.bytesSent;
        final downFor = downAfterDrop;
        if (downFor != null) _downUntil = DateTime.now().add(downFor);
        if (outageAfterDrop) _outage = true;
        if (blackholeAfterDrop) blackhole = true;
        _status = statusAfterDrop;
        if (downFor != null || outageAfterDrop || _status != null) {
          _event(ServerEventKind.down);
        }
        return;
      }
      if (pos >= to) break;
      final rate = bytesPerSecond;
      if (rate != clockRate) {
        // The rate changed (or was lifted): pace from here.
        clockRate = rate;
        clock.reset();
        sentSinceClock = 0;
      }
      if (rate != null && rate > 0) {
        final dueMs = sentSinceClock * 1000 ~/ rate;
        final waitMs = dueMs - clock.elapsedMilliseconds;
        if (waitMs > 0) {
          await Future.any([
            Future<void>.delayed(Duration(milliseconds: waitMs)),
            goneSignal,
          ]);
        }
      }
    }
    req.completed = true;
  }

  Future<void> _writeHead(
    Socket client,
    int status,
    Map<String, String> headers,
  ) async {
    final reason = switch (status) {
      200 => 'OK',
      206 => 'Partial Content',
      404 => 'Not Found',
      416 => 'Range Not Satisfiable',
      503 => 'Service Unavailable',
      _ => 'Status',
    };
    final b = StringBuffer(
      'HTTP/${http10 ? '1.0' : '1.1'} $status $reason\r\n',
    );
    headers.forEach((k, v) => b.write('$k: $v\r\n'));
    b.write('Connection: close\r\n\r\n');
    client.add(latin1.encode(b.toString()));
    await _flush(client);
  }

  static Future<void> _flush(Socket client) async {
    try {
      await client.flush();
    } catch (_) {}
  }

  static String _contentType(String path) {
    final ext = path.split('.').last.toLowerCase();
    return switch (ext) {
      'wav' => 'audio/wav',
      'flac' => 'audio/flac',
      'mka' => 'audio/x-matroska',
      'mp3' => 'audio/mpeg',
      'aac' => 'audio/aac',
      'm3u8' => 'application/vnd.apple.mpegurl',
      _ => 'application/octet-stream',
    };
  }
}
