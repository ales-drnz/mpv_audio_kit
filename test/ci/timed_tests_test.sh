#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# Tests scripts/ci/timed_tests.py, which holds the tag alone to the tests that
# measure time, on a made-up file and on the repository's own.
#
#   bash test/ci/timed_tests_test.sh
set -euo pipefail
source "$(dirname "$0")/harness.sh"
mkdir -p "$scratch/test/unit"

found() { python3 "$repo_root/scripts/ci/timed_tests.py" "$scratch" | sed 's/^[^:]*://' | paste -sd' ' -; }
file() { cat > "$scratch/test/unit/a_test.dart"; }
missing="this test measures time, and has no tag alone"
useless="this test is tagged alone, and measures no time"

file <<'DART'
void main() {
  test('plain', () {
    expect(1, lessThan(2));
  });
  test('timed', () {
    final sw = Stopwatch()..start();
    expect(sw.elapsed, lessThan(limit));
  }, timeout: t);
  test('at least', () {
    final sw = Stopwatch()..start();
    expect(sw.elapsed, greaterThan(limit));
  });
  test(
    'device',
    () async {
      await probeAudioOutput();
    },
  );
}
DART
expect_eq "a test with a clock and a bound, and one with a device" "5: $missing 13: $missing" "$(found)"

sed -i 's/^  }, timeout: t);/  }, timeout: t, tags: '"'alone'"');/; s/^    },$/    }, tags: '"'alone'"',/' "$scratch/test/unit/a_test.dart"
expect_eq "each with its own tag" "" "$(found)"

file <<'DART'
@Tags(['network', 'alone'])
library;

void main() {
  test('timed', () {
    expect(DateTime.now().difference(start), lessThan(limit));
  });
}
DART
expect_eq "or with the tag of the file" "" "$(found)"

file <<'DART'
final clock = Stopwatch()..start();
void main() {
  test('timed', () {
    expect(clock.elapsed, lessThan(limit));
  });
}
DART
expect_eq "a clock outside the tests is of the whole file" \
  " a clock outside its tests, and the file has no tag alone" "$(found)"

file <<'DART'
// Not timed: it dates the lines of a failure.
final clock = Stopwatch()..start();
void main() {
  test('a wait', () {
    final deadline = DateTime.now().add(limit);
    expect(1, lessThan(2));
  });
}
DART
expect_eq "a deadline and a clock with its reason are no measure" "" "$(found)"

file <<'DART'
void main() {
  test('plain', () {
    expect(1, 1);
  }, tags: 'alone');
}
DART
expect_eq "a tag nothing asks for" "2: $useless" "$(found)"
file <<'DART'
@Tags(['alone'])
library;

void main() {
  test('plain', () {
    expect(1, 1);
  });
}
DART
expect_eq "nor on a file" " tagged alone, and measures no time" "$(found)"

expect_eq "the tests of the repository" "" "$(python3 "$repo_root/scripts/ci/timed_tests.py")"
finish
