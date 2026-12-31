#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# Makes the app of the cases (test_app/integration_test/_helpers/cases/app.dart)
# of a fresh one of flutter create, for the platforms whose flutter runs no
# tests: Tizen, webOS and OHOS. <play> is 5 s of 440 Hz, which the app plays
# through the output of the system.
#
#   scripts/ci/cases_app.sh <app dir> <platform of case_platforms.tsv> <play>
set -euo pipefail
usage='usage: cases_app.sh <app dir> <platform> <play>'
app="${1:?$usage}" platform="${2:?$usage}" play="${3:?$usage}"
kit="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

rm -rf "$app/test"
mkdir -p "$app/lib/cases" "$app/assets"
cp "$kit"/test_app/integration_test/_helpers/cases/*.dart "$app/lib/cases/"
rm "$app"/lib/cases/{host_web,web_app}.dart
cp -R "$kit/test_app/assets/fixtures" "$app/assets/"
cp "$play" "$app/assets/fixtures/play.flac"
cat > "$app/lib/main.dart" <<DART
import 'cases/app.dart';

Future<void> main() => casesApp('$platform');
DART
python3 - "$app/pubspec.yaml" "$kit" <<'PY'
import re
import sys
path, kit = sys.argv[1:]
s = open(path, encoding='utf-8').read()
s, a = re.subn(r'(\ndependencies:\n)', rf'\1  mpv_audio_kit:\n    path: {kit}\n', s, count=1)
s, b = re.subn(r'(\nflutter:\n)', r'\1  assets:\n    - assets/fixtures/\n    - assets/fixtures/codec/\n', s, count=1)
if a + b != 2:
    sys.exit(f'{path} is not the pubspec of flutter create')
open(path, 'w', encoding='utf-8').write(s)
PY
