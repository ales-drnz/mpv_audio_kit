// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

// The cases in a browser, which cannot start a server: the one of
// test/web/net_server.dart or coi_server.dart is given.

import 'dart:js_interop';

import 'package:flutter/foundation.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';

import 'case.dart';

@JS('fetch')
external JSPromise<_Response> _fetch(JSString url);

extension type _Response(JSObject _) implements JSObject {
  external bool get ok;
  external JSPromise<JSObject> blob();
}

@JS('Blob')
extension type _Blob._(JSObject _) implements JSObject {
  external _Blob(JSArray<JSAny> parts);
}

/// A page.
final class WebCaseHost implements CaseHost {
  /// A page whose fixtures are under the URL [fixtures], but for the [moved]
  /// ones, by name.
  const WebCaseHost({
    required this.server,
    required this.fixtures,
    this.moved = const {},
  });

  /// Where the fixtures are.
  final String fixtures;

  /// The fixtures with another path there.
  final Map<String, String> moved;

  @override
  final String server;

  @override
  String get platform => 'web';

  @override
  bool get isWeb => true;

  @override
  String get tlsServer => '';

  // The servers of the pages take no Range, and a file that plays again
  // needs one: the bytes become a blob, as a file the user picks.
  @override
  Future<String> fixture(String name) async {
    final url = await resolved(name);
    final response = await _fetch(url.toJS).toDart;
    if (!response.ok) throw StateError('no $url');
    return Media.fromBlob(await response.blob().toDart).uri;
  }

  @override
  Future<String> resolved(String name) async =>
      '$fixtures/${moved[name] ?? name}';

  @override
  Future<String> file(String name, Uint8List bytes) async =>
      Media.fromBlob(_Blob([bytes.toJS].toJS)).uri;
}
