// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.
//
// The app as users ship it: compiled ahead of time, with what nothing seems
// to use shaken out, and shrunk by R8 on Android. `flutter test` runs debug
// apps alone, so scripts/ci/release_app.sh starts this one by itself. It
// plays the fixtures through the public API and says MAK_RELEASE PASS, or
// MAK_RELEASE FAIL with the step that failed, on the standard output (the
// log on Android), and on Windows, whose apps have none, in the file its
// first argument names.

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:path_provider/path_provider.dart';

String _step = 'start';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const SizedBox.expand());
  String verdict;
  try {
    await _run().timeout(const Duration(seconds: 60));
    verdict = 'MAK_RELEASE PASS';
  } catch (e) {
    verdict = 'MAK_RELEASE FAIL at $_step: $e';
  }
  // ignore: avoid_print
  print(verdict);
  // The sandbox of macOS lets the app write nowhere outside its container.
  if (Platform.isWindows) File(args.first).writeAsStringSync(verdict);
  if (!Platform.isAndroid && !Platform.isIOS) {
    await stdout.flush();
    exit(verdict.endsWith('PASS') ? 0 : 1);
  }
}

Future<void> _run() async {
  _step = 'the build mode';
  if (!const bool.fromEnvironment('dart.vm.product')) {
    throw StateError('not a release build');
  }
  _step = 'the library';
  MpvAudioKit.ensureInitialized(hotRestartCleanup: false);
  final player = Player();
  await player.setRawProperty('ao', 'null');
  final version = await player.getRawProperty('mpv-version');
  if (version == null || !version.contains('+r')) throw StateError('$version');

  Future<T> next<T>(Stream<T> s, bool Function(T) test) =>
      s.firstWhere(test).timeout(const Duration(seconds: 15));

  _step = 'a cover and its media session';
  await player.setMediaSession(const MediaSession(title: 'Release'));
  final started = next(player.stream.seekCompleted, (_) => true);
  await player.open(Media(await _fixture('sine_with_cover.flac')), play: false);
  await started;
  final mime = await player.getRawProperty('embedded-cover-art-mime');
  if (mime != 'image/png') throw StateError('the cover is $mime');

  _step = 'the format';
  final rate = next(player.stream.audioParams, (p) => p.sampleRate == 88200);
  await player.open(Media(await _fixture('sine_88200hz.flac')), play: false);
  await rate;

  _step = 'an effect that reads an asset';
  final ir = await ImpulseResponse.load(
    'asset://assets/fixtures/ir_dirac_48k.wav',
  );
  await player.setAudioEffects([ConvolutionEffect(ir, gainDb: -6)]);

  _step = 'playback, the spectrum and a seek';
  await player.setLoop(Loop.file);
  final frame = next(player.stream.fft, (_) => true);
  final heard = next(player.stream.position, (p) => p.inMilliseconds >= 400);
  await player.open(Media(await _fixture('with_chapters.mka')), play: true);
  await frame;
  await heard;
  final landed = next(player.stream.position, (p) => p.inMilliseconds >= 1500);
  await player.seek(const Duration(milliseconds: 1500));
  await landed;

  _step = 'the end of the player';
  await player.dispose();
}

Future<String> _fixture(String name) async {
  final data = await rootBundle.load('assets/fixtures/$name');
  final dir = await getTemporaryDirectory();
  final file = File('${dir.path}/$name');
  await file.parent.create(recursive: true);
  await file.writeAsBytes(
    data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
    flush: true,
  );
  return file.path;
}
