import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';

const _dir = String.fromEnvironment('CAR_DIR');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MpvAudioKit.ensureInitialized();
  final lines = ValueNotifier<String>('');
  final log = File('$_dir/log.txt')..writeAsStringSync('');
  void say(String s) {
    log.writeAsStringSync('$s\n', mode: FileMode.append, flush: true);
    lines.value = '$s\n${lines.value}';
  }
  runApp(MaterialApp(home: Scaffold(body: SafeArea(child: ValueListenableBuilder(
    valueListenable: lines, builder: (_, v, _) => Text(v, maxLines: 30))))));
  final player = Player();
  player.stream.mediaSessionCommands.listen((c) => say('command $c'));
  player.stream.playing.listen((p) => say('playing $p at ${player.state.playback.position}'));
  player.stream.metadata.listen((m) => say('metadata $m'));
  final mpv = File('$_dir/mpv.txt')..writeAsStringSync('');
  player.setLogLevel(LogLevel.v);
  player.stream.log.listen((e) => mpv.writeAsStringSync('$e\n', mode: FileMode.append));
  final at = File('$_dir/at.txt')..writeAsStringSync('');
  Timer.periodic(const Duration(seconds: 2), (_) => at.writeAsStringSync(
      '${DateTime.now()} ${player.state.playback.position}\n', mode: FileMode.append, flush: true));
  await player.setMediaSession(const MediaSession());
  await player.openAll([for (var i = 1; i <= 3; i++) Media('$_dir/$i.mp3')], play: true);
  say('opened');
}
