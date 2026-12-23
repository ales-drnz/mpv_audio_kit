// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

// Runs hook/build.dart with every request sent to a port of this machine
// in place of its host, the path unchanged: a test sees what the hook asks
// of the release and answers it, with no network.
//
//   dart hook_release_probe.dart <port> --config=<hook input>

import 'dart:io';

import '../../hook/build.dart' as hook;

void main(List<String> args) {
  final port = int.parse(args.first);
  HttpOverrides.runWithHttpOverrides(
    () => hook.main(args.sublist(1)),
    _ToThisMachine(port),
  );
}

class _ToThisMachine extends HttpOverrides {
  _ToThisMachine(this.port);

  final int port;

  // A proxy set in the environment never sees the request.
  @override
  String findProxyFromEnvironment(Uri url, Map<String, String>? environment) =>
      'DIRECT';

  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)
        ..connectionFactory = (uri, proxyHost, proxyPort) =>
            Socket.startConnect(InternetAddress.loopbackIPv4, port);
}
