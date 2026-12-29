// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.
//
// The checks a web module passes before any other call into it (ABI
// version and struct layout), on the VM: the rules are plain Dart. The
// module of the pin passes, any other is refused.

import 'package:mpv_audio_kit/src/backend/web/web_layout.dart';
import 'package:mpv_audio_kit/src/internals/library/libmpv_release.dart';
import 'package:test/test.dart';

/// mak_web_layout() of libmpv-r30 (ABI 3): END_FILE of 72 bytes, the read
/// error at 28, the skipped segments at 32, the duration at 40, the
/// position at 48, the open cause at 56, the open error at 60 and the
/// Retry-After of the open at 64.
const _r30 = [
  16, 8, 12, 4, 8, 8, 4, 24, 4, 8, 16, 12, 4, 8, 16, 8, 12, //
  72, 4, 8, 16, 24, 28, 32, 40, 48, 56, 60, 64, 16, 8,
];

/// mak_web_layout() of libmpv-r21 to r29 (ABI 2): END_FILE of 56 bytes,
/// without the open cause and error.
const _r21 = [
  16, 8, 12, 4, 8, 8, 4, 24, 4, 8, 16, 12, 4, 8, 16, 8, 12, //
  56, 4, 8, 16, 24, 28, 32, 40, 48, 16, 8,
];

/// The same module built without the read_error and open_error patches.
const _noReadError = [
  16, 8, 12, 4, 8, 8, 4, 24, 4, 8, 16, 12, 4, 8, 16, 8, 12, //
  32, 4, 8, 16, 24, 0, 0, 0, 0, 0, 0, 0, 16, 8,
];

/// mak_web_layout() of libmpv-r20 (ABI 1): END_FILE of 40 bytes, two
/// fields.
const _r20 = [
  16, 8, 12, 4, 8, 8, 4, 24, 4, 8, 16, 12, 4, 8, 16, 8, 12, //
  40, 4, 8, 16, 24, 28, 32, 16, 8,
];

/// The 24 entries of the modules before the ABI (W1 to W3).
const _beforeAbi = [
  16, 8, 12, 4, 8, 8, 4, 24, 4, 8, 16, 12, 4, 8, 16, 8, 12, //
  32, 4, 8, 16, 24, 16, 8,
];

void main() {
  group('checkWebModuleAbi', () {
    test('takes the ABI of the package', () {
      expect(webModuleAbi, 4);
      checkWebModuleAbi(webModuleAbi);
    });

    test('refuses another ABI, naming both', () {
      expect(
        () => checkWebModuleAbi(1),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            allOf(contains('has ABI 1'), contains('needs ABI 4')),
          ),
        ),
      );
    });

    test('refuses a module without an ABI version', () {
      expect(
        () => checkWebModuleAbi(null),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('states no ABI version'),
          ),
        ),
      );
    });
  });

  group('checkWebLayout', () {
    test('takes the layout of the pinned release', () {
      checkWebLayout(_r30);
    });

    test('a module without the read_error patch is refused', () {
      expect(() => checkWebLayout(_noReadError), throwsStateError);
    });

    test('the 28 entries of libmpv-r21 to r29, the 26 of libmpv-r20 and the '
        '24 of a module before the ABI are refused', () {
      expect(() => checkWebLayout(_r21), throwsStateError);
      expect(() => checkWebLayout(_r20), throwsStateError);
      expect(() => checkWebLayout(_beforeAbi), throwsStateError);
    });

    test('any other size or offset is refused', () {
      for (var i = 0; i < _r30.length; i++) {
        final table = [..._r30]..[i] += 4;
        expect(() => checkWebLayout(table), throwsStateError, reason: '$i');
      }
      expect(() => checkWebLayout([..._r30, 0]), throwsStateError);
    });
  });
}
