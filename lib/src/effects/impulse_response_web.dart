// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

import 'dart:typed_data';

/// Whether this platform has local files for amovie to open: not the web.
const bool irFilesSupported = false;

/// Never reached on the web: [irFilesSupported] refuses first.
Future<Uint8List> readIrFile(String path) =>
    throw UnsupportedError('no local files on the web');

/// Runs the analysis [work] at once.
Future<T> runIrAnalysis<T>(T Function() work) async => work();
