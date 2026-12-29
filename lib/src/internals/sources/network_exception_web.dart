// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

import 'dart:async';

import 'package:meta/meta.dart';

/// Whether [error] says that a server did not answer. The browser gives a
/// request that failed an error with no type to tell it by, so only a
/// timeout does.
@internal
bool isNetworkException(Object error) => error is TimeoutException;
