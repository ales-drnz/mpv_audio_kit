// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

// Whether an error of the app's own requests is the network's.
export 'network_exception_io.dart'
    if (dart.library.js_interop) 'network_exception_web.dart';
