// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

import 'dart:js_interop';

import 'package:meta/meta.dart';

@JS('navigator.onLine')
external bool get _onLine;

/// Whether the browser has a network. It opens no bare connection, and a
/// request can fail for its rules on other origins with the server there.
@internal
Future<bool> canReachServer(String url, {String proxy = ''}) async => _onLine;
