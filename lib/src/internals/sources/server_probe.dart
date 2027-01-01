// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

// Whether the server of an address can be reached now.
import 'package:meta/meta.dart';

import 'server_probe_io.dart'
    if (dart.library.js_interop) 'server_probe_web.dart';

/// Whether the server of the URL can be reached now, with the `http-proxy` in
/// use, empty for none. True also when there is no way to tell.
@internal
typedef ServerProbe = Future<bool> Function(String url, {String proxy});

/// The probe the players use; a test replaces it.
@internal
ServerProbe serverProbe = canReachServer;
