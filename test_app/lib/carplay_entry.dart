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
  await player.setMediaSession(const MediaSession());
  await player.openAll([for (var i = 1; i <= 3; i++) Media('$_dir/$i.mp3')], play: true);
  say('opened');
}
