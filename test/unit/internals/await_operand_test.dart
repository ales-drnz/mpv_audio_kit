// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

// dart2wasm compiles an await on the right of && or || wrong when the left
// side has one too: the value is lost, or the page stops on an illegal cast.
// The library compiles for the web, so none of its sources has one.

import 'dart:io';

import 'package:test/test.dart';

final _comment = RegExp(r'//[^\n]*');
final _operand = RegExp(r'(?:&&|\|\|)\s*!?\(*\s*await\b');

/// The lines of [source] with an await on the right of && or ||.
List<int> _found(String source) {
  final code = source.replaceAllMapped(_comment, (m) => ' ' * m[0]!.length);
  return [
    for (final m in _operand.allMatches(code))
      '\n'.allMatches(code.substring(0, m.start)).length + 1,
  ];
}

void main() {
  test('the check finds one', () {
    expect(_found('a;\nif (await b() &&\n    await c()) {}'), [2]);
    expect(_found('x = a || !(await b());'), [1]);
    expect(_found('// a && await b\nfinal x = await a();'), isEmpty);
  });

  test('no source of the library awaits on the right of && or ||', () {
    // Runs in the build hook, on the machine that builds.
    const hookOnly = 'lib/src/internals/library/hook_download.dart';
    final found = [
      for (final file in Directory('lib').listSync(recursive: true))
        if (file is File && file.path.endsWith('.dart'))
          if (file.path.replaceAll(r'\', '/') case final path
              when path != hookOnly)
            for (final line in _found(file.readAsStringSync())) '$path:$line',
    ];
    expect(found, isEmpty);
  });
}
