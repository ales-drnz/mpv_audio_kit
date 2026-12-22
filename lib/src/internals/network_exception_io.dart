// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

import 'dart:async';
import 'dart:io';

import 'package:meta/meta.dart';

/// Whether [error] says that a server did not answer: no route, a name
/// that does not resolve, a connection refused, lost or timed out. An error
/// of the file system, or of the app's code, does not.
@internal
bool isNetworkException(Object error) =>
    error is TimeoutException ||
    (error is IOException && error is! FileSystemException);
