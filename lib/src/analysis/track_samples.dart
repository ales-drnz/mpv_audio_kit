// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

import 'dart:async';
import 'dart:math' as math;

import 'package:meta/meta.dart';

import '../events/player_exception.dart';
import '../models/media.dart';
import 'native_track.dart';
import 'player_analysis.dart';

/// The most bytes one command of the core answers with
/// (MAK_TRACK_MAX_BYTES of patch track_reader).
@internal
int maxAnswerBytes({required bool web}) => web ? 2 << 20 : 8 << 20;

/// Decoded at once for one slice of a waveform: about 20 s.
const _kSliceSamples = 1 << 20;

/// The samples a point of a measure covers at first.
const _kBase = 256;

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
  }) : maxCount = maxAnswerBytes(web: web) ~/ (4 * _reader.key.channels);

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
  Duration positionOf(int sample) => _reader.positionOf(sample);

  @override
  int sampleAt(Duration position) => _reader.sampleAt(position);

  @override
  Future<SampleRange> read({required int first, required int count}) {
    RangeError.checkNotNegative(first, 'first');
    RangeError.checkValueInInterval(count, 1, maxCount, 'count');
    return _run(AnalysisJob(), (job) async {
      final map = await _reader.ask(job, 'mak-track-read', [first, count]);
      return SampleRange(
        first: first,
        samples: floatsOf(map['data']),
        channels: channels,
        silent: map['silent'] as int? ?? 0,
        isLast: map['end'] == true,
      );
    });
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
    return jobStream((job, emit) async {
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
        if (slice == null) continue;
        if (slice.bins > 0) emit(slice);
        done += slice.bins;
        if (slice.bins == 0) return;
      }
    });
  }

  // The next bins from [first], `null` while the summary has none yet, and
  // an empty slice at the end of the track.
  Future<WaveformSlice?> _slice(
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
    if (summary == null) return null;
    final want = first + math.min(bins, max) * perBin;
    if (!_ended && _measured < want) {
      await _measure(job, summary, want);
      // The points are coarser now than the bins: the samples say the rest.
      if (!_usesSummary(first, bins, perBin, wide)) return null;
    }
    final whole = (_measured - first) ~/ perBin;
    final ready = _ended ? math.min(bins, max) : math.min(whole, bins);
    if (ready <= 0) return null;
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
  Future<void> _measure(AnalysisJob job, NativeTrack summary, int until) async {
    try {
      final map = await summary.ask(job, 'mak-track-measure', [
        until,
      ], finishes: true);
      _measured = map['samples'] as int? ?? 0;
      _base = map['base'] as int? ?? _base;
      _ended = map['end'] == true;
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

  Future<WaveformSlice> _bins(
    AnalysisJob job,
    NativeTrack from,
    int first,
    int bins,
    int perBin,
  ) async {
    final map = await from.ask(job, 'mak-track-bins', [first, perBin, bins]);
    return WaveformSlice(
      first: first,
      samplesPerBin: perBin,
      channels: channels,
      min: floatsOf(map['min']),
      max: floatsOf(map['max']),
      rms: floatsOf(map['rms']),
    );
  }

  // Runs [work] once the calls before it ended: a reader does one thing at a
  // time.
  Future<T> _run<T>(AnalysisJob job, Future<T> Function(AnalysisJob) work) {
    final before = _last;
    final done = Completer<void>();
    _last = done.future;
    return () async {
      _jobs.add(job);
      try {
        final closed = _closedBy;
        if (closed != null) throw closed;
        await before;
        job.check();
        return await work(job);
      } on SamplesUnavailableException catch (e) {
        // The core closed the reader with its file.
        if (e.reason == SamplesUnavailableReason.trackGone) closeFor(e);
        rethrow;
      } finally {
        _jobs.remove(job);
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
    _reader.close();
    _summary?.close();
    _onClose(this);
  }
}

/// A stream of what [work] emits, which starts with its listener, pauses
/// with it, and stops when it leaves.
@internal
Stream<T> jobStream<T>(
  Future<void> Function(AnalysisJob job, void Function(T) emit) work, {
  void Function(AnalysisJob job)? onStart,
  void Function(AnalysisJob job)? onDone,
}) {
  final job = AnalysisJob();
  late final StreamController<T> out;
  Future<void> run() async {
    onStart?.call(job);
    try {
      await work(job, (value) {
        if (!job.stopped) out.add(value);
      });
    } on AnalysisCancelled {
      // The listener left.
    } catch (e, st) {
      if (out.hasListener) out.addError(e, st);
    }
    onDone?.call(job);
    unawaited(out.close());
  }

  out = StreamController<T>(
    onListen: () => unawaited(run()),
    onPause: job.pause,
    onResume: job.resume,
    onCancel: () => job.stop(const AnalysisCancelled()),
  );
  return out.stream;
}
