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
  final from = _playlistPath(entries, at);
  final to = _nearestOther(entries, at, direction, loops);
  if (to == null || direction > 0) return to;
  final list = _playlistPath(entries, to);
  // The entry just before when its playlist holds this one (a folder of
  // archives), as in mpv.
  if (list == null || _holds(list, from)) return to;
  var first = to;
  while (first > 0 && _playlistPath(entries, first - 1) == list) {
    first--;
  }
  return first;
};

/// The source playlist of the entry at [i], `null` when it has none.
String? _playlistPath(List<Object?> entries, int i) => switch (entries[i]) {
  {'playlist-path': final String path} => path,
  _ => null,
};

/// The entry nearest to [at] in [direction] that is of another source
/// playlist. Past the end only the entry at the other end counts, when
/// [loops].
int? _nearestOther(List<Object?> entries, int at, int direction, bool loops) {
  final from = _playlistPath(entries, at);
  // An entry with no source playlist counts as another one.
  bool other(int i) => from == null || _playlistPath(entries, i) != from;

  for (var i = at + direction; i >= 0 && i < entries.length; i += direction) {
    if (other(i)) return i;
  }
  final wrapped = direction > 0 ? 0 : entries.length - 1;
  return loops && other(wrapped) ? wrapped : null;
}

/// Whether the playlist at [list] is a folder that holds the one at [from].
bool _holds(String list, String? from) {
  if (from == null) return false;
  final holder = list.replaceFirst(RegExp(r'[/\\]$'), '');
  return from.startsWith('$holder/') || from.startsWith('$holder\\');
}
