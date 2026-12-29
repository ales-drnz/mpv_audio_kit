// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

// The mpv properties each setter writes, and nothing else: a setter that
// wrote another valid property, or a yes for a no, would keep its state
// right and pass every test that reads the state. Every value is off its
// default. That mpv takes the names is for the runtime tests.

import 'package:flutter_test/flutter_test.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:mpv_audio_kit/src/internals/event_loop/event_logic.dart';

import '../../_helpers/fake_mpv.dart';

typedef _Row = (String, Future<void> Function(Player p), Map<String, String>);

final _rows = <_Row>[
  ('setVolume', (p) => p.setVolume(42), {'options/volume': '42.0'}),
  ('setRate', (p) => p.setRate(1.25), {'speed': '1.25'}),
  ('setPitch', (p) => p.setPitch(1.5), {'pitch': '1.5'}),
  ('setMute', (p) => p.setMute(true), {'mute': 'yes'}),
  (
    'setPitchCorrection',
    (p) => p.setPitchCorrection(false),
    {'audio-pitch-correction': 'no'},
  ),
  (
    'setAudioDelay',
    (p) => p.setAudioDelay(const Duration(milliseconds: 250)),
    {'audio-delay': '0.250000'},
  ),
  ('setGapless', (p) => p.setGapless(Gapless.yes), {'gapless-audio': 'yes'}),
  (
    'setReplayGain',
    (p) => p.setReplayGain(
      const ReplayGainSettings(
        mode: ReplayGain.album,
        preamp: 3,
        clip: true,
        fallback: -6,
      ),
    ),
    {
      'replaygain': 'album',
      'replaygain-preamp': '3.0',
      'replaygain-clip': 'yes',
      'replaygain-fallback': '-6.0',
    },
  ),
  (
    'setVolumeGain',
    (p) => p.setVolumeGain(-3),
    {'options/volume-gain': '-3.0'},
  ),
  (
    'setVolumeGainMin',
    (p) => p.setVolumeGainMin(-40),
    {'volume-gain-min': '-40.0'},
  ),
  (
    'setVolumeGainMax',
    (p) => p.setVolumeGainMax(6),
    {'volume-gain-max': '6.0'},
  ),
  ('setVolumeMax', (p) => p.setVolumeMax(150), {'volume-max': '150.0'}),
  ('setSystemVolume', (p) => p.setSystemVolume(33), {'ao-volume': '33.0'}),
  ('setSystemMute', (p) => p.setSystemMute(true), {'ao-mute': 'yes'}),
  (
    'setAudioDevice',
    (p) => p.setAudioDevice(const Device(name: 'pulse/x', description: 'X')),
    {'audio-device': 'pulse/x'},
  ),
  (
    'setAudioExclusive',
    (p) => p.setAudioExclusive(true),
    {'audio-exclusive': 'yes'},
  ),
  (
    'setAudioMediaRole',
    (p) => p.setAudioMediaRole(true),
    {'audio-set-media-role': 'yes'},
  ),
  (
    'setAudioSpdif',
    (p) => p.setAudioSpdif({Spdif.ac3, Spdif.dtsHd}),
    {'audio-spdif': 'ac3,dts-hd'},
  ),
  (
    'setAudioSampleRate',
    (p) => p.setAudioSampleRate(48000),
    {'audio-samplerate': '48000'},
  ),
  (
    'setAudioFormat',
    (p) => p.setAudioFormat(Format.s16),
    {'audio-format': 's16'},
  ),
  (
    'setAudioChannels',
    (p) => p.setAudioChannels(Channels.stereo),
    {'audio-channels': 'stereo'},
  ),
  (
    'setAudioClientName',
    (p) => p.setAudioClientName('app'),
    {'audio-client-name': 'app'},
  ),
  ('setAudioDriver', (p) => p.setAudioDriver('null'), {'ao': 'null'}),
  (
    'setCache',
    (p) => p.setCache(
      const CacheSettings(
        mode: Cache.yes,
        secs: Duration(seconds: 90),
        onDisk: true,
        pause: false,
        pauseWait: Duration(seconds: 4),
        pauseInitial: true,
      ),
    ),
    {
      'cache': 'yes',
      'cache-secs': '90.000000',
      'cache-on-disk': 'yes',
      'cache-pause': 'no',
      'cache-pause-wait': '4.000000',
      'cache-pause-initial': 'yes',
    },
  ),
  (
    'setDemuxer',
    (p) => p.setDemuxer(
      const DemuxerSettings(
        maxBytes: 1000001,
        maxBackBytes: 2000002,
        readahead: Duration(seconds: 7),
      ),
    ),
    {
      'demuxer-max-bytes': '1000001',
      'demuxer-max-back-bytes': '2000002',
      'demuxer-readahead-secs': '7.000000',
    },
  ),
  (
    'setAudioBuffer',
    (p) => p.setAudioBuffer(const Duration(milliseconds: 300)),
    {'audio-buffer': '0.300000'},
  ),
  (
    'setAudioStreamSilence',
    (p) => p.setAudioStreamSilence(true),
    {'audio-stream-silence': 'yes'},
  ),
  (
    'setNetworkTimeout',
    (p) => p.setNetworkTimeout(const Duration(seconds: 17)),
    {'network-timeout': '17.000000'},
  ),
  (
    'setNetworkRecovery',
    (p) => p.setNetworkRecovery(NetworkRecovery.off),
    {'network-hold': 'no'},
  ),
  ('setTlsVerify', (p) => p.setTlsVerify(false), {'tls-verify': 'no'}),
  (
    'setTlsCaFile',
    (p) => p.setTlsCaFile('/ca.pem'),
    {'tls-ca-file': '/ca.pem'},
  ),
  (
    'setHlsBitrate',
    (p) => p.setHlsBitrate(HlsBitrate.min),
    {'hls-bitrate': 'min'},
  ),
  ('setCookies', (p) => p.setCookies(true), {'cookies': 'yes'}),
  (
    'setHttpProxy',
    (p) => p.setHttpProxy('http://p:1'),
    {'http-proxy': 'http://p:1'},
  ),
  (
    'setAudioNullUntimed',
    (p) => p.setAudioNullUntimed(true),
    {'ao-null-untimed': 'yes'},
  ),
  (
    'setCoverArtAuto',
    (p) => p.setCoverArtAuto(Cover.fuzzy),
    {'cover-art-auto': 'fuzzy'},
  ),
  (
    'setLoop(file)',
    (p) => p.setLoop(Loop.file),
    {'loop-file': 'inf', 'loop-playlist': 'no'},
  ),
  (
    'setLoop(playlist)',
    (p) => p.setLoop(Loop.playlist),
    {'loop-file': 'no', 'loop-playlist': 'inf'},
  ),
  (
    'setLoop(off)',
    (p) => p.setLoop(Loop.off),
    {'loop-file': 'no', 'loop-playlist': 'no'},
  ),
  ('setShuffle', (p) => p.setShuffle(true), {'shuffle': 'yes'}),
  (
    'setPrefetchPlaylist',
    (p) => p.setPrefetchPlaylist(false),
    {'prefetch-playlist': 'no'},
  ),
  ('setChapter', (p) => p.setChapter(2), {'chapter': '2'}),
  (
    'setAbLoopA',
    (p) => p.setAbLoopA(const Duration(seconds: 1)),
    {'ab-loop-a': '1.000000'},
  ),
  ('setAbLoopA(null)', (p) => p.setAbLoopA(null), {'ab-loop-a': 'no'}),
  (
    'setAbLoopB',
    (p) => p.setAbLoopB(const Duration(seconds: 2)),
    {'ab-loop-b': '2.000000'},
  ),
  ('setAbLoopCount', (p) => p.setAbLoopCount(3), {'ab-loop-count': '3'}),
  (
    'setAbLoopCount(null)',
    (p) => p.setAbLoopCount(null),
    {'ab-loop-count': 'inf'},
  ),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final (name, call, wire) in _rows) {
    test(name, () async {
      final session = FakeMpvSession();
      final player = Player.withSession(session);
      addTearDown(player.dispose);
      await player.initialized;
      session.properties.clear();
      await call(player);
      expect(session.properties, wire);
    });
  }

  // The pump sends every change of these, also one equal to the last.
  test('kWrittenProps has the observed properties the setters write', () async {
    final session = FakeMpvSession();
    final player = Player.withSession(session);
    addTearDown(player.dispose);
    await player.initialized;
    final observed = {for (final o in session.recipe!.observes) o.name};
    final written = {
      for (final (_, _, wire) in _rows)
        for (final name in wire.keys) name.replaceFirst('options/', ''),
      // Set through a node write and through commands.
      'chapter-list',
      'stream-lavf-o',
    }.intersection(observed);
    expect(kWrittenProps, written);
  });

  test(
    'setTlsExtraCaFile adds the file to the options of the protocol',
    () async {
      final session = FakeMpvSession();
      final player = Player.withSession(session);
      addTearDown(player.dispose);
      await player.initialized;
      session.commands.clear();
      await player.setTlsExtraCaFile('/extra.pem');
      expect(session.commands, [
        ['change-list', 'stream-lavf-o', 'add', 'ca_extra_file=/extra.pem'],
      ]);
    },
  );
}
