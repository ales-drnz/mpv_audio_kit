// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:meta/meta.dart';

import '../../dsp/dsp_async_io.dart';
import '../../events/player_exception.dart';
import '../../models/media.dart';
import '../track_samples.dart';
import 'analysis_job.dart';
import 'native_track.dart';

/// The most bytes one command of the core answers with
/// (MAK_TRACK_MAX_BYTES of patch track_reader).
@internal
int maxAnswerBytes({required bool web}) => web ? 2 << 20 : 8 << 20;

/// Decoded at once for one slice of a waveform: about 20 s.
const _kSliceSamples = 1 << 20;

/// The samples a point of a measure covers at first.
const _kBase = 256;

/// How often [TrackSamples.growth] of a stream is looked at.
const _kGrowth = Duration(milliseconds: 250);

/// Bins, if there are any yet, and whether the rest waits for the download.
typedef _Slice = ({WaveformSlice? bins, bool waits});

const _Slice _nothing = (bins: null, waits: false);

/// The [TrackSamples] of a player: one reader for the samples and, once a
/// wide waveform is asked for, one that keeps its summary.
@internal
final class PlayerTrackSamples extends TrackSamples {
  /// The samples [_reader] reads. [_openSummary] opens the second reader of
  /// the same track, and [_onClose] runs once when this closes.
  PlayerTrackSamples(
    this._reader,
    this.media,
    this._openSummary,
    this._onClose, {
    required bool web,
  }) : maxCount = maxAnswerBytes(web: web) ~/ (4 * _reader.key.channels) {
    if (_reader.isStream && _reader.growth.growing) {
      _looks = Timer.periodic(_kGrowth, (_) => unawaited(_look()));
    }
  }

  Timer? _looks;

  Future<void> _look() async {
    await _reader.look();
    if (!_reader.growth.growing) _looks?.cancel();
  }

  final NativeTrack _reader;
  final Future<NativeTrack> Function(AnalysisJob job) _openSummary;
  final void Function(PlayerTrackSamples) _onClose;

  NativeTrack? _summary;
  // How far the summary goes, how many samples its points cover and whether
  // it reached the end.
  int _measured = 0;
  int _base = _kBase;
  bool _ended = false;
  // The entry plays another audio track now: the core has no second reader
  // of this one, and every bin comes from the samples.
  bool _noSummary = false;

  final Set<AnalysisJob> _jobs = {};
  Future<void> _last = Future.value();
  Object? _closedBy;

  @override
  final Media? media;

  @override
  final int maxCount;

  /// The entry the samples belong to.
  int get entry => _reader.entry;

  @override
  int get sampleRate => _reader.key.rate;

  @override
  int get channels => _reader.key.channels;

  @override
  Duration? get duration => _reader.duration;

  @override
  bool get seeks => _reader.seeks;

  @override
  TrackGrowth get growth => _reader.isStream ? _reader.growth : super.growth;

  @override
  Duration positionOf(int sample) => _reader.positionOf(sample);

  @override
  int sampleAt(Duration position) => _reader.sampleAt(position);

  @override
  Future<SampleRange> read({required int first, required int count}) {
    RangeError.checkNotNegative(first, 'first');
    RangeError.checkValueInInterval(count, 1, maxCount, 'count');
    return _held(AnalysisJob(), (job) async {
      final parts = <Float32List>[];
      var got = 0;
      var silent = 0;
      while (true) {
        final map = await _run(
          job,
          (job) =>
              _reader.ask(job, 'mak-track-read', [first + got, count - got]),
        );
        final part = float32FromByteValue(map['data']) ?? Float32List(0);
        if (part.isNotEmpty) parts.add(part);
        got += part.length ~/ channels;
        silent += map['silent'] as int? ?? 0;
        if (isPending(map) && got < count) {
          // Out of its turn: a read that is ready goes before.
          await _reader.grown(job);
          continue;
        }
        // Never less than what was read.
        if (_reader.isStream && first + got >= growth.samples) {
          await _reader.look(job);
        }
        return SampleRange(
          first: first,
          samples: _joined(parts),
          channels: channels,
          silent: silent,
          isLast: map['end'] == true,
        );
      }
    });
  }

  static Float32List _joined(List<Float32List> parts) {
    if (parts.length == 1) return parts.single;
    final all = Float32List(parts.fold(0, (n, part) => n + part.length));
    var at = 0;
    for (final part in parts) {
      all.setAll(at, part);
      at += part.length;
    }
    return all;
  }

  @override
  Stream<WaveformSlice> waveform({
    required int first,
    required int bins,
    required int samplesPerBin,
  }) {
    RangeError.checkNotNegative(first, 'first');
    RangeError.checkValueInInterval(bins, 1, 1 << 24, 'bins');
    RangeError.checkValueInInterval(samplesPerBin, 1, 1 << 30, 'samplesPerBin');
    // The summary is worth its decode for a wide look, to its last bin.
    final wide = !seeks || bins * samplesPerBin > _kSliceSamples;
    return jobStream(
      (job, emit) => _held(job, (job) async {
        var done = 0;
        while (done < bins) {
          await job.turn();
          // A turn of its own for each slice: a read can come between two,
          // also from the listener itself.
          final slice = await _run(
            job,
            (job) => _slice(
              job,
              first + done * samplesPerBin,
              bins - done,
              samplesPerBin,
              wide: wide,
            ),
          );
          final got = slice.bins?.bins ?? 0;
          if (got > 0) emit(slice.bins!);
          done += got;
          if (slice.waits) {
            await _reader.grown(job);
          } else if (slice.bins != null && got == 0) {
            return;
          }
        }
      }),
    );
  }

  // The next bins from [first], `null` while the summary has none yet, and
  // an empty slice at the end of the track. It waits when the rest is not
  // downloaded.
  Future<_Slice> _slice(
    AnalysisJob job,
    int first,
    int bins,
    int perBin, {
    required bool wide,
  }) async {
    final max = maxAnswerBytes(web: false) ~/ 8 ~/ (12 * channels);
    if (!_usesSummary(first, bins, perBin, wide)) {
      final n = math.max(1, math.min(_kSliceSamples ~/ perBin, max));
      return _bins(job, _reader, first, math.min(bins, n), perBin);
    }
    final summary = _summary ?? await _beginSummary(job);
    if (summary == null) return _nothing;
    final want = first + math.min(bins, max) * perBin;
    var waits = false;
    if (!_ended && _measured < want) {
      waits = await _measure(job, summary, want);
      // The points are coarser now than the bins: the samples say the rest.
      if (!_usesSummary(first, bins, perBin, wide)) return _nothing;
    }
    final whole = (_measured - first) ~/ perBin;
    final ready = _ended ? math.min(bins, max) : math.min(whole, bins);
    if (ready <= 0) return (bins: null, waits: waits);
    return _bins(job, summary, first, math.min(ready, max), perBin);
  }

  // The second reader, `null` when it does not read the same track.
  Future<NativeTrack?> _beginSummary(AnalysisJob job) async {
    final summary = await _openSummary(job);
    if (summary.key == _reader.key) return _summary = summary;
    summary.close();
    _noSummary = true;
    return null;
  }

  // Goes on with the summary, to the sample [until] or for a moment. A
  // listener that leaves does not abort it: the reader of a measure that was
  // cut measures no more. One that failed leaves the next look a new one.
  // Whether it waits for the download.
  Future<bool> _measure(AnalysisJob job, NativeTrack summary, int until) async {
    try {
      final map = await summary.ask(job, 'mak-track-measure', [
        until,
      ], finishes: true);
      _measured = map['samples'] as int? ?? _measured;
      _base = map['base'] as int? ?? _base;
      _ended = map['end'] == true;
      return isPending(map);
    } on SamplesUnavailableException {
      summary.close();
      _summary = null;
      _measured = 0;
      _base = _kBase;
      _ended = false;
      rethrow;
    }
  }

  // Whether the summary answers: for bins its points add up to, in a wide
  // look or where it is measured already.
  bool _usesSummary(int first, int bins, int perBin, bool wide) =>
      !_noSummary &&
      first % _base == 0 &&
      perBin % _base == 0 &&
      (wide || _ended || first + bins * perBin <= _measured);

  Future<_Slice> _bins(
    AnalysisJob job,
    NativeTrack from,
    int first,
    int bins,
    int perBin,
  ) async {
    final map = await from.ask(job, 'mak-track-bins', [first, perBin, bins]);
    final slice = WaveformSlice(
      first: first,
      samplesPerBin: perBin,
      channels: channels,
      min: float32FromByteValue(map['min']) ?? Float32List(0),
      max: float32FromByteValue(map['max']) ?? Float32List(0),
      rms: float32FromByteValue(map['rms']) ?? Float32List(0),
    );
    return (bins: slice, waits: isPending(map));
  }

  // Keeps [job] among those a close stops, for as long as [work] runs.
  Future<T> _held<T>(AnalysisJob job, Future<T> Function(AnalysisJob) work) =>
      () async {
        final closed = _closedBy;
        if (closed != null) throw closed;
        _jobs.add(job);
        try {
          return await work(job);
        } finally {
          _jobs.remove(job);
        }
      }();

  // Runs [work] once the calls before it ended: a reader does one thing at a
  // time.
  Future<T> _run<T>(AnalysisJob job, Future<T> Function(AnalysisJob) work) {
    final before = _last;
    final done = Completer<void>();
    _last = done.future;
    return () async {
      try {
        await before;
        job.check();
        return await work(job);
      } on SamplesUnavailableException catch (e) {
        // The core closed the reader with its file.
        if (e.reason == SamplesUnavailableReason.trackGone) closeFor(e);
        rethrow;
      } finally {
        done.complete();
      }
    }();
  }

  @override
  Future<void> close() async =>
      closeFor(StateError('The samples of this track were closed'));

  /// Closes the readers. The calls in flight, and those to come, throw
  /// [why].
  void closeFor(Object why) {
    if (_closedBy != null) return;
    _closedBy = why;
    for (final job in _jobs.toList()) {
      job.stop(why);
    }
    _looks?.cancel();
    _reader.close();
    _summary?.close();
    _onClose(this);
  }
}
