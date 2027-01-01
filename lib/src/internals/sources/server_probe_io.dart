// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

import 'dart:io';

import 'package:meta/meta.dart';

const _ports = {'http': 80, 'https': 443, 'smb': 445, 'ftp': 21, 'rtsp': 554};

/// Opens a connection to the server of [url] and closes it, with no request.
/// Behind a [proxy], of the player or of the environment, only the proxy knows.
@internal
Future<bool> canReachServer(String url, {String proxy = ''}) async {
  final uri = Uri.tryParse(url);
  if (uri == null || uri.host.isEmpty || proxy.isNotEmpty) return true;
  final port = uri.hasPort ? uri.port : _ports[uri.scheme];
  if (port == null || Platform.environment.containsKey('http_proxy')) {
    return true;
  }
  try {
    final socket = await Socket.connect(
      uri.host,
      port,
      timeout: const Duration(seconds: 5),
    );
    socket.destroy();
    return true;
  } on IOException {
    return false;
  }
}
