// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
part of '../player.dart';

/// [Player.analysis], and what the player tells it.
mixin _AnalysisModule on _PlayerBase {
  late final AnalysisDriver _analysis = _createAnalysis();

  // The audio track the watch measures, by the id of mpv; `null` until it
  // is told.
  int? _analysedTrack;

  AnalysisDriver _createAnalysis() {
    _reactives.currentAudioTrack.changes.listen((track) {
      final id = track?.id;
      final before = _analysedTrack;
      if (id == null || id == before) return;
      _analysedTrack = id;
      if (before != null && !_disposed) _analysis.onTrack();
    });
    return AnalysisDriver(_AnalysisHost(this), web: kIsWeb);
  }

  /// A file loaded: the watch measures it.
  void _onAnalysedFile() {
    _analysedTrack = _reactives.currentAudioTrack.value?.id;
    _analysis.onTrack();
  }

  /// The samples and the measures of the tracks, those that do not play yet
  /// included: exact reads, a waveform to zoom into, silences, energy and
  /// loudness. See [PlayerAnalysis].
  ///
  /// The live views of what plays are in [stream] instead:
  /// [PlayerStream.waveform], [PlayerStream.loudnessScan],
  /// [PlayerStream.loudnessMeter], [PlayerStream.fft] and
  /// [PlayerStream.pcm].
  PlayerAnalysis get analysis => _analysis;

  /// The playlist mpv told, for the entries it no longer holds.
  void _onAnalysedPlaylist(Object? raw) {
    final ids = {
      for (final entry in raw is List ? raw : const <Object?>[])
        if (entry is Map && entry['id'] is int) entry['id'] as int,
    };
    _analysis.onPlaylist(ids);
    _resolver.onPlaylist(ids);
  }
}

/// The player, as its analysis sees it.
final class _AnalysisHost implements AnalysisHost {
  _AnalysisHost(this._player);

  final _PlayerBase _player;

  @override
  bool get disposed => _player._disposed;

  @override
  MpvQuery query(List<String> args) => _player._calls.query(args);

  @override
  Future<AnalysedEntry> entryAt(int? index) async {
    await _player._gate();
    if (index == null) {
      final media = _player._entries.playing;
      return (id: 0, media: media, playing: true, uri: media?.uri ?? '');
    }
    final playlist = await _player._readPlaylist();
    _player._checkNotDisposed();
    final entries = playlist ?? const [];
    RangeError.checkValidIndex(index, entries, 'index');
    final entry = entries[index];
    final id = entry is Map ? entry['id'] : null;
    if (entry is! Map || id is! int) throw trackGone;
    return (
      id: id,
      media: _player._entries.mediaOf(id),
      playing: entry['playing'] == true,
      uri: entry['filename'] as String? ?? '',
    );
  }

  @override
  Future<String?> addressOf(AnalysedEntry entry, {required bool retry}) =>
      _player._resolver.addressOf(entry, retry: retry);
}
