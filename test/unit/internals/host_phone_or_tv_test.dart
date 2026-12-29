// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

// Which hosts start with the small demuxer cache of phones and TVs. Android
// and iOS say so in dart:io, OHOS too (Flutter-OH's 'ohos'). Tizen and webOS
// say linux: the TVs are 32-bit arm, for which the kit bundles only their
// libmpv, the Tizen emulator is x86_64 with /etc/tizen-release, and webOS
// has the plugin's libmpv beside the executable. Linux desktop, macOS and
// Windows keep mpv's cache.

@TestOn('vm')
library;

import 'dart:ffi';

import 'package:mpv_audio_kit/src/internals/library/library_loader.dart';
import 'package:test/test.dart';

void main() {
  bool phoneOrTv(
    String os, {
    Abi abi = Abi.linuxX64,
    bool webos = false,
    Set<String> files = const {},
  }) => isPhoneOrTv(
    operatingSystem: os,
    abi: abi,
    webosPlugin: webos,
    exists: files.contains,
  );

  test('Android, iOS and tvOS', () {
    expect(phoneOrTv('android', abi: Abi.androidArm64), isTrue);
    expect(phoneOrTv('android', abi: Abi.androidX64), isTrue);
    expect(phoneOrTv('ios', abi: Abi.iosArm64), isTrue);
    expect(phoneOrTv('tvos', abi: Abi.iosArm64), isTrue);
  });

  test('OpenHarmony and HarmonyOS', () {
    expect(phoneOrTv('ohos', abi: Abi.linuxArm64), isTrue);
    expect(phoneOrTv('ohos'), isTrue);
  });

  test('a Tizen or webOS TV: linux on 32-bit arm', () {
    expect(phoneOrTv('linux', abi: Abi.linuxArm), isTrue);
  });

  test('the Tizen emulator: linux x86_64 with /etc/tizen-release', () {
    expect(phoneOrTv('linux', files: {'/etc/tizen-release'}), isTrue);
  });

  test('webOS: the plugin\'s libmpv', () {
    expect(phoneOrTv('linux', webos: true), isTrue);
  });

  test('the desktop keeps mpv\'s cache', () {
    expect(phoneOrTv('linux'), isFalse);
    expect(phoneOrTv('linux', abi: Abi.linuxArm64), isFalse);
    expect(phoneOrTv('macos', abi: Abi.macosArm64), isFalse);
    expect(phoneOrTv('windows', abi: Abi.windowsX64), isFalse);
    expect(
      phoneOrTv('macos', abi: Abi.macosArm64, files: {'/etc/tizen-release'}),
      isFalse,
    );
  });
}
