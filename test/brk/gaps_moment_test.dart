// The cut of "segments asked for again", [ms] after the GET of the 4th segment.
import 'dart:convert'; import 'dart:io'; import 'dart:typed_data';
import 'package:mpv_audio_kit/mpv_audio_kit.dart'; import 'package:test/test.dart';
import '../_helpers/range_http_server.dart'; import '../_helpers/setter_test_helpers.dart';
void main() => runtimeSuite(() {
  final list = (Platform.environment['MS'] ?? '0').split(',').map(int.parse);
  for (final (n, ms) in list.indexed) test('$n cut after $ms', () async {
    final seg = File('test/fixtures/codec/aac_adts_44100.aac').readAsBytesSync();
    final server = await RangeHttpServer.start({
      'a.m3u8': utf8.encode(['#EXTM3U','#EXT-X-VERSION:3','#EXT-X-TARGETDURATION:2','#EXT-X-MEDIA-SEQUENCE:0','#EXT-X-PLAYLIST-TYPE:VOD',for (var i=0;i<8;i++) ...['#EXTINF:2.0,','seg$i.aac'],'#EXT-X-ENDLIST',''].join('\n')),
      for (var i=0;i<8;i++) 'seg$i.aac': seg});
    final p = await buildPlayer(); final w = Stopwatch()..start(); final log = <String>[]; var waits = false;
    p.setLogLevel(LogLevel.debug);
    p.stream.log.listen((e) { final t = e.text.trim(); waits |= t.contains('waiting to read again');
      if (RegExp('cplayer|ffmpeg|lavf|cache|demux|stream').hasMatch(e.prefix)) log.add('${w.elapsedMilliseconds} [${e.prefix}] $t'); });
    p.stream.networkWait.listen((e) => log.add('${w.elapsedMilliseconds} WAIT ${e.phase.name} ${e.attempt} ${e.cause}'));
    p.stream.endFile.listen((e) => log.add('${w.elapsedMilliseconds} END ${e.reason.name}'));
    server.bytesPerSecond = 40000;
    await p.setNetworkTimeout(const Duration(seconds: 2));
    await p.open(Media(server.url('a.m3u8')), play: false);
    await p.analysis.openTrack();
    await waitUntil(() => server.gets('/seg3.aac').isNotEmpty, interval: const Duration(milliseconds: 1));
    await Future<void>.delayed(Duration(milliseconds: ms));
    final at = w.elapsedMilliseconds; log.add('$at CUT');
    server.goDown(const Duration(minutes: 5)); await server.closeOpenConnections();
    final until = DateTime.now().add(const Duration(seconds: 15));
    while (!waits && DateTime.now().isBefore(until)) await Future<void>.delayed(const Duration(milliseconds: 20));
    print('MS $ms waits=$waits after ${w.elapsedMilliseconds - at} buffer=${p.state.network.buffer} wait=${p.state.network.wait.phase.name} refused=${server.refused} gets=${[for (var i=0;i<8;i++) server.gets('/seg$i.aac').length]}');
    if (!waits || Platform.environment['LOUD'] != null) print('${log.join('\n')}\n${server.describeTimeline()}');
    await p.dispose(); await server.close();
  }, timeout: const Timeout(Duration(seconds: 40)));
});
