// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

import 'package:meta/meta.dart';

/// How long a write of the A-B points waits for mpv to finish a change of
/// file (see `Player.setAbLoopA`).
@internal
const Duration kFileBoundaryWait = Duration(seconds: 2);

/// Whether mpv is past a change of file, from the expansion of
/// `${playback-abort}|${idle-active}|${?path:file}`: a file plays, or mpv
/// is idle with no file and none to load. In between (a file that is still
/// unloading, or one that has not started) the A-B points would go to the
/// wrong file (mpv's `player/loadfile.c`: `play_current_file` saves them
/// after it set the file playing, and puts them back before it clears it).
@internal
bool isPastFileBoundary(String expanded) {
  final parts = expanded.split('|');
  if (parts.length != 3) return true;
  final [abort, idle, path] = parts;
  if (abort == 'no') return true;
  return idle == 'yes' && path.isEmpty;
}
