// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

// --only of mutation.dart: the configuration with one of its files.

import 'dart:io';

import 'package:test/test.dart';

import '../bin/mutation.dart';

const xml = '''
<mutations version="1.1">
  <files>
    <file>lib/a.dart</file>
    <file>lib/b.dart</file>
  </files>
  <commands>
    <command group="test" timeout="300">flutter test lib/a.dart</command>
  </commands>
</mutations>
''';

void main() {
  test('keeps the one file and the rest of the configuration', () {
    final kept = onlyFile(xml, 'lib/b.dart')!;
    expect(kept, contains('<file>lib/b.dart</file>'));
    expect(kept, isNot(contains('<file>lib/a.dart</file>')));
    expect(kept, contains('flutter test lib/a.dart</command>'));
  });

  test('a file the configuration does not hold is null', () {
    expect(onlyFile(xml, 'lib/c.dart'), isNull);
    expect(onlyFile(xml, 'lib'), isNull);
  });

  test('each file of hot_files.xml can run alone', () {
    // dart test runs from tool/mutation.
    final real = File('hot_files.xml').readAsStringSync();
    final files = [
      for (final m in RegExp('<file>(.*?)</file>').allMatches(real)) m[1]!,
    ];
    expect(files, isNotEmpty);
    for (final f in files) {
      expect(onlyFile(real, f), contains('<file>$f</file>'), reason: f);
    }
    expect(files, containsAll(fileTests.keys));
  });

  test('a file with tests of its own runs those alone', () {
    final real = File('hot_files.xml').readAsStringSync();
    for (final MapEntry(key: file, value: tests) in fileTests.entries) {
      expect(
        onlyFile(real, file),
        contains('>flutter test -x network $tests</command>'),
        reason: file,
      );
    }
  });

  test('every test the mutants run exists', () {
    final real = File('hot_files.xml').readAsStringSync();
    for (final tests in [command(real).tests, ...fileTests.values]) {
      for (final t in tests.split(' ')) {
        expect(
          FileSystemEntity.typeSync('../../$t'),
          isNot(FileSystemEntityType.notFound),
          reason: t,
        );
      }
    }
    expect(command(real).limit, 150);
  });
}
