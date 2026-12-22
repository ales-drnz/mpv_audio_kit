// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
//
// Dart-side unit tests for `MediaSessionController`. The OS play/pause
// state is driven by the `playWhenReady` (user intent) axis, which is
// stable across seeks, so no seek-transient masking is needed and the
// scrub-bar button never flickers. These tests pin that wiring: intent
// changes propagate, seek landings re-sync position, and a `core-idle`
// transient cannot reach the OS play state. The controller observes
// `playing` (core-idle inverted) only for `actualPlaying`, which gates
// the native side's position extrapolation.
//
// The native publish (composing `MPNowPlayingInfoCenter`) is covered by
// the real-framework suite under `test/media_session/darwin/`, and the
// full Dart→native→OS path by `test_app/integration_test/`. These run
// on any host under `flutter test`; they touch neither libmpv nor a
// platform channel.

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:mpv_audio_kit/src/media_session/artwork_cancel.dart';
import 'package:mpv_audio_kit/src/media_session/artwork_fetcher.dart';
import 'package:mpv_audio_kit/src/media_session/artwork_loader.dart';
import 'package:mpv_audio_kit/src/media_session/media_session_channel.dart';
import 'package:mpv_audio_kit/src/media_session/media_session_controller.dart';
import 'package:mpv_audio_kit/src/media_session/media_session_inputs.dart';

/// Records every call made to the [MediaSessionChannel] surface and
/// exposes a controllable [commandStream]. The controller-under-test
/// sees this as the real channel; production wires the real platform
/// channel here instead.
class _RecordingChannel extends MediaSessionChannel {
  final List<_Call> calls = [];
  final StreamController<MediaSessionCommand> _commands =
      StreamController<MediaSessionCommand>.broadcast();

  @override
  Stream<MediaSessionCommand> get commandStream => _commands.stream;

  final StreamController<void> resets = StreamController<void>.broadcast();

  @override
  Stream<void> get audioOutputResets => resets.stream;

  @override
  Future<bool> enable({
    required MediaSession session,
    required MediaSessionMetadataSnapshot metadata,
    required MediaSessionPlaybackSnapshot playback,
  }) async {
    calls.add(_Call('enable', {'playing': playback.playing}));
    return true;
  }

  @override
  Future<void> updateConfig(MediaSession session) async {
    calls.add(_Call('updateConfig', {'session': session}));
  }

  @override
  Future<void> updateMetadata(MediaSessionMetadataSnapshot metadata) async {
    calls.add(_Call('updateMetadata', {'metadata': metadata}));
  }

  @override
  Future<void> updatePlayback(MediaSessionPlaybackSnapshot playback) async {
    calls.add(
      _Call('updatePlayback', {
        'playing': playback.playing,
        'positionMs': playback.position.inMilliseconds,
        'rate': playback.rate,
        'completed': playback.completed,
        'snapshot': playback,
      }),
    );
  }

  @override
  Future<void> disable() async {
    calls.add(const _Call('disable', {}));
  }

  Future<void> close() async {
    await _commands.close();
    await resets.close();
  }

  List<_Call> callsOfType(String method) =>
      calls.where((c) => c.method == method).toList();
}

/// A native side that answers a metadata push (a cover of several MB)
/// only when [answered] completes.
class _SlowMetadataChannel extends _RecordingChannel {
  final answered = Completer<void>();

  @override
  Future<void> updateMetadata(MediaSessionMetadataSnapshot metadata) async {
    await super.updateMetadata(metadata);
    await answered.future;
  }
}

class _Call {
  final String method;
  final Map<String, Object?> args;
  const _Call(this.method, this.args);
  @override
  String toString() => '$method($args)';
}

/// Bundle of per-test stream controllers + a mutable [PlayerState]
/// used to fabricate the [MediaSessionInputs] the controller consumes.
/// The streams are only triggers — the controller reads truth from
/// [state] at push time, so tests drive behaviour by mutating [state]
/// then firing the matching stream.
class _Rig {
  final playWhenReady = StreamController<bool>.broadcast();
  final playing = StreamController<bool>.broadcast();
  final buffering = StreamController<bool>.broadcast();
  final rate = StreamController<double>.broadcast();
  final seekCompleted = StreamController<void>.broadcast();
  final seekable = StreamController<bool>.broadcast();
  final loop = StreamController<Loop>.broadcast();
  final shuffle = StreamController<bool>.broadcast();
  final duration = StreamController<Duration>.broadcast();
  final metadata = StreamController<Map<String, String>>.broadcast();
  final coverArt = StreamController<CoverArt?>.broadcast();
  final mediaTitle = StreamController<String>.broadcast();
  final playlist = StreamController<Playlist>.broadcast();
  final mediaSession = StreamController<MediaSession?>.broadcast();

  PlayerState state = const PlayerState(
    settings: PlayerSettings(mediaSession: MediaSession()),
  );

  MediaSessionInputs get inputs => MediaSessionInputs(
    playWhenReady: playWhenReady.stream,
    playing: playing.stream,
    buffering: buffering.stream,
    rate: rate.stream,
    seekCompleted: seekCompleted.stream,
    seekable: seekable.stream,
    loop: loop.stream,
    shuffle: shuffle.stream,
    duration: duration.stream,
    metadata: metadata.stream,
    coverArt: coverArt.stream,
    mediaTitle: mediaTitle.stream,
    playlist: playlist.stream,
    mediaSession: mediaSession.stream,
  );

  Future<void> dispose() async {
    await playWhenReady.close();
    await playing.close();
    await buffering.close();
    await rate.close();
    await seekCompleted.close();
    await seekable.close();
    await loop.close();
    await shuffle.close();
    await duration.close();
    await metadata.close();
    await coverArt.close();
    await mediaTitle.close();
    await playlist.close();
    await mediaSession.close();
  }
}

Future<MediaSessionController> _buildController({
  required _Rig rig,
  required _RecordingChannel channel,
  void Function(MediaSessionCommand)? onCommand,
  void Function()? onAudioOutputReset,
  ArtworkFetcher? artworkFetcher,
  ArtworkLoader? artworkLoader,
  Duration artworkRetryAfter = const Duration(seconds: 30),
}) => MediaSessionController.create(
  stateSnapshot: () => rig.state,
  inputs: rig.inputs,
  onCommand: onCommand ?? (_) {},
  onAudioOutputReset: onAudioOutputReset,
  channel: channel,
  artworkFetcher: artworkFetcher,
  artworkLoader: artworkLoader,
  artworkRetryAfter: artworkRetryAfter,
);

/// Pumps the Dart event loop until microtasks and any pending `await`
/// resumes have settled. Required after firing a stream event before
/// asserting on side effects.
Future<void> _settle() => pumpEventQueue();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // Silence MissingPluginException from the real channel when the
  // controller is built — we only assert on the recording channel.
  setUpAll(() {
    const ch = MethodChannel('mpv_audio_kit/media_session');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(ch, (call) async => null);
  });

  group('MediaSessionController — intent axis (no seek flicker)', () {
    test('an intent change is published with the new value', () async {
      final rig = _Rig();
      final ch = _RecordingChannel();
      addTearDown(rig.dispose);
      addTearDown(ch.close);
      final controller = await _buildController(rig: rig, channel: ch);
      addTearDown(controller.dispose);
      ch.calls.clear();

      rig.state = const PlayerState(
        playback: PlaybackState(playWhenReady: true),
        settings: PlayerSettings(mediaSession: MediaSession()),
      );
      rig.playWhenReady.add(true);
      await _settle();

      final updates = ch.callsOfType('updatePlayback');
      expect(updates.length, 1);
      expect(updates.single.args['playing'], true);
    });

    test(
      'the published play state tracks playWhenReady, NOT core-idle',
      () async {
        // The whole point: while seeking, mpv flips core-idle (state.playing)
        // but leaves intent (playWhenReady) alone. The published `playing`
        // comes from the intent; `playing` reaches only `actualPlaying`.
        // So a state where playing=false but the user intends play
        // publishes playing=true, which keeps the OS button from
        // flickering.
        final rig = _Rig();
        final ch = _RecordingChannel();
        addTearDown(rig.dispose);
        addTearDown(ch.close);
        final controller = await _buildController(rig: rig, channel: ch);
        addTearDown(controller.dispose);
        ch.calls.clear();

        // Mid-seek snapshot: core-idle has driven playing=false, but the
        // user still intends to play, and a seek is in flight.
        rig.state = const PlayerState(
          playback: PlaybackState(playWhenReady: true, seeking: true),
          settings: PlayerSettings(mediaSession: MediaSession()),
        );
        // A seek landing re-syncs position; intent is unchanged.
        rig.seekCompleted.add(null);
        await _settle();

        final updates = ch.callsOfType('updatePlayback');
        expect(updates.length, 1);
        expect(
          updates.single.args['playing'],
          true,
          reason: 'intent (playWhenReady) drives the button, not core-idle',
        );
      },
    );

    test('seekCompleted re-syncs the landed position', () async {
      final rig = _Rig();
      final ch = _RecordingChannel();
      addTearDown(rig.dispose);
      addTearDown(ch.close);
      final controller = await _buildController(rig: rig, channel: ch);
      addTearDown(controller.dispose);
      ch.calls.clear();

      rig.state = const PlayerState(
        playback: PlaybackState(
          playWhenReady: true,
          position: Duration(seconds: 60),
        ),
        settings: PlayerSettings(mediaSession: MediaSession()),
      );
      rig.seekCompleted.add(null);
      await _settle();

      final updates = ch.callsOfType('updatePlayback');
      expect(updates.length, 1);
      expect(updates.single.args['positionMs'], 60000);
      expect(updates.single.args['playing'], true);
      final snap =
          updates.single.args['snapshot'] as MediaSessionPlaybackSnapshot;
      expect(
        snap.seek,
        true,
        reason: 'a seek landing must flag seek=true so MPRIS emits Seeked',
      );
    });

    test('a non-seek push (intent change) carries seek=false', () async {
      final rig = _Rig();
      final ch = _RecordingChannel();
      addTearDown(rig.dispose);
      addTearDown(ch.close);
      final controller = await _buildController(rig: rig, channel: ch);
      addTearDown(controller.dispose);
      ch.calls.clear();

      rig.state = const PlayerState(
        playback: PlaybackState(playWhenReady: true),
        settings: PlayerSettings(mediaSession: MediaSession()),
      );
      rig.playWhenReady.add(true);
      await _settle();

      final snap =
          ch.callsOfType('updatePlayback').single.args['snapshot']
              as MediaSessionPlaybackSnapshot;
      expect(
        snap.seek,
        false,
        reason: 'only seek landings flag seek; a play/pause must not',
      );
    });

    test(
      'end-of-content carries completed=true on the playback snapshot',
      () async {
        // At true EOF the eof-reached hook releases playWhenReady (→ false) and
        // sets state.completed. That playWhenReady flip drives the playback push,
        // so the completed flag must ride that same snapshot — the native side
        // maps it to STATE_ENDED (Android) / Stopped+empty Metadata (Linux).
        final rig = _Rig();
        final ch = _RecordingChannel();
        addTearDown(rig.dispose);
        addTearDown(ch.close);
        final controller = await _buildController(rig: rig, channel: ch);
        addTearDown(controller.dispose);
        ch.calls.clear();

        rig.state = const PlayerState(
          playback: PlaybackState(
            position: Duration(seconds: 30),
            completed: true,
          ),
          settings: PlayerSettings(mediaSession: MediaSession()),
        );
        rig.playWhenReady.add(false);
        await _settle();

        final updates = ch.callsOfType('updatePlayback');
        expect(updates.length, 1);
        expect(updates.single.args['playing'], false);
        expect(
          updates.single.args['completed'],
          true,
          reason:
              'completed must reach native so it can render a terminal state',
        );

        // Falling edge: seeking back in clears completed and re-syncs.
        ch.calls.clear();
        rig.state = const PlayerState(
          playback: PlaybackState(
            playWhenReady: true,
            position: Duration(seconds: 5),
          ),
          settings: PlayerSettings(mediaSession: MediaSession()),
        );
        rig.seekCompleted.add(null);
        await _settle();
        expect(
          ch.callsOfType('updatePlayback').single.args['completed'],
          false,
          reason: 'seeking back in clears the terminal flag',
        );
      },
    );

    test('a genuine pause (intent=false) propagates immediately', () async {
      final rig = _Rig();
      final ch = _RecordingChannel();
      addTearDown(rig.dispose);
      addTearDown(ch.close);
      rig.state = const PlayerState(
        playback: PlaybackState(playWhenReady: true),
        settings: PlayerSettings(mediaSession: MediaSession()),
      );
      final controller = await _buildController(rig: rig, channel: ch);
      addTearDown(controller.dispose);
      ch.calls.clear();

      // User pauses: intent flips false, even while seeking.
      rig.state = const PlayerState(
        playback: PlaybackState(seeking: true),
        settings: PlayerSettings(mediaSession: MediaSession()),
      );
      rig.playWhenReady.add(false);
      await _settle();

      final updates = ch.callsOfType('updatePlayback');
      expect(updates.length, 1);
      expect(
        updates.single.args['playing'],
        false,
        reason: 'a real pause must reach the OS even during a seek',
      );
    });
  });

  group('MediaSessionController — lifecycle', () {
    test('create() calls enable() with the initial state', () async {
      final rig = _Rig();
      final ch = _RecordingChannel();
      addTearDown(rig.dispose);
      addTearDown(ch.close);

      final controller = await _buildController(rig: rig, channel: ch);
      addTearDown(controller.dispose);

      expect(ch.callsOfType('enable').length, 1);
    });

    test(
      'if mediaSession is null in state, no enable() is dispatched',
      () async {
        final rig = _Rig();
        rig.state = const PlayerState(); // mediaSession defaults to null
        final ch = _RecordingChannel();
        addTearDown(rig.dispose);
        addTearDown(ch.close);

        final controller = await _buildController(rig: rig, channel: ch);
        addTearDown(controller.dispose);

        expect(ch.callsOfType('enable'), isEmpty);
      },
    );

    test(
      'a new MediaSession on the mediaSession stream triggers updateConfig',
      () async {
        final rig = _Rig();
        final ch = _RecordingChannel();
        addTearDown(rig.dispose);
        addTearDown(ch.close);

        final controller = await _buildController(rig: rig, channel: ch);
        addTearDown(controller.dispose);

        ch.calls.clear(); // ignore initial enable()
        rig.mediaSession.add(const MediaSession(title: 'changed'));
        await _settle();

        expect(ch.callsOfType('updateConfig').length, 1);
      },
    );

    test('changing a metadata override re-pushes metadata (not just config) '
        'so the override reaches the OS', () async {
      final rig = _Rig();
      final ch = _RecordingChannel();
      addTearDown(rig.dispose);
      addTearDown(ch.close);
      final controller = await _buildController(rig: rig, channel: ch);
      addTearDown(controller.dispose);
      ch.calls.clear(); // ignore initial enable()

      // setMediaSession(copyWith(title: 'X')) updates state synchronously
      // then emits on the mediaSession stream. The override lives in the
      // METADATA snapshot (not the config map), so an updateMetadata
      // carrying the new title must be pushed — regression guard: a
      // config-only push would leave the override invisible to the OS.
      const session = MediaSession(title: 'Custom Title');
      rig.state = const PlayerState(
        settings: PlayerSettings(mediaSession: session),
      );
      rig.mediaSession.add(session);
      await _settle();

      expect(ch.callsOfType('updateConfig').length, 1);
      final metaCalls = ch.callsOfType('updateMetadata');
      expect(
        metaCalls.length,
        1,
        reason: 'an override change must push a fresh metadata snapshot',
      );
      final snap =
          metaCalls.single.args['metadata'] as MediaSessionMetadataSnapshot;
      expect(snap.title, 'Custom Title');
    });
  });

  group('MediaSessionController — flush', () {
    const next = PlayerState(
      playback: PlaybackState(playWhenReady: true),
      file: FileState(metadata: {'title': 'Next'}),
      settings: PlayerSettings(mediaSession: MediaSession()),
    );

    test('the play state does not wait for the native side to answer the '
        'metadata push', () async {
      final rig = _Rig();
      final ch = _SlowMetadataChannel();
      addTearDown(rig.dispose);
      addTearDown(ch.close);
      final controller = await _buildController(rig: rig, channel: ch);
      addTearDown(controller.dispose);
      await _settle();
      ch.calls.clear();

      // The end of a track's loading marks both in one flush.
      rig.state = next;
      rig.buffering.add(false);
      await _settle();

      expect(ch.calls.map((c) => c.method), [
        'updateMetadata',
        'updatePlayback',
      ], reason: 'both sent, metadata first, with its answer still pending');
      ch.answered.complete();
    });

    test('nothing is pushed after the disable of a dispose that arrives '
        'while a push is unanswered', () async {
      final rig = _Rig();
      final ch = _SlowMetadataChannel();
      addTearDown(rig.dispose);
      addTearDown(ch.close);
      final controller = await _buildController(rig: rig, channel: ch);
      await _settle();
      ch.calls.clear();

      rig.state = next;
      rig.buffering.add(false);
      await _settle();
      await controller.dispose();
      ch.answered.complete();
      await _settle();

      expect(ch.calls.last.method, 'disable');
    });
  });

  group('MediaSessionController — playback signal fan-in', () {
    test('playWhenReady change triggers updatePlayback', () async {
      final rig = _Rig();
      final ch = _RecordingChannel();
      addTearDown(rig.dispose);
      addTearDown(ch.close);
      final controller = await _buildController(rig: rig, channel: ch);
      addTearDown(controller.dispose);
      ch.calls.clear();

      rig.state = const PlayerState(
        playback: PlaybackState(playWhenReady: true),
        settings: PlayerSettings(mediaSession: MediaSession()),
      );
      rig.playWhenReady.add(true);
      await _settle();

      expect(ch.callsOfType('updatePlayback').length, 1);
    });

    test(
      'seekable/loop/shuffle changes in one turn coalesce into one push',
      () async {
        // Several playback signals fired in the same microtask turn collapse
        // into a single updatePlayback (the OS only needs the resolved snapshot).
        final rig = _Rig();
        final ch = _RecordingChannel();
        addTearDown(rig.dispose);
        addTearDown(ch.close);
        final controller = await _buildController(rig: rig, channel: ch);
        addTearDown(controller.dispose);
        ch.calls.clear();

        rig.seekable.add(false);
        rig.loop.add(Loop.file);
        rig.shuffle.add(true);
        await _settle();

        expect(
          ch.callsOfType('updatePlayback').length,
          1,
          reason: 'same-turn playback signals coalesce',
        );
      },
    );

    test('a playlist change pushes the playback: next, previous and the '
        'queue a stopped session can play', () async {
      final rig = _Rig();
      final ch = _RecordingChannel();
      addTearDown(rig.dispose);
      addTearDown(ch.close);
      rig.state = const PlayerState(
        playback: PlaybackState(playlist: Playlist([Media('a'), Media('b')])),
        settings: PlayerSettings(mediaSession: MediaSession()),
      );
      final controller = await _buildController(rig: rig, channel: ch);
      addTearDown(controller.dispose);
      ch.calls.clear();

      rig.state = const PlayerState(
        settings: PlayerSettings(mediaSession: MediaSession()),
      );
      rig.playlist.add(Playlist.empty);
      await _settle();

      final pushes = ch.callsOfType('updatePlayback');
      expect(pushes, isNotEmpty, reason: 'the playlist change is pushed');
      final last =
          pushes.last.args['snapshot']! as MediaSessionPlaybackSnapshot;
      expect(last.queued, isFalse);
    });

    test(
      'metadata signals in one turn coalesce into one updateMetadata',
      () async {
        // A file-load fans out across duration/metadata/coverArt/mediaTitle
        // in one turn — they collapse into a single push so the cover art ships
        // once, not 4×.
        final rig = _Rig();
        final ch = _RecordingChannel();
        addTearDown(rig.dispose);
        addTearDown(ch.close);
        final controller = await _buildController(rig: rig, channel: ch);
        addTearDown(controller.dispose);
        ch.calls.clear();

        // A genuine state change so the dedup doesn't suppress the push.
        rig.state = const PlayerState(
          playback: PlaybackState(duration: Duration(seconds: 30)),
          file: FileState(metadata: {'title': 'X'}),
          settings: PlayerSettings(mediaSession: MediaSession()),
        );
        rig.duration.add(const Duration(seconds: 30));
        rig.metadata.add(const {'title': 'X'});
        rig.coverArt.add(null);
        rig.mediaTitle.add('X');
        await _settle();

        expect(
          ch.callsOfType('updateMetadata').length,
          1,
          reason: 'same-turn metadata signals coalesce into one push',
        );
      },
    );

    test('actualPlaying + buffering ride the playback snapshot', () async {
      // The OS button binds to intent (playing=playWhenReady), but the native
      // side needs the actual-output axis to gate scrub extrapolation and show
      // a loading state — those travel as actualPlaying / buffering.
      final rig = _Rig();
      final ch = _RecordingChannel();
      addTearDown(rig.dispose);
      addTearDown(ch.close);
      final controller = await _buildController(rig: rig, channel: ch);
      addTearDown(controller.dispose);
      ch.calls.clear();

      // Intending to play, but no actual output yet and buffering: button stays
      // "play" (intent), but the snapshot reflects the stall.
      rig.state = const PlayerState(
        playback: PlaybackState(playWhenReady: true),
        network: NetworkState(buffering: true),
        settings: PlayerSettings(mediaSession: MediaSession()),
      );
      rig.buffering.add(true);
      await _settle();

      final snap =
          ch.callsOfType('updatePlayback').last.args['snapshot']
              as MediaSessionPlaybackSnapshot;
      expect(snap.playing, true, reason: 'intent axis stays true');
      expect(
        snap.actualPlaying,
        false,
        reason: 'no actual output during stall',
      );
      expect(snap.buffering, true);
    });

    test('seekable keeps its value while the next track loads', () async {
      final rig = _Rig();
      final ch = _RecordingChannel();
      addTearDown(rig.dispose);
      addTearDown(ch.close);
      rig.state = const PlayerState(
        playback: PlaybackState(seekable: true),
        settings: PlayerSettings(mediaSession: MediaSession()),
      );
      final controller = await _buildController(rig: rig, channel: ch);
      addTearDown(controller.dispose);
      ch.calls.clear();

      bool lastSeekable() =>
          (ch.callsOfType('updatePlayback').last.args['snapshot']
                  as MediaSessionPlaybackSnapshot)
              .seekable;

      // mpv reports the old file's seekable unavailable inside the load.
      rig.state = const PlayerState(
        network: NetworkState(buffering: true),
        settings: PlayerSettings(mediaSession: MediaSession()),
      );
      rig.buffering.add(true);
      rig.seekable.add(false);
      await _settle();
      expect(lastSeekable(), isTrue, reason: 'not a live stream meanwhile');

      // The loaded file is a live stream after all.
      rig.state = const PlayerState(
        settings: PlayerSettings(mediaSession: MediaSession()),
      );
      rig.buffering.add(false);
      await _settle();
      expect(lastSeekable(), isFalse);
    });

    test(
      'hasNext/hasPrevious reflect playlist bounds, loop, and single-item',
      () async {
        final rig = _Rig();
        final ch = _RecordingChannel();
        addTearDown(rig.dispose);
        addTearDown(ch.close);
        final controller = await _buildController(rig: rig, channel: ch);
        addTearDown(controller.dispose);

        const media = [Media('a'), Media('b'), Media('c')];

        // Middle of a multi-item playlist → both available.
        rig.state = const PlayerState(
          playback: PlaybackState(playlist: Playlist(media, index: 1)),
          settings: PlayerSettings(mediaSession: MediaSession()),
        );
        rig.playWhenReady.add(true);
        await _settle();
        var snap =
            ch.callsOfType('updatePlayback').last.args['snapshot']
                as MediaSessionPlaybackSnapshot;
        expect(snap.hasPrevious, true);
        expect(snap.hasNext, true);

        // Last item, loop off → no next.
        ch.calls.clear();
        rig.state = const PlayerState(
          playback: PlaybackState(playlist: Playlist(media, index: 2)),
          settings: PlayerSettings(mediaSession: MediaSession()),
        );
        rig.playWhenReady.add(true);
        await _settle();
        snap =
            ch.callsOfType('updatePlayback').last.args['snapshot']
                as MediaSessionPlaybackSnapshot;
        expect(snap.hasNext, false, reason: 'last item, no loop');
        expect(snap.hasPrevious, true);

        // Last item but loop=playlist → next wraps.
        ch.calls.clear();
        rig.state = const PlayerState(
          playback: PlaybackState(
            playlist: Playlist(media, index: 2),
            loop: Loop.playlist,
          ),
          settings: PlayerSettings(mediaSession: MediaSession()),
        );
        rig.loop.add(Loop.playlist);
        await _settle();
        snap =
            ch.callsOfType('updatePlayback').last.args['snapshot']
                as MediaSessionPlaybackSnapshot;
        expect(snap.hasNext, true, reason: 'loop=playlist wraps');

        // Single item → stays navigable (external queue can drive it).
        ch.calls.clear();
        rig.state = const PlayerState(
          playback: PlaybackState(playlist: Playlist([Media('only')])),
          settings: PlayerSettings(mediaSession: MediaSession()),
        );
        rig.playWhenReady.add(true);
        await _settle();
        snap =
            ch.callsOfType('updatePlayback').last.args['snapshot']
                as MediaSessionPlaybackSnapshot;
        expect(snap.hasNext, true, reason: 'single item stays navigable');
        expect(snap.hasPrevious, true);
      },
    );

    test('an unchanged metadata snapshot is not re-pushed (dedup)', () async {
      // Re-firing a metadata signal that resolves to the same snapshot
      // (same title/artist/album/duration/cover identity) must not re-ship.
      final rig = _Rig();
      final ch = _RecordingChannel();
      addTearDown(rig.dispose);
      addTearDown(ch.close);
      rig.state = const PlayerState(
        file: FileState(metadata: {'title': 'Steady'}),
        settings: PlayerSettings(mediaSession: MediaSession()),
      );
      final controller = await _buildController(rig: rig, channel: ch);
      addTearDown(controller.dispose);
      ch.calls.clear(); // ignore the initial enable

      // Nothing in state changed — a bare signal must not produce a push.
      rig.metadata.add(const {'title': 'Steady'});
      await _settle();

      expect(
        ch.callsOfType('updateMetadata'),
        isEmpty,
        reason: 'identical snapshot must be deduped',
      );
    });
  });

  group('MediaSessionController — track change', () {
    test('metadata is held while a track loads and pushed once at the '
        'end', () async {
      final rig = _Rig();
      final ch = _RecordingChannel();
      addTearDown(rig.dispose);
      addTearDown(ch.close);
      rig.state = const PlayerState(
        playback: PlaybackState(duration: Duration(seconds: 3)),
        file: FileState(metadata: {'title': 'Old', 'artist': 'A'}),
        settings: PlayerSettings(mediaSession: MediaSession()),
      );
      final controller = await _buildController(rig: rig, channel: ch);
      addTearDown(controller.dispose);
      ch.calls.clear();

      // START_FILE, then mpv reports the old file's values unavailable.
      rig.state = const PlayerState(
        playback: PlaybackState(duration: Duration(seconds: 3)),
        network: NetworkState(buffering: true),
        file: FileState(metadata: {'title': 'Old', 'artist': 'A'}),
        settings: PlayerSettings(mediaSession: MediaSession()),
      );
      rig.buffering.add(true);
      rig.state = const PlayerState(
        network: NetworkState(buffering: true),
        settings: PlayerSettings(mediaSession: MediaSession()),
      );
      rig.duration.add(Duration.zero);
      rig.metadata.add(const {});
      await _settle();
      expect(
        ch.callsOfType('updateMetadata'),
        isEmpty,
        reason: 'the gap between two tracks must not reach the OS',
      );

      // The new file's values, then FILE_LOADED ends loading.
      rig.state = const PlayerState(
        playback: PlaybackState(duration: Duration(seconds: 5)),
        network: NetworkState(buffering: true),
        file: FileState(metadata: {'title': 'New', 'artist': 'B'}),
        settings: PlayerSettings(mediaSession: MediaSession()),
      );
      rig.metadata.add(const {'title': 'New', 'artist': 'B'});
      rig.duration.add(const Duration(seconds: 5));
      await _settle();
      expect(ch.callsOfType('updateMetadata'), isEmpty);

      rig.state = const PlayerState(
        playback: PlaybackState(duration: Duration(seconds: 5)),
        file: FileState(metadata: {'title': 'New', 'artist': 'B'}),
        settings: PlayerSettings(mediaSession: MediaSession()),
      );
      rig.buffering.add(false);
      await _settle();
      final pushes = ch.callsOfType('updateMetadata');
      expect(pushes, hasLength(1));
      final snap =
          pushes.single.args['metadata']! as MediaSessionMetadataSnapshot;
      expect(snap.title, 'New');
      expect(snap.artist, 'B');
      expect(snap.duration, const Duration(seconds: 5));
    });

    test('the metadata of an entry that waits for the network to open is '
        'pushed while it waits', () async {
      final rig = _Rig();
      final ch = _RecordingChannel();
      addTearDown(rig.dispose);
      addTearDown(ch.close);
      rig.state = const PlayerState(
        file: FileState(metadata: {'title': 'Old'}),
        settings: PlayerSettings(mediaSession: MediaSession()),
      );
      final controller = await _buildController(rig: rig, channel: ch);
      addTearDown(controller.dispose);
      ch.calls.clear();

      rig.state = const PlayerState(
        network: NetworkState(
          buffering: true,
          wait: NetworkWait(phase: NetworkWaitPhase.waiting),
        ),
        file: FileState(metadata: {'title': 'New'}),
        settings: PlayerSettings(mediaSession: MediaSession()),
      );
      rig.metadata.add(const {'title': 'New'});
      rig.buffering.add(true);
      await _settle();
      final pushes = ch.callsOfType('updateMetadata');
      expect(pushes, hasLength(1));
      final snap =
          pushes.single.args['metadata']! as MediaSessionMetadataSnapshot;
      expect(snap.title, 'New');
    });
  });

  group('MediaSessionController — rich metadata', () {
    test(
      'track/disc/albumArtist/genre/url are derived from mpv tags',
      () async {
        final rig = _Rig();
        final ch = _RecordingChannel();
        addTearDown(rig.dispose);
        addTearDown(ch.close);
        final controller = await _buildController(rig: rig, channel: ch);
        addTearDown(controller.dispose);
        ch.calls.clear();

        rig.state = const PlayerState(
          playback: PlaybackState(
            playlist: Playlist([Media('file:///music/song.flac')]),
          ),
          file: FileState(
            metadata: {
              'title': 'Song',
              'album_artist': 'The Band',
              'genre': 'Metal',
              'track': '3/12', // leading int parsed
              'disc': '1',
            },
          ),
          settings: PlayerSettings(mediaSession: MediaSession()),
        );
        rig.metadata.add(const {'title': 'Song'});
        await _settle();

        final snap =
            ch.callsOfType('updateMetadata').last.args['metadata']
                as MediaSessionMetadataSnapshot;
        expect(snap.trackNumber, 3);
        expect(snap.discNumber, 1);
        expect(snap.albumArtist, 'The Band');
        expect(snap.genre, 'Metal');
        expect(snap.url, 'file:///music/song.flac');
      },
    );
  });

  group('MediaSessionController — metadata & queue resolution', () {
    test('artwork override resolves none / embedded / custom', () async {
      final rig = _Rig();
      final ch = _RecordingChannel();
      addTearDown(rig.dispose);
      addTearDown(ch.close);

      final embedded = CoverArt(
        bytes: Uint8List.fromList(const [1, 2, 3]),
        mimeType: 'image/png',
      );
      final custom = CoverArt(
        bytes: Uint8List.fromList(const [9, 9]),
        mimeType: 'image/jpeg',
      );

      // Neutral baseline so each phase below is a genuine snapshot change
      // (distinct titles defeat the dedup between phases).
      final controller = await _buildController(rig: rig, channel: ch);
      addTearDown(controller.dispose);
      ch.calls.clear();

      // none → null even when an embedded cover is present.
      rig.state = PlayerState(
        file: FileState(coverArt: embedded, metadata: const {'title': 'p1'}),
        settings: const PlayerSettings(
          mediaSession: MediaSession(artwork: MediaSessionArtwork.none),
        ),
      );
      rig.metadata.add(const {'title': 'p1'});
      await _settle();
      var snap =
          ch.callsOfType('updateMetadata').last.args['metadata']
              as MediaSessionMetadataSnapshot;
      expect(snap.artwork, isNull, reason: 'none suppresses artwork');

      // embedded → the file's cover.
      rig.state = PlayerState(
        file: FileState(coverArt: embedded, metadata: const {'title': 'p2'}),
        settings: const PlayerSettings(mediaSession: MediaSession()),
      );
      rig.metadata.add(const {'title': 'p2'});
      await _settle();
      snap =
          ch.callsOfType('updateMetadata').last.args['metadata']
              as MediaSessionMetadataSnapshot;
      expect(snap.artwork, embedded);

      // custom → the supplied image, ignoring the embedded cover.
      rig.state = PlayerState(
        file: FileState(coverArt: embedded, metadata: const {'title': 'p3'}),
        settings: PlayerSettings(
          mediaSession: MediaSession(
            artwork: MediaSessionArtwork.custom(custom),
          ),
        ),
      );
      rig.metadata.add(const {'title': 'p3'});
      await _settle();
      snap =
          ch.callsOfType('updateMetadata').last.args['metadata']
              as MediaSessionMetadataSnapshot;
      expect(snap.artwork, custom);
    });

    test(
      'uri override and extras[art] fallback arrive as bytes on Apple',
      () async {
        // The Apple plugin publishes bytes only: the package downloads the
        // URL, as on the other platforms (see the privacy group).
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final rig = _Rig();
        final ch = _RecordingChannel();
        addTearDown(rig.dispose);
        addTearDown(ch.close);

        final embedded = CoverArt(
          bytes: Uint8List.fromList(const [1, 2, 3]),
          mimeType: 'image/png',
        );
        final covers = {
          'https://art/1.jpg': CoverArt(
            bytes: Uint8List.fromList(const [1]),
            mimeType: 'image/jpeg',
          ),
          'https://art/2.png': CoverArt(
            bytes: Uint8List.fromList(const [2]),
            mimeType: 'image/png',
          ),
        };
        final fetched = <String>[];

        final controller = await _buildController(
          rig: rig,
          channel: ch,
          artworkFetcher: (uri, _) async {
            fetched.add(uri);
            return covers[uri];
          },
        );
        addTearDown(controller.dispose);
        ch.calls.clear();

        // Explicit uri override → its bytes, no URL on the wire.
        rig.state = PlayerState(
          file: const FileState(metadata: {'title': 'p1'}),
          settings: PlayerSettings(
            mediaSession: MediaSession(
              artwork: MediaSessionArtwork.uri(Uri.parse('https://art/1.jpg')),
            ),
          ),
        );
        rig.metadata.add(const {'title': 'p1'});
        await _settle();
        var snap =
            ch.callsOfType('updateMetadata').last.args['metadata']
                as MediaSessionMetadataSnapshot;
        expect(snap.artwork, covers['https://art/1.jpg']);

        // Default (embedded) with no embedded cover → fall back to the queue
        // item's extras['art'] (the transcoded-stream case).
        rig.state = const PlayerState(
          playback: PlaybackState(
            playlist: Playlist([
              Media(
                'https://server/stream',
                extras: {'art': 'https://art/2.png'},
              ),
            ]),
          ),
          file: FileState(metadata: {'title': 'p2'}),
          settings: PlayerSettings(mediaSession: MediaSession()),
        );
        rig.metadata.add(const {'title': 'p2'});
        await _settle();
        snap =
            ch.callsOfType('updateMetadata').last.args['metadata']
                as MediaSessionMetadataSnapshot;
        expect(
          snap.artwork,
          covers['https://art/2.png'],
          reason: 'no embedded cover falls back to extras[art]',
        );

        // An embedded cover still wins over extras['art'].
        rig.state = PlayerState(
          playback: const PlaybackState(
            playlist: Playlist([
              Media(
                'https://server/stream',
                extras: {'art': 'https://art/3.png'},
              ),
            ]),
          ),
          file: FileState(coverArt: embedded, metadata: const {'title': 'p3'}),
          settings: const PlayerSettings(mediaSession: MediaSession()),
        );
        rig.metadata.add(const {'title': 'p3'});
        await _settle();
        snap =
            ch.callsOfType('updateMetadata').last.args['metadata']
                as MediaSessionMetadataSnapshot;
        expect(snap.artwork, embedded);
        expect(fetched, ['https://art/1.jpg', 'https://art/2.png']);
      },
    );

    test(
      'title/artist/album fall back to queue-item extras for tag-less streams',
      () async {
        final rig = _Rig();
        final ch = _RecordingChannel();
        addTearDown(rig.dispose);
        addTearDown(ch.close);

        final controller = await _buildController(rig: rig, channel: ch);
        addTearDown(controller.dispose);
        ch.calls.clear();

        // A transcoded stream: no mpv tags, and media-title is the raw URL.
        // The consumer-attached extras supply the real text.
        rig.state = const PlayerState(
          playback: PlaybackState(
            playlist: Playlist([
              Media(
                'https://server/stream',
                extras: {
                  'title': 'Real Title',
                  'artist': 'Real Artist',
                  'album': 'Real Album',
                },
              ),
            ]),
          ),
          file: FileState(mediaTitle: 'https://server/stream'),
          settings: PlayerSettings(mediaSession: MediaSession()),
        );
        rig.mediaTitle.add('https://server/stream');
        await _settle();
        final snap =
            ch.callsOfType('updateMetadata').last.args['metadata']
                as MediaSessionMetadataSnapshot;
        expect(
          snap.title,
          'Real Title',
          reason: 'extras title beats the URL media-title',
        );
        expect(snap.artist, 'Real Artist');
        expect(snap.album, 'Real Album');
        expect(
          snap.albumArtist,
          'Real Artist',
          reason: 'album-artist line falls back to extras artist',
        );
      },
    );
  });
  group('MediaSessionController — network URL privacy', () {
    MediaSessionMetadataSnapshot lastSnap(_RecordingChannel ch) =>
        ch.callsOfType('updateMetadata').last.args['metadata']
            as MediaSessionMetadataSnapshot;

    test('a network item URI is not published as url', () async {
      final rig = _Rig();
      final ch = _RecordingChannel();
      addTearDown(rig.dispose);
      addTearDown(ch.close);
      final controller = await _buildController(rig: rig, channel: ch);
      addTearDown(controller.dispose);
      ch.calls.clear();

      rig.state = const PlayerState(
        playback: PlaybackState(
          playlist: Playlist([
            Media('https://nd.example/rest/stream.view?id=1&u=me&t=tok&s=salt'),
          ]),
        ),
        file: FileState(metadata: {'title': 'Song'}),
        settings: PlayerSettings(mediaSession: MediaSession()),
      );
      rig.metadata.add(const {'title': 'Song'});
      await _settle();
      expect(lastSnap(ch).url, isNull);

      rig.state = const PlayerState(
        playback: PlaybackState(
          playlist: Playlist([Media('/music/song.flac')]),
        ),
        file: FileState(metadata: {'title': 'Song'}),
        settings: PlayerSettings(mediaSession: MediaSession()),
      );
      rig.metadata.add(const {'title': 'Song'});
      await _settle();
      expect(
        lastSnap(ch).url,
        'file:///music/song.flac',
        reason: 'plain local paths are still published, as a file URI',
      );
    });

    test('a local path is published as a file URI', () async {
      // MPRIS wants a URI in xesam:url: a bare path is not one.
      final rig = _Rig();
      final ch = _RecordingChannel();
      addTearDown(rig.dispose);
      addTearDown(ch.close);
      final controller = await _buildController(rig: rig, channel: ch);
      addTearDown(controller.dispose);
      ch.calls.clear();

      Future<String?> urlOf(String uri) async {
        rig.state = PlayerState(
          playback: PlaybackState(playlist: Playlist([Media(uri)])),
          file: const FileState(metadata: {'title': 'Song'}),
          settings: const PlayerSettings(mediaSession: MediaSession()),
        );
        rig.metadata.add(const {'title': 'Song'});
        await _settle();
        return lastSnap(ch).url;
      }

      expect(
        await urlOf('/music/Città vecchia #1.flac'),
        'file:///music/Citt%C3%A0%20vecchia%20%231.flac',
      );
      expect(
        await urlOf('file:///music/a%20b.flac'),
        'file:///music/a%20b.flac',
        reason: 'a file URI already encoded is published as it is',
      );
      expect(
        await urlOf('file:///music/a b.flac'),
        'file:///music/a%20b.flac',
        reason: 'mpv opens a file URI with a raw space, a URI has none',
      );
      expect(
        await urlOf('file:///music/50% off.mp3'),
        'file:///music/50%25%20off.mp3',
      );
      expect(
        await urlOf('music/song.flac'),
        Uri.base.resolve('music/song.flac').toString(),
        reason: 'a relative path is the file mpv opens, under the cwd',
      );
      expect(await urlOf(r'C:\Music\song.flac'), 'file:///C:/Music/song.flac');
      // mpv takes all that follows file:// as the path, percent-decoded:
      // a # or a ? there is part of the name, not a fragment or a query.
      // Windows forbids a ? in a file name: no URI names such a path there.
      const named = 'file:///music/track%20%231%20%3Fa%2050%25.flac';
      final namedHere = Platform.isWindows ? null : named;
      expect(await urlOf('/music/track #1 ?a 50%.flac'), namedHere);
      expect(
        await urlOf('file:///music/track #1 ?a 50%.flac'),
        namedHere,
        reason: 'a # and a ? of a file URI belong to the path',
      );
      expect(await urlOf(named), namedHere);
      expect(
        await urlOf('file:///C:/Music/a #1.flac'),
        'file:///C:/Music/a%20%231.flac',
      );
      expect(
        await urlOf(r'C:\Music\a*b.flac'),
        isNull,
        reason: 'no URI names a path Windows forbids, and nothing throws',
      );
    });

    test('a URL-derived media-title loses its query and userinfo', () async {
      final rig = _Rig();
      final ch = _RecordingChannel();
      addTearDown(rig.dispose);
      addTearDown(ch.close);
      final controller = await _buildController(rig: rig, channel: ch);
      addTearDown(controller.dispose);
      ch.calls.clear();

      Future<String?> titleFor(String uri, String mediaTitle) async {
        rig.state = PlayerState(
          playback: PlaybackState(playlist: Playlist([Media(uri)])),
          file: FileState(mediaTitle: mediaTitle),
          settings: const PlayerSettings(mediaSession: MediaSession()),
        );
        rig.mediaTitle.add(mediaTitle);
        await _settle();
        return lastSnap(ch).title;
      }

      const stream = 'https://nd.example/rest/stream.view?id=1&u=me&t=tok&s=s';
      expect(
        await titleFor(stream, 'stream.view?id=1&u=me&t=tok&s=s'),
        'stream.view',
      );
      expect(
        await titleFor(
          'https://me:pw@radio.example/',
          'https://me:pw@radio.example/',
        ),
        'https://radio.example/',
      );
      expect(
        await titleFor(stream, 'Who Are You?'),
        'Who Are You?',
        reason: 'a real title with a question mark is kept',
      );
      expect(
        await titleFor('/music/a?b=c.flac', 'a?b=c.flac'),
        'a?b=c.flac',
        reason: 'local file names are never rewritten',
      );
    });

    test(
      'with a fetcher, remote artwork is downloaded, never passed as a URL',
      () async {
        final rig = _Rig();
        final ch = _RecordingChannel();
        addTearDown(rig.dispose);
        addTearDown(ch.close);

        final cover = CoverArt(
          bytes: Uint8List.fromList(const [7, 7]),
          mimeType: 'image/jpeg',
        );
        final pending = Completer<CoverArt?>();
        final fetched = <Uri>[];
        final controller = await _buildController(
          rig: rig,
          channel: ch,
          artworkFetcher: (uri, _) {
            fetched.add(Uri.parse(uri));
            return pending.future;
          },
        );
        addTearDown(controller.dispose);
        ch.calls.clear();

        const artUrl = 'https://nd.example/rest/getCoverArt.view?t=tok';
        rig.state = const PlayerState(
          playback: PlaybackState(
            playlist: Playlist([
              Media(
                'https://nd.example/rest/stream.view?id=1',
                extras: {'art': artUrl},
              ),
            ]),
          ),
          file: FileState(metadata: {'title': 'Song'}),
          settings: PlayerSettings(mediaSession: MediaSession()),
        );
        rig.metadata.add(const {'title': 'Song'});
        await _settle();
        var snap = lastSnap(ch);
        expect(snap.artwork, isNull, reason: 'no art while downloading');
        expect(fetched, [Uri.parse(artUrl)]);

        pending.complete(cover);
        await _settle();
        snap = lastSnap(ch);
        expect(snap.artwork, cover);

        // Another metadata tick reuses the download.
        rig.metadata.add(const {'title': 'Song'});
        await _settle();
        expect(fetched, hasLength(1));
      },
    );

    PlayerState track(String art) => PlayerState(
      playback: PlaybackState(
        playlist: Playlist([
          Media('https://nd.example/rest/stream.view', extras: {'art': art}),
        ]),
      ),
      file: const FileState(metadata: {'title': 'Song'}),
      settings: const PlayerSettings(mediaSession: MediaSession()),
    );

    test('going back to the track before loads its cover from the kept '
        'ones, not from the network', () async {
      final rig = _Rig();
      final ch = _RecordingChannel();
      addTearDown(rig.dispose);
      addTearDown(ch.close);

      final covers = <String, CoverArt>{};
      final fetched = <String>[];
      final controller = await _buildController(
        rig: rig,
        channel: ch,
        artworkFetcher: (url, _) async {
          fetched.add(url);
          return covers[url] = CoverArt(
            bytes: Uint8List.fromList([fetched.length]),
            mimeType: 'image/png',
          );
        },
      );
      addTearDown(controller.dispose);

      Future<void> play(String art) async {
        rig.state = track(art);
        rig.metadata.add(const {'title': 'Song'});
        await _settle();
      }

      const a = 'https://nd.example/a.jpg?t=tok';
      const b = 'https://nd.example/b.jpg?t=tok';
      await play(a);
      await play(b);
      expect(lastSnap(ch).artwork, same(covers[b]));
      await play(a);

      expect(fetched, [a, b], reason: 'the cover of a was kept');
      expect(lastSnap(ch).artwork, same(covers[a]));
    });

    test('a track change cancels the cover download in flight, and so does '
        'dispose', () async {
      final rig = _Rig();
      final ch = _RecordingChannel();
      addTearDown(rig.dispose);
      addTearDown(ch.close);

      final tokens = <String, ArtworkCancel>{};
      final controller = await _buildController(
        rig: rig,
        channel: ch,
        artworkLoader: ArtworkLoader((url, _, cancel) {
          tokens[url] = cancel;
          return Completer<CoverArt?>().future;
        }),
      );

      const a = 'https://nd.example/a.jpg';
      const b = 'https://nd.example/b.jpg';
      rig.state = track(a);
      rig.metadata.add(const {'title': 'Song'});
      await _settle();
      expect(tokens[a]!.isCancelled, isFalse);

      rig.state = track(b);
      rig.metadata.add(const {'title': 'Song'});
      await _settle();
      expect(tokens[a]!.isCancelled, isTrue, reason: 'a was skipped past');
      expect(tokens[b]!.isCancelled, isFalse);

      await controller.dispose();
      expect(tokens[b]!.isCancelled, isTrue);
    });

    test('a failed cover is fetched again, a few times at most', () async {
      final rig = _Rig();
      final ch = _RecordingChannel();
      addTearDown(rig.dispose);
      addTearDown(ch.close);

      final cover = CoverArt(
        bytes: Uint8List.fromList(const [5]),
        mimeType: 'image/png',
      );
      var calls = 0;
      var succeedOn = 2;
      final controller = await _buildController(
        rig: rig,
        channel: ch,
        artworkFetcher: (_, _) async => ++calls == succeedOn ? cover : null,
        artworkRetryAfter: const Duration(milliseconds: 20),
      );
      addTearDown(controller.dispose);

      Future<void> load(String art) async {
        rig.state = PlayerState(
          playback: PlaybackState(
            playlist: Playlist([
              Media(
                'https://nd.example/rest/stream.view',
                extras: {'art': art},
              ),
            ]),
          ),
          file: const FileState(metadata: {'title': 'Song'}),
          settings: const PlayerSettings(mediaSession: MediaSession()),
        );
        rig.metadata.add(const {'title': 'Song'});
        await _settle();
      }

      Future<void> until(bool Function() done) async {
        final deadline = DateTime.now().add(const Duration(seconds: 2));
        while (!done() && DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          await _settle();
        }
      }

      // Nothing about the track changes; only the retry brings the cover.
      await load('https://nd.example/a.jpg');
      await until(() => lastSnap(ch).artwork == cover);
      expect(calls, 2);
      expect(lastSnap(ch).artwork, cover);

      // A URL that keeps failing is tried three times, then left alone.
      calls = 0;
      succeedOn = -1;
      await load('https://nd.example/b.jpg');
      await until(() => calls >= 3);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await _settle();
      expect(calls, 3);
    });

    test(
      "the download gets the player's CA bundle, never its tls-verify",
      () async {
        final rig = _Rig();
        final ch = _RecordingChannel();
        addTearDown(rig.dispose);
        addTearDown(ch.close);

        final caFiles = <List<String>>[];
        final controller = await _buildController(
          rig: rig,
          channel: ch,
          artworkFetcher: (_, files) async {
            caFiles.add(files);
            return null;
          },
        );
        addTearDown(controller.dispose);

        rig.state = const PlayerState(
          playback: PlaybackState(
            playlist: Playlist([
              Media(
                'https://nd.example/rest/stream.view?id=1',
                extras: {'art': 'https://nd.example/cover.jpg'},
              ),
            ]),
          ),
          file: FileState(metadata: {'title': 'Song'}),
          settings: PlayerSettings(
            mediaSession: MediaSession(),
            tlsCaFile: '/etc/ssl/home-ca.pem',
            tlsExtraCaFile: '/etc/ssl/nas.pem',
          ),
        );
        rig.metadata.add(const {'title': 'Song'});
        await _settle();
        expect(caFiles, [
          ['/etc/ssl/home-ca.pem', '/etc/ssl/nas.pem'],
        ]);
      },
    );

    test('a file:// cover is read by the fetcher on every platform', () async {
      for (final platform in [
        TargetPlatform.android,
        TargetPlatform.linux,
        TargetPlatform.windows,
        TargetPlatform.iOS,
        TargetPlatform.macOS,
      ]) {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final rig = _Rig();
        final ch = _RecordingChannel();
        addTearDown(rig.dispose);
        addTearDown(ch.close);

        final cover = CoverArt(
          bytes: Uint8List.fromList(const [3, 3]),
          mimeType: 'image/jpeg',
        );
        final fetched = <Uri>[];
        final controller = await _buildController(
          rig: rig,
          channel: ch,
          artworkFetcher: (uri, _) async {
            fetched.add(Uri.parse(uri));
            return cover;
          },
        );
        addTearDown(controller.dispose);

        // From the override, a path that is not ASCII.
        final art = Uri.parse('file:///covers/Citt%C3%A0.jpg');
        rig.state = PlayerState(
          file: const FileState(metadata: {'title': 'Song'}),
          settings: PlayerSettings(
            mediaSession: MediaSession(artwork: MediaSessionArtwork.uri(art)),
          ),
        );
        rig.metadata.add(const {'title': 'Song'});
        await _settle();
        expect(fetched, [art], reason: '$platform');
        expect(lastSnap(ch).artwork, cover, reason: '$platform');

        // From the extras['art'] of the queue item.
        rig.state = const PlayerState(
          playback: PlaybackState(
            playlist: Playlist([
              Media(
                '/music/song.flac',
                extras: {'art': 'file:///covers/b.jpg'},
              ),
            ]),
          ),
          file: FileState(metadata: {'title': 'Song 2'}),
          settings: PlayerSettings(mediaSession: MediaSession()),
        );
        rig.metadata.add(const {'title': 'Song 2'});
        await _settle();
        expect(fetched.last, Uri.parse('file:///covers/b.jpg'));
      }
    });

    test('the channel carries a cover as bytes only, never a URI', () async {
      // The real channel, its calls caught as the plugins receive them.
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const method = MethodChannel('mpv_audio_kit/media_session');
      const events = MethodChannel('mpv_audio_kit/media_session/commands');
      final calls = <MethodCall>[];
      addTearDown(() {
        messenger.setMockMethodCallHandler(method, (call) async => null);
        messenger.setMockMethodCallHandler(events, null);
      });
      messenger.setMockMethodCallHandler(method, (call) async {
        calls.add(call);
        return null;
      });
      messenger.setMockMethodCallHandler(events, (call) async => null);
      final rig = _Rig();
      addTearDown(rig.dispose);

      final fetched = <Uri>[];
      final controller = await MediaSessionController.create(
        stateSnapshot: () => rig.state,
        inputs: rig.inputs,
        onCommand: (_) {},
        artworkFetcher: (uri, _) async {
          fetched.add(Uri.parse(uri));
          return CoverArt(
            bytes: Uint8List.fromList(const [9]),
            mimeType: 'image/png',
          );
        },
      );
      addTearDown(controller.dispose);

      Future<Map<Object?, Object?>> publish(String art) async {
        rig.state = PlayerState(
          playback: PlaybackState(
            playlist: Playlist([
              Media('/music/song.flac', extras: {'art': art}),
            ]),
          ),
          file: FileState(metadata: {'title': art}),
          settings: const PlayerSettings(mediaSession: MediaSession()),
        );
        rig.metadata.add({'title': art});
        await _settle();
        return calls.lastWhere((c) => c.method == 'updateMetadata').arguments
            as Map<Object?, Object?>;
      }

      var wire = await publish('file:///covers/a.jpg');
      expect(wire.containsKey('artworkUri'), isFalse, reason: '$wire');
      expect(wire['artworkBytes'], [9]);

      // An Android content URL is read too, and goes as bytes.
      wire = await publish('content://media/external/images/1');
      expect(wire.containsKey('artworkUri'), isFalse, reason: '$wire');
      expect(wire['artworkBytes'], [9]);

      // Another scheme loads nowhere: neither read nor passed on.
      wire = await publish('ms-appx:///Assets/cover.png');
      expect(wire.containsKey('artworkUri'), isFalse, reason: '$wire');
      expect(wire['artworkBytes'], isNull);
      expect(fetched, [
        Uri.parse('file:///covers/a.jpg'),
        Uri.parse('content://media/external/images/1'),
      ]);
    });

    test('a cover URL reaches the fetcher as the app wrote it', () async {
      // Uri.parse lowers the case of a host: an Android authority and the
      // first part of an asset key would change.
      final rig = _Rig();
      final ch = _RecordingChannel();
      addTearDown(rig.dispose);
      addTearDown(ch.close);
      final fetched = <String>[];
      final controller = await _buildController(
        rig: rig,
        channel: ch,
        artworkFetcher: (url, _) async {
          fetched.add(url);
          return null;
        },
      );
      addTearDown(controller.dispose);
      for (final art in [
        'content://com.Example.Files/covers/A.png',
        'asset://Covers/A.png',
      ]) {
        rig.state = PlayerState(
          playback: PlaybackState(
            playlist: Playlist([
              Media('/music/song.flac', extras: {'art': art}),
            ]),
          ),
          file: FileState(metadata: {'title': art}),
          settings: const PlayerSettings(mediaSession: MediaSession()),
        );
        rig.metadata.add({'title': art});
        await _settle();
      }
      expect(fetched, [
        'content://com.Example.Files/covers/A.png',
        'asset://Covers/A.png',
      ]);
    });

    test('a blob: cover is fetched in the browser only', () async {
      final rig = _Rig();
      final ch = _RecordingChannel();
      addTearDown(rig.dispose);
      addTearDown(ch.close);
      final fetched = <String>[];
      final controller = await _buildController(
        rig: rig,
        channel: ch,
        artworkFetcher: (url, _) async {
          fetched.add(url);
          return null;
        },
      );
      addTearDown(controller.dispose);
      rig.state = PlayerState(
        file: const FileState(metadata: {'title': 'Song'}),
        settings: PlayerSettings(
          mediaSession: MediaSession(
            artwork: MediaSessionArtwork.uri(
              Uri.parse('blob:http://localhost/1b2c'),
            ),
          ),
        ),
      );
      rig.metadata.add(const {'title': 'Song'});
      await _settle();
      expect(fetched, isEmpty);
      expect(lastSnap(ch).artwork, isNull);
    });

    test('an asset:// cover is read by the fetcher on every platform, '
        'content:// and android.resource:// on Android only', () async {
      for (final platform in [
        TargetPlatform.android,
        TargetPlatform.linux,
        TargetPlatform.windows,
        TargetPlatform.iOS,
        TargetPlatform.macOS,
      ]) {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final rig = _Rig();
        final ch = _RecordingChannel();
        addTearDown(rig.dispose);
        addTearDown(ch.close);

        final cover = CoverArt(
          bytes: Uint8List.fromList(const [5]),
          mimeType: 'image/png',
        );
        final fetched = <Uri>[];
        final controller = await _buildController(
          rig: rig,
          channel: ch,
          artworkFetcher: (uri, _) async {
            fetched.add(Uri.parse(uri));
            return cover;
          },
        );
        addTearDown(controller.dispose);

        Future<CoverArt?> publish(String art) async {
          rig.state = PlayerState(
            file: FileState(metadata: {'title': art}),
            settings: PlayerSettings(
              mediaSession: MediaSession(
                artwork: MediaSessionArtwork.uri(Uri.parse(art)),
              ),
            ),
          );
          rig.metadata.add({'title': art});
          await _settle();
          return lastSnap(ch).artwork;
        }

        final android = platform == TargetPlatform.android;
        expect(
          await publish('asset://assets/cover.png'),
          cover,
          reason: '$platform',
        );
        for (final art in [
          'content://media/external/audio/albumart/3',
          'android.resource://com.example/drawable/cover',
        ]) {
          expect(
            await publish(art),
            android ? cover : isNull,
            reason: '$platform $art',
          );
        }
        expect(fetched, [
          Uri.parse('asset://assets/cover.png'),
          if (android) ...[
            Uri.parse('content://media/external/audio/albumart/3'),
            Uri.parse('android.resource://com.example/drawable/cover'),
          ],
        ], reason: '$platform');
      }
    });

    test(
      'on Apple the package downloads the cover, no URL reaches the plugin',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        // The test binding answers every HTTP request with a 400: the real
        // client is needed against the loopback server.
        final overrides = HttpOverrides.current;
        HttpOverrides.global = null;
        addTearDown(() => HttpOverrides.global = overrides);
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        server.listen((request) {
          final response = request.response
            ..headers.contentType = ContentType('image', 'png')
            ..add(const [4, 2]);
          unawaited(response.close());
        });
        final rig = _Rig();
        final ch = _RecordingChannel();
        addTearDown(rig.dispose);
        addTearDown(ch.close);

        // No fetcher given: the default one of the platform.
        final controller = await _buildController(rig: rig, channel: ch);
        addTearDown(controller.dispose);

        rig.state = PlayerState(
          playback: PlaybackState(
            playlist: Playlist([
              Media(
                'https://nd.example/rest/stream.view?id=1',
                extras: {
                  'art': 'http://127.0.0.1:${server.port}/cover.view?t=tok',
                },
              ),
            ]),
          ),
          file: const FileState(metadata: {'title': 'Song'}),
          settings: const PlayerSettings(mediaSession: MediaSession()),
        );
        rig.metadata.add(const {'title': 'Song'});
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while (ch.callsOfType('updateMetadata').isEmpty ||
            lastSnap(ch).artwork == null) {
          if (DateTime.now().isAfter(deadline)) break;
          await Future<void>.delayed(const Duration(milliseconds: 10));
          await _settle();
        }
        expect(lastSnap(ch).artwork?.bytes, [4, 2]);
        expect(lastSnap(ch).artwork?.mimeType, 'image/png');
      },
    );
  });
  group('MediaSessionController — audio output resets', () {
    test('a reset from the OS reaches the player until dispose', () async {
      final rig = _Rig();
      final ch = _RecordingChannel();
      addTearDown(rig.dispose);
      addTearDown(ch.close);
      var resets = 0;
      final controller = await _buildController(
        rig: rig,
        channel: ch,
        onAudioOutputReset: () => resets++,
      );

      ch.resets.add(null);
      await _settle();
      expect(resets, 1);

      await controller.dispose();
      ch.resets.add(null);
      await _settle();
      expect(resets, 1, reason: 'no callback after dispose');
    });
  });
  test('artwork is downloaded in Dart on every platform', () {
    expect(downloadsArtworkOn(TargetPlatform.android), isTrue);
    expect(downloadsArtworkOn(TargetPlatform.linux), isTrue);
    expect(downloadsArtworkOn(TargetPlatform.windows), isTrue);
    expect(downloadsArtworkOn(TargetPlatform.iOS), isTrue);
    expect(downloadsArtworkOn(TargetPlatform.macOS), isTrue);
  });
}
