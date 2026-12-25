// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

import 'package:meta/meta.dart';

/// Where a move of an entry with no file loaded goes: the index in
/// [entries], mpv's decoded `playlist`, from the entry at [at], wrapping
/// around when [loops]. `null` when there is nowhere to go.
@internal
typedef KeptTarget = int? Function(List<Object?> entries, int at, bool loops);

/// The [KeptTarget] of `next()` ([direction] 1) and `previous()` (-1).
@internal
KeptTarget neighbour(int direction) => (entries, at, loops) {
  final to = at + direction;
  if (to >= 0 && to < entries.length) return to;
  return loops ? to % entries.length : null;
};

/// The [KeptTarget] of `nextPlaylist()` ([direction] 1) and
/// `previousPlaylist()` (-1), as mpv's `playlist-next-playlist` and
/// `playlist-prev-playlist` choose it from a current entry (playlist.c,
/// `playlist_get_first_in_next_playlist`): the nearest entry of another
/// source playlist, and backwards the first one of that playlist.
@internal
KeptTarget otherPlaylist(int direction) => (entries, at, loops) {
  String? path(int i) => switch (entries[i]) {
    {'playlist-path': final String path} => path,
    _ => null,
  };
  bool inside(int i) => i >= 0 && i < entries.length;

  final from = path(at);
  // An entry with no source playlist counts as another one.
  bool other(int i) => from == null || path(i) != from;

  var to = at + direction;
  while (inside(to) && !other(to)) {
    to += direction;
  }
  if (!inside(to)) {
    if (!loops) return null;
    to = direction > 0 ? 0 : entries.length - 1;
    if (!other(to)) return null;
  }
  final list = path(to);
  if (direction > 0 || list == null) return to;
  // The entry just before when its playlist holds this one (a folder of
  // archives), as in mpv.
  final holder = list.replaceFirst(RegExp(r'[/\\]+$'), '');
  if (from != null &&
      (from.startsWith('$holder/') || from.startsWith('$holder\\'))) {
    return to;
  }
  while (to > 0 && path(to - 1) == list) {
    to--;
  }
  return to;
};
