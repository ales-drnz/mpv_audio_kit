// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

import 'dart:io';

import 'package:test/test.dart';

/// The SMTC of the Windows plugin lives until the process ends and is
/// never torn down at exit: a static object or a smart pointer of static
/// lifetime destroyed it during exit, and WinRT then ended some apps with
/// 0xC000000D (PR #17, e876881). The hub is a pointer from `new` that
/// nothing deletes, and it owns the controller.
void main() {
  final cpp = File('windows/media_session_channel_win.cpp').readAsStringSync();
  final sources = [
    for (final f in Directory('windows').listSync(recursive: true))
      if (f is File && RegExp(r'\.(cpp|h)$').hasMatch(f.path))
        f.readAsStringSync(),
  ].join('\n');

  test('the hub is created once with new and never deleted', () {
    expect(cpp, contains('static auto* hub = new MediaSessionHub();'));
    expect(RegExp(r'delete\s+hub\b').hasMatch(sources), isFalse);
  });

  test('no SMTC object has a static lifetime of its own', () {
    final static = RegExp(
      r'static\s+(std::(unique_ptr|shared_ptr)<\s*)?'
      r'(SmtcController|MediaSessionHub)\b(?!\s*&)',
    );
    expect(
      static.allMatches(sources).map((m) => m.group(0)).toList(),
      isEmpty,
      reason: 'destroyed during process exit, where WinRT is gone',
    );
  });
}
