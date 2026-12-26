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

  test('back to a Windows folder that holds this one goes beside too', () {
    for (final folder in [r'C:\dir', r'C:\dir\']) {
      final held = _of([folder, folder, r'C:\dir\1.zip']);
      expect(otherPlaylist(-1)(held, 2, false), 1, reason: folder);
    }
    final alike = _of([r'C:\dir', r'C:\dir', r'C:\dir2\1.zip']);
    expect(otherPlaylist(-1)(alike, 2, false), 0);
  });

  test('back around the start goes to the first entry of the last one', () {
    final entries = _of(['a', 'b', 'c', 'c', 'c']);
    expect(otherPlaylist(-1)(entries, 0, true), 2);
    expect(otherPlaylist(-1)(entries, 0, false), isNull);
  });

  test('an entry with no source playlist parts two runs of one', () {
    final entries = _of(['a', 'a', null, 'a', 'a']);
    expect(otherPlaylist(1)(entries, 0, false), 2);
    expect(otherPlaylist(1)(entries, 2, false), 3);
    expect(otherPlaylist(-1)(entries, 4, false), 2);
    expect(otherPlaylist(-1)(entries, 2, false), 0);
  });

  test('in every short playlist the move is to the nearest other one', () {
    void check(List<String?> lists, int at, bool loops) {
      final reason = '$lists at $at, loops $loops';
      bool other(int i) => lists[at] == null || lists[i] != lists[at];
      final after = [for (var i = at + 1; i < lists.length; i++) i];
      final before = [for (var i = at - 1; i >= 0; i--) i];

      final next = after.where(other).firstOrNull;
      final start = loops && other(0) ? 0 : null;
      expect(
        otherPlaylist(1)(_of(lists), at, loops),
        next ?? start,
        reason: reason,
      );

      final last = lists.length - 1;
      final end = loops && other(last) ? last : null;
      final back = before.where(other).firstOrNull ?? end;
      var first = back;
      while (first != null &&
          first > 0 &&
          lists[back!] != null &&
          lists[first - 1] == lists[back]) {
        first--;
      }
      expect(otherPlaylist(-1)(_of(lists), at, loops), first, reason: reason);
    }

    void every(List<String?> lists) {
      for (var at = 0; at < lists.length; at++) {
        check(lists, at, false);
        check(lists, at, true);
      }
      if (lists.length == 5) return;
      for (final next in [null, 'a', 'b']) {
        every([...lists, next]);
      }
    }

    every([]);
  });
}
