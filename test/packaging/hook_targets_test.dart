// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.
//
// The library the build hook bundles for each architecture of Android and
// Windows. A build of one with the library of another compiles, and fails
// only on a device of that architecture: the emulators of the CI are x86_64.

import 'dart:convert';
import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:test/test.dart';

import '../_helpers/package_dart.dart';

void main() {
  useCompiledScripts();

  for (final (os, arch, asset, bundled) in [
    (
      OS.android,
      Architecture.arm64,
      'libmpv_android-arm64-v8a.so',
      'libmpv_audio_kit.so',
    ),
    (
      OS.android,
      Architecture.arm,
      'libmpv_android-armeabi-v7a.so',
      'libmpv_audio_kit.so',
    ),
    (
      OS.android,
      Architecture.x64,
      'libmpv_android-x86_64.so',
      'libmpv_audio_kit.so',
    ),
    (
      OS.windows,
      Architecture.x64,
      'libmpv_windows-x86_64.dll',
      'mpv_audio_kit.dll',
    ),
    (
      OS.windows,
      Architecture.arm64,
      'libmpv_windows-arm64.dll',
      'mpv_audio_kit.dll',
    ),
  ]) {
    test('$os on $arch bundles $asset', () async {
      final tmp = await Directory.systemTemp.createTemp('mak_hook_targets');
      addTearDown(() => tmp.delete(recursive: true));
      final release = Directory('${tmp.path}/release')..createSync();
      // Each asset names itself.
      for (final name in [
        'libmpv_android-arm64-v8a.so',
        'libmpv_android-armeabi-v7a.so',
        'libmpv_android-x86_64.so',
        'libmpv_windows-x86_64.dll',
        'libmpv_windows-arm64.dll',
      ]) {
        File('${release.path}/$name').writeAsStringSync(name);
      }
      final outputFile = File('${tmp.path}/output.json');
      final builder = BuildInputBuilder()
        ..setupShared(
          packageRoot: Directory.current.uri,
          packageName: 'mpv_audio_kit',
          outputFile: outputFile.uri,
          outputDirectoryShared: (Directory(
            '${tmp.path}/shared',
          )..createSync()).uri,
          userDefines: PackageUserDefines(
            workspacePubspec: PackageUserDefinesSource(
              defines: {'libmpv': release.path},
              basePath: tmp.uri,
            ),
          ),
        )
        ..config.setupBuild(linkingEnabled: false);
      CodeAssetExtension(
        targetArchitecture: arch,
        targetOS: os,
        linkModePreference: LinkModePreference.dynamic,
        android: os == OS.android ? AndroidCodeConfig(targetNdkApi: 24) : null,
      ).setupBuildInput(builder);
      final json = builder.build().json
        ..['out_dir'] = (Directory(
          '${tmp.path}/out',
        )..createSync()).uri.toFilePath();
      final input = File('${tmp.path}/input.json')
        ..writeAsStringSync(jsonEncode(json));
      final run = await runCompiled(
        'hook/build.dart',
        args: ['--config=${input.path}'],
      );
      expect(run.exitCode, 0, reason: '${run.stdout}${run.stderr}');
      final code = BuildOutput(
        jsonDecode(outputFile.readAsStringSync()) as Map<String, Object?>,
      ).assets.code.single;
      expect(code.id, 'package:mpv_audio_kit/libmpv');
      expect(code.file!.pathSegments.last, bundled);
      expect(File.fromUri(code.file!).readAsStringSync(), asset);
    });
  }
}
