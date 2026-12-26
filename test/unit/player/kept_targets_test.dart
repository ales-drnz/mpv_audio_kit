// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

import 'package:mpv_audio_kit/src/player/kept_targets.dart';
import 'package:test/test.dart';

List<Object?> _of(List<String?> lists) => [
  for (final l in lists) {'filename': 'x', 'playlist-path': ?l},
];

void main() {
  final abc = _of(['a', 'a', 'b', 'b', 'c']);

  test('neighbour() goes to the next or the previous entry', () {
    expect(neighbour(1)(abc, 0, false), 1);
    expect(neighbour(-1)(abc, 1, false), 0);
    expect(neighbour(1)(abc, 4, false), isNull);
    expect(neighbour(-1)(abc, 0, false), isNull);
    expect(neighbour(1)(abc, 4, true), 0);
    expect(neighbour(-1)(abc, 0, true), 4);
  });

  test('otherPlaylist() goes to the first entry of the next playlist', () {
    expect(otherPlaylist(1)(abc, 0, false), 2);
    expect(otherPlaylist(1)(abc, 3, false), 4);
    expect(otherPlaylist(1)(abc, 4, false), isNull);
    expect(otherPlaylist(1)(abc, 4, true), 0);
  });

  test('otherPlaylist() goes to the first entry of the previous one', () {
    expect(otherPlaylist(-1)(abc, 4, false), 2);
    expect(otherPlaylist(-1)(abc, 3, false), 0);
    expect(otherPlaylist(-1)(abc, 1, false), isNull);
    expect(otherPlaylist(-1)(abc, 0, true), 4);
  });

  test('one playlist alone has no other, looping or not', () {
    final one = _of(['a', 'a']);
    for (final loops in [false, true]) {
      expect(otherPlaylist(1)(one, 0, loops), isNull);
      expect(otherPlaylist(-1)(one, 1, loops), isNull);
    }
  });

  test('entries with no source playlist are each on their own', () {
    final none = _of([null, null, 'a']);
    expect(otherPlaylist(1)(none, 0, false), 1);
    expect(otherPlaylist(-1)(none, 2, false), 1);
    expect(otherPlaylist(-1)(none, 1, false), 0);
  });

  test('back to the playlist that holds this one goes to the entry before', () {
    final held = _of(['dir/', 'dir/', 'dir/1.zip']);
    expect(otherPlaylist(-1)(held, 2, false), 1);
    // Only one separator goes, as in mpv.
    final twice = _of(['dir//', 'dir//', 'dir/1.zip']);
    expect(otherPlaylist(-1)(twice, 2, false), 0);
    final alike = _of(['foo', 'foo', 'foobar']);
    expect(otherPlaylist(-1)(alike, 2, false), 0);
  });
}
