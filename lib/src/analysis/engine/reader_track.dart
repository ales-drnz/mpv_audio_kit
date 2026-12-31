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

/// Bins, if there are any yet, and whether the rest waits for the download
/// or never comes.
typedef _Slice = ({WaveformSlice? bins, bool waits, bool cut});

const _Slice _nothing = (bins: null, waits: false, cut: false);
const _Slice _later = (bins: null, waits: true, cut: false);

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
    _follow();
  }

  Timer? _looks;

  // Looks at the growth for as long as there is one: a stream can grow again
  // after it stopped.
  void _follow() {
    if (!_grows || _closedBy != null) {
      _looks?.cancel();
      _looks = null;
    } else {
      _looks ??= Timer.periodic(_kGrowth, (_) => unawaited(_look()));
    }
  }

  Future<void> _look([AnalysisJob? job]) async {
    await _reader.look(job);
    _follow();
  }

  bool get _grows => _reader.isStream && _reader.growth.growing;

  final NativeTrack _reader;
  final Future<NativeTrack> Function(AnalysisJob job) _openSummary;
  final void Function(PlayerTrackSamples) _onClose;

  NativeTrack? _summary;
  // How far the summary goes, how many samples its points cover and whether
  // it reached the end.
  int _measured = 0;
  int _base = _kBase;
  bool _ended = false;
  bool _cut = false;
  bool get _settled => _ended || _cut;
  // The core has no second reader of this track, and every bin comes from the
  // samples: the entry plays another audio track now, or the cache dropped
  // the start of a live stream.
  bool _noSummary = false;

  final Set<AnalysisJob> _jobs = {};
  Future<void> _last = Future.value();
  Future<void> _lastWait = Future.value();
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
  TrackGrowth get growth {
    if (!_reader.isStream) return super.growth;
    final growth = _reader.growth;
    return _closedBy == null
        ? growth
        : TrackGrowth(samples: growth.samples, growing: false);
  }

  @override
  Duration positionOf(int sample) => _reader.positionOf(sample);

  @override
  int sampleAt(Duration position) => _reader.sampleAt(position);

  @override
  Future<SampleRange> read({required int first, required int count}) {
    RangeError.checkNotNegative(first, 'first');
    RangeError.checkValueInInterval(count, 1, maxCount, 'count');
    return _held(AnalysisJob(), (job) async {
      if (_grows && first + count > growth.samples) await _look(job);
      return _grows && first + count > growth.samples
          ? _inLine(job, () => _read(job, first, count))
          : _read(job, first, count);
    });
  }

  // One read waits for the download at a time. A second one would take the
  // decoder past the place of the first, which then begins again from the
  // start of the track.
  Future<T> _inLine<T>(AnalysisJob job, Future<T> Function() work) async {
    final before = _lastWait;
    final done = Completer<void>();
    _lastWait = done.future;
    try {
      await job.wait(before);
      return await work();
    } finally {
      // Not before the one it waited for, when it is stopped.
      unawaited(before.then((_) => done.complete()));
    }
  }

  Future<SampleRange> _read(AnalysisJob job, int first, int count) async {
    final parts = <Float32List>[];
    var got = 0;
    var silent = 0;
    while (true) {
      final map = await _run(
        job,
        (job) => _reader.ask(job, 'mak-track-read', [first + got, count - got]),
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
        await _look(job);
      }
      return SampleRange(
        first: first,
        samples: _joined(parts),
        channels: channels,
        silent: silent,
        isLast: map['end'] == true,
      );
    }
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
          if (slice.cut && done < bins) {
            throw const SamplesUnavailableException(
              SamplesUnavailableReason.notKept,
            );
          }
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
  // downloaded, and is cut when that never comes.
  Future<_Slice> _slice(
    AnalysisJob job,
    int first,
    int bins,
    int perBin, {
    required bool wide,
  }) async {
    final max = maxAnswerBytes(web: false) ~/ 8 ~/ (12 * channels);
    if (!_usesSummary(first, bins, perBin, wide)) {
      return _fromSamples(job, first, math.min(bins, max), perBin);
    }
    final summary = _summary ?? await _beginSummary(job);
    if (summary == null) return _nothing;
    final want = first + math.min(bins, max) * perBin;
    var waits = false;
    if (!_settled && _measured < want) {
      waits = await _measure(job, summary, want);
      // The points are coarser now than the bins, or there are none: the
      // samples say the rest.
      if (!_usesSummary(first, bins, perBin, wide)) return _nothing;
    }
    final whole = (_measured - first) ~/ perBin;
    final ready = _ended ? math.min(bins, max) : math.min(whole, bins);
    final cut = _cut && whole <= math.min(bins, max);
    if (ready <= 0) return (bins: null, waits: waits, cut: cut);
    final slice = await _bins(
      job,
      summary,
      first,
      math.min(ready, max),
      perBin,
    );
    return (bins: slice.bins, waits: slice.waits, cut: cut);
  }

  // A slice read from the samples, at most [bins] long.
  Future<_Slice> _fromSamples(
    AnalysisJob job,
    int first,
    int bins,
    int perBin,
  ) async {
    var n = math.min(bins, math.max(1, _kSliceSamples ~/ perBin));
    if (_grows) await _look(job);
    if (_grows) {
      // The whole bins that are there: one the download cuts in two is
      // asked again from its start, and the decoder is past that.
      final there = growth.samples;
      if (first + perBin > there) {
        await _goOn(job, math.min(first, there - 1));
        return _later;
      }
      n = math.min(n, (there - first) ~/ perBin);
    }
    return _bins(job, _reader, first, n, perBin);
  }

  // Takes the decoder to [sample], so that it is through what came before
  // the cache drops it.
  Future<void> _goOn(AnalysisJob job, int sample) async {
    if (sample >= 0) await _reader.ask(job, 'mak-track-read', [sample, 1]);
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
  // cut measures no more. One that failed leaves the next look a new one,
  // and one of a stream cut short what it measured before that. Whether it
  // waits for the download.
  Future<bool> _measure(AnalysisJob job, NativeTrack summary, int until) async {
    try {
      final map = await summary.ask(
        job,
        'mak-track-measure',
        [until],
        finishes: true,
        part: true,
      );
      _cut = isCutShort(map);
      if (_cut && _reader.isLive) {
        await _look(job);
        if (growth.growing) {
          // Left behind, while the stream goes on.
          _dropSummary();
          _noSummary = true;
          return false;
        }
      }
      if (_cut && map['samples'] is! int) {
        throw const SamplesUnavailableException(
          SamplesUnavailableReason.notKept,
        );
      }
      _measured = map['samples'] as int? ?? _measured;
      _base = map['base'] as int? ?? _base;
      _ended = map['end'] == true;
      return isPending(map);
    } on SamplesUnavailableException {
      _dropSummary();
      rethrow;
    }
  }

  void _dropSummary() {
    _summary?.close();
    _summary = null;
    _measured = 0;
    _base = _kBase;
    _ended = _cut = false;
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
    final map = await from.ask(job, 'mak-track-bins', [
      first,
      perBin,
      bins,
    ], part: true);
    final slice = WaveformSlice(
      first: first,
      samplesPerBin: perBin,
      channels: channels,
      min: float32FromByteValue(map['min']) ?? Float32List(0),
      max: float32FromByteValue(map['max']) ?? Float32List(0),
      rms: float32FromByteValue(map['rms']) ?? Float32List(0),
    );
    return (bins: slice, waits: isPending(map), cut: isCutShort(map));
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
    _follow();
    _reader.close();
    _summary?.close();
    _onClose(this);
  }
}
