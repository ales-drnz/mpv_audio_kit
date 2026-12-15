// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

/// Whether this platform has local files for amovie to open.
const bool irFilesSupported = true;

/// Whether the response file at [path] is there to open.
bool irFileExists(String path) => File(path).existsSync();

/// The bytes of the response file at [path].
Future<Uint8List> readIrFile(String path) => File(path).readAsBytes();

/// Runs the analysis [work] in a background isolate: a long response is
/// a transform of millions of samples.
Future<T> runIrAnalysis<T>(T Function() work) => Isolate.run(work);
