// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

// The cases on a system with files: the server runs in the app.

import 'dart:io';

import 'package:flutter/services.dart';

import 'case.dart';
import 'case_server.dart';

/// A phone, a TV or a computer.
final class IoCaseHost implements CaseHost {
  IoCaseHost._(this.platform, this._server, this._tls, this._dir);

  /// Starts the servers of the cases. [platform] is the one of
  /// test/case_platforms.tsv, or the system the app runs on.
  static Future<IoCaseHost> start(String platform) async {
    Future<Uint8List> asset(String name) async =>
        Uint8List.sublistView(await rootBundle.load('assets/fixtures/$name'));
    final fragments = await asset('fragments_8s.mp4');
    final tls = SecurityContext()
      ..useCertificateChainBytes(await asset('tls_cert.pem'))
      ..usePrivateKeyBytes(await asset('tls_key.pem'));
    return IoCaseHost._(
      platform.isEmpty ? Platform.operatingSystem : platform,
      await CaseServer.start(fragments),
      await CaseServer.start(fragments, tls: tls),
      await Directory.systemTemp.createTemp('mak_cases'),
    );
  }

  final CaseServer _server;
  final CaseServer _tls;
  final Directory _dir;

  @override
  final String platform;

  @override
  bool get isWeb => false;

  @override
  String get server => _server.url;

  @override
  String get tlsServer => _tls.url;

  @override
  Future<String> fixture(String name) async => 'asset:///assets/fixtures/$name';

  @override
  Future<String> resolved(String name) async => file(
    name,
    Uint8List.sublistView(await rootBundle.load('assets/fixtures/$name')),
  );

  @override
  Future<String> file(String name, Uint8List bytes) async {
    final file = File('${_dir.path}${Platform.pathSeparator}$name');
    await file.writeAsBytes(bytes, flush: true);
    return file.path;
  }

  /// Stops the servers and takes the files away.
  Future<void> close() async {
    await _server.close();
    await _tls.close();
    await _dir.delete(recursive: true);
  }
}
