#!/usr/bin/env python3
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
"""Puts the suite in an app that has the kit, for the platforms where flutter
test does not run it: lib/suite/main.dart is one more entry point, beside the
one the app has.

  suite_app.py <app dir> <platform of case_platforms.tsv> [test file...]

The app is a copy of test_app when <app dir> is not there, or else the one
cases_app.sh made. Build it with --dart-define=MAK_SUITE=<host>:<port>, where
suite_run.py listens. All the files of the suite go in but the ones
test/suite/files.tsv keeps out, or only the ones given (paths under test/), in
that order. A file whose @TestOn leaves a system out without a row there is
refused: a test runs everywhere, or says why not.

On macOS start the app with -NSAppSleepDisabled YES: the system slows the
timers of an app in the background, and the null output of mpv, which keeps
time with them, runs dry. The same key in the Info.plist changes nothing.
"""
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

from case_report import ROOT, rows

FOLDERS = ['runtime', 'generated', 'media_session']


def suite():
    """The path under test/ and the text of each file of the suite."""
    return {f.relative_to(ROOT / 'test').as_posix(): f.read_text(encoding='utf-8')
            for folder in FOLDERS for f in sorted((ROOT / 'test' / folder).rglob('*_test.dart'))}


def chosen(files, platform):
    """The files that run on platform, and which of them alone."""
    table = [row for row in rows('suite/files.tsv', 4)]
    everywhere = {file for on, file, how, _ in table if on == '*' and how == 'out'}
    red = [f'test/suite/files.tsv names {file}, which is not in the suite' for _, file, _, _ in table if file not in files]
    red += [f'test/suite/files.tsv says "{how}" of {file}' for _, file, how, _ in table if how not in ('out', 'alone')]
    for file, text in files.items():
        on = re.search(r"^@TestOn\('(.*)'\)", text, re.M)
        if on and on[1] != 'vm' and not {'mac-os', 'linux'} <= set(on[1].split(' || ')) and file not in everywhere:
            red.append(f'{file} runs on {on[1]} alone, and no row of test/suite/files.tsv says why')
    if red:
        sys.exit('\n'.join(f'::error::{line}' for line in red))
    here = {(file, how) for on, file, how, _ in table if on in ('*', platform)}
    return [f for f in files if (f, 'out') not in here], {f for f in files if (f, 'alone') in here}


def entry(names, files, alone):
    """The source of lib/suite/main.dart."""
    imports, items = [], []
    for i, name in enumerate(names):
        timeout = re.search(r'^@(Timeout\(.*\))$', files[name], re.M)
        imports.append(f"import 'test/{name}' as t{i};")
        items.append(f"  SuiteFile('test/{name}', t{i}.main"
                     + (f', timeout: {timeout[1]}' if timeout else '')
                     + (', alone: true' if name in alone else '') + '),')
    return '\n'.join(["import 'package:test_api/scaffolding.dart' show Timeout;", '',
                      *imports, "import 'test/suite/app.dart';", "import 'test/suite/runner.dart';", '',
                      'Future<void> main() => suiteApp(const [', *items, ']);', ''])


def copy(source, target):
    target.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(source, target)


def replaced(pattern, new, text):
    text, n = re.subn(pattern, lambda _: new, text, count=1)
    if not n:
        sys.exit(f'::error::the pubspec of the app has no "{pattern.strip()}"')
    return text


def main(app, platform, only):
    files = suite()
    names, alone = chosen(files, platform)
    if set(only) - set(names):
        sys.exit(f'::error::not in the suite of {platform}: {sorted(set(only) - set(names))}')
    names = only or names
    pubspec = app / 'pubspec.yaml'
    if not app.exists():
        listed = subprocess.run(['git', '-C', str(ROOT), 'ls-files', 'test_app'], check=True, capture_output=True, text=True)
        for file in listed.stdout.splitlines():
            copy(ROOT / file, app / Path(file).relative_to('test_app'))
        pubspec.write_text(replaced(r'path: \.\./\n', f'path: {ROOT}\n', pubspec.read_text(encoding='utf-8')), encoding='utf-8')

        # libmpv as a file, which some tests read: Android loads it from the
        # APK otherwise.
        gradle = app / 'android/app/build.gradle.kts'
        if gradle.exists():
            gradle.write_text(gradle.read_text(encoding='utf-8').replace(
                '\nandroid {\n', '\nandroid {\n    packaging { jniLibs { useLegacyPackaging = true } }\n', 1), encoding='utf-8')

    lib, assets = app / 'lib/suite', app / 'assets/suite'
    for old in lib, assets:
        shutil.rmtree(old, ignore_errors=True)
    # Where they are in the kit, for their relative imports.
    for folder in *(f'test/{f}' for f in FOLDERS), 'test/suite', 'test/_helpers':
        for file in (ROOT / folder).rglob('*.dart'):
            copy(file, lib / file.relative_to(ROOT))
    for file in *(ROOT / 'test/fixtures').rglob('*'), ROOT / 'test/web/parity_trace.txt':
        if file.is_file():
            copy(file, assets / file.relative_to(ROOT))
    # Out of the kit, whose build hook dart would run first.
    with tempfile.TemporaryDirectory() as temp:
        maker = Path(temp) / 'certificates.dart'
        copy(ROOT / 'test/_helpers/certificates.dart', maker)
        subprocess.run([shutil.which('dart'), str(maker), str(assets / 'test/fixtures/tls/made')], check=True, cwd=temp)
    (lib / 'main.dart').write_text(entry(names, files, alone), encoding='utf-8')

    text = pubspec.read_text(encoding='utf-8')
    if 'assets/suite/' in text:
        return
    kit = (ROOT / 'pubspec.yaml').read_text(encoding='utf-8')
    packages = [line for line in re.findall(r'^  (?:crypto|ffi|kiri_check|test|test_api): .*\n', kit, re.M)
                if not re.search(rf'^{line.split(":")[0]}:', text, re.M)]
    folders = sorted({f.parent.relative_to(app).as_posix() for f in assets.rglob('*') if f.is_file()})
    text = replaced(r'\ndev_dependencies:\n', '\ndev_dependencies:\n' + ''.join(packages), text)
    text = replaced(r'\n  assets:\n', '\n  assets:\n' + ''.join(f'    - {f}/\n' for f in folders), text)
    pubspec.write_text(text, encoding='utf-8')


if __name__ == '__main__':
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    main(Path(sys.argv[1]).resolve(), sys.argv[2], sys.argv[3:])
