// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:meta/meta.dart';

import '../internals/sources/uri_resolver.dart';
import 'impulse_response_io.dart'
    if (dart.library.js_interop) 'impulse_response_web.dart';

/// Why an impulse response could not be loaded.
///
/// {@category Effects}
enum ImpulseResponseError {
  /// The file could not be read: missing, unreadable, or an `asset://` the
  /// bundle does not hold.
  unreadable,

  /// A source FFmpeg's `amovie` cannot open in the chain: an Android
  /// `content://` URI (it resolves to a descriptor, not a path), or any
  /// source on the web.
  unsupportedSource,

  /// Not a WAV or FLAC file, or a WAV sample format other than PCM of 8,
  /// 16, 24 or 32 bits or float of 32 or 64 bits.
  unsupportedFormat,

  /// More than [ImpulseResponse.maxChannels] channels.
  unsupportedChannels,

  /// No sample at all.
  empty,

  /// Longer than [ImpulseResponse.maxDuration], the most afir takes.
  tooLong,
}

/// An impulse response that could not be loaded, for [reason].
///
/// {@category Effects}
final class ImpulseResponseException implements Exception {
  /// Creates the exception for [source] with its [reason] and [message].
  const ImpulseResponseException(this.source, this.reason, this.message);

  /// The source as given to [ImpulseResponse.load].
  final String source;

  /// Why it could not be loaded.
  final ImpulseResponseError reason;

  /// The detail of [reason].
  final String message;

  @override
  String toString() => 'ImpulseResponseException($source, $reason): $message';
}

/// The container of an impulse response file.
///
/// {@category Effects}
enum ImpulseResponseFormat {
  /// RIFF WAVE: PCM of 8, 16, 24 or 32 bits, or float of 32 or 64 bits.
  wav,

  /// FLAC: its header only, so no [ImpulseResponse.analysis].
  flac,
}

/// Where the energy of an impulse response sits in time, from where its
/// peak lies and how symmetric it is around it.
///
/// {@category Effects}
enum ImpulseResponsePhase {
  /// The peak within the first 5 % of the response and its first 10 ms:
  /// the sound comes out at once, and the tail decays after it.
  minimum,

  /// The peak in the middle and the response symmetric around it: the
  /// whole response is delayed by half its length.
  linear,

  /// Anything else.
  mixed,
}

/// What the samples of an impulse response say about its level and
/// timing. All levels are in dB for a gain of 1 (0 dB); a channel of
/// several gives the largest of its channels.
///
/// {@category Effects}
@immutable
final class ImpulseResponseAnalysis {
  /// Creates an analysis; [ImpulseResponse.load] computes it.
  const ImpulseResponseAnalysis({
    required this.latencySamples,
    required this.phase,
    required this.peakGainDb,
    required this.dcGainDb,
    required this.l1GainDb,
  });

  /// The position of the largest sample: how late the response puts the
  /// sound, in samples of the response's own rate.
  final int latencySamples;

  /// Where the energy of the response sits in time.
  final ImpulseResponsePhase phase;

  /// The largest gain the response gives any frequency, the peak of the
  /// magnitude of its spectrum. `null` for a response too long to
  /// transform (more than 4194304 samples).
  final double? peakGainDb;

  /// The gain at 0 Hz, the sum of the samples.
  final double dcGainDb;

  /// The sum of the magnitudes of the samples: no signal can come out of
  /// the response louder than this.
  final double l1GainDb;

  /// The gain that keeps the loudest frequency of the response at 0 dB:
  /// minus [peakGainDb] when it is above 0, else 0. Without a
  /// [peakGainDb], minus [l1GainDb] when above 0, the safe bound.
  double get suggestedPreampDb {
    final top = peakGainDb ?? l1GainDb;
    return top > 0 ? -top : 0;
  }

  @override
  bool operator ==(Object other) =>
      other is ImpulseResponseAnalysis &&
      other.latencySamples == latencySamples &&
      other.phase == phase &&
      other.peakGainDb == peakGainDb &&
      other.dcGainDb == dcGainDb &&
      other.l1GainDb == l1GainDb;

  @override
  int get hashCode =>
      Object.hash(latencySamples, phase, peakGainDb, dcGainDb, l1GainDb);

  @override
  String toString() =>
      'ImpulseResponseAnalysis(latencySamples: $latencySamples, '
      'phase: $phase, peakGainDb: $peakGainDb, dcGainDb: $dcGainDb, '
      'l1GainDb: $l1GainDb)';
}

/// An impulse response file, read and checked, for a convolution or
/// headphone stage. The chain opens the file itself (FFmpeg's `amovie`):
/// [path] must stay where it is while the stage plays.
///
/// ```dart
/// final ir = await ImpulseResponse.load('asset:///assets/room.wav');
/// await player.setAudioEffects([ConvolutionEffect(ir)]);
/// ```
///
/// {@category Effects}
@immutable
final class ImpulseResponse {
  /// Creates an impulse response from what is known of [path], without
  /// reading it. [load] reads and checks the file; this is for a response
  /// described elsewhere, and for tests.
  const ImpulseResponse({
    required this.path,
    required this.format,
    required this.sampleRate,
    required this.channels,
    required this.frames,
    this.channelMask,
    this.analysis,
  });

  /// The most channels a file may have: a multichannel HRIR set of 9
  /// speakers, a pair each. `ConvolutionEffect` takes up to
  /// `ConvolutionEffect.maxChannels`.
  static const int maxChannels = 18;

  /// The longest response afir takes (its `maxir`, at most 60 s).
  static const Duration maxDuration = Duration(seconds: 60);

  /// The local path of the file the chain opens.
  final String path;

  /// The container of the file.
  final ImpulseResponseFormat format;

  /// The rate the response was recorded at. The stage resamples the audio
  /// to it, so the response plays as recorded.
  final int sampleRate;

  /// The channels of the response: 1 for one response on every channel, 4
  /// for true stereo (left to left, left to right, right to left, right to
  /// right), else one per channel of the audio.
  final int channels;

  /// The length of the response, in samples of [sampleRate].
  final int frames;

  /// The speaker mask of a WAVE_FORMAT_EXTENSIBLE file, `null` otherwise.
  final int? channelMask;

  /// What the samples say about level and timing; `null` for FLAC, whose
  /// samples are not decoded here.
  final ImpulseResponseAnalysis? analysis;

  /// The length of the response.
  Duration get duration => Duration(
    microseconds: (frames * Duration.microsecondsPerSecond / sampleRate)
        .round(),
  );

  /// Reads and checks the response at [source]: a local path, a `file://`
  /// URL or an `asset://` URL, whose asset is copied to a file the chain
  /// can open. A WAV is analysed in a background isolate.
  ///
  /// Throws an [ImpulseResponseException] for a source the chain cannot
  /// open or a file it cannot use.
  static Future<ImpulseResponse> load(String source) async {
    if (source.length >= 8 &&
        source.substring(0, 8).toLowerCase() == 'content:') {
      // Refused before it resolves: Android opens a descriptor for it.
      throw ImpulseResponseException(
        source,
        ImpulseResponseError.unsupportedSource,
        'a content:// URI opens as a descriptor, which amovie cannot read: '
        'copy the file to the app storage first',
      );
    }
    if (!irFilesSupported) {
      throw ImpulseResponseException(
        source,
        ImpulseResponseError.unsupportedSource,
        'impulse responses need a local file, which the web does not have',
      );
    }
    final ResolvedUri resolved;
    try {
      resolved = await resolveUri(source);
    } on Object catch (e) {
      throw ImpulseResponseException(
        source,
        ImpulseResponseError.unreadable,
        '$e',
      );
    }
    final path = resolved.uri;
    if (path.startsWith('fd://')) {
      await resolved.dispose?.call();
      throw ImpulseResponseException(
        source,
        ImpulseResponseError.unsupportedSource,
        'a content:// URI opens as a descriptor, which amovie cannot read: '
        'copy the file to the app storage first',
      );
    }
    final Uint8List bytes;
    try {
      bytes = await readIrFile(path);
    } on Object catch (e) {
      throw ImpulseResponseException(
        source,
        ImpulseResponseError.unreadable,
        '$e',
      );
    }
    final header = parseImpulseResponseHeader(source, bytes);
    final analysis = header.format == ImpulseResponseFormat.wav
        ? await runIrAnalysis(() => analyseWav(bytes, header))
        : null;
    return ImpulseResponse(
      path: path,
      format: header.format,
      sampleRate: header.sampleRate,
      channels: header.channels,
      frames: header.frames,
      channelMask: header.channelMask,
      analysis: analysis,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ImpulseResponse &&
      other.path == path &&
      other.format == format &&
      other.sampleRate == sampleRate &&
      other.channels == channels &&
      other.frames == frames &&
      other.channelMask == channelMask &&
      other.analysis == analysis;

  @override
  int get hashCode => Object.hash(
    path,
    format,
    sampleRate,
    channels,
    frames,
    channelMask,
    analysis,
  );

  @override
  String toString() =>
      'ImpulseResponse($path, $format, ${sampleRate}Hz, $channels ch, '
      '$frames frames)';
}

// ── Header ──────────────────────────────────────────────────────────────

/// What the header of a response file says: enough to build its stage.
@internal
typedef IrHeader = ({
  ImpulseResponseFormat format,
  int sampleRate,
  int channels,
  int frames,
  int? channelMask,
  // WAV only: where the samples are and how they are stored.
  int dataOffset,
  int bitsPerSample,
  bool isFloat,
});

const int _wavePcm = 1;
const int _waveFloat = 3;
const int _waveExtensible = 0xFFFE;

/// The header of the WAV or FLAC file [bytes], read from [source]; throws
/// an [ImpulseResponseException] for a file a stage cannot use.
@internal
IrHeader parseImpulseResponseHeader(String source, Uint8List bytes) {
  Never fail(ImpulseResponseError reason, String message) =>
      throw ImpulseResponseException(source, reason, message);
  final view = ByteData.sublistView(bytes);
  String tag(int at) =>
      at + 4 <= bytes.length ? String.fromCharCodes(bytes, at, at + 4) : '';

  final IrHeader header;
  if (tag(0) == 'fLaC') {
    header = _flacHeader(view, fail);
  } else if (tag(0) == 'RIFF' && tag(8) == 'WAVE') {
    header = _wavHeader(view, tag, fail);
  } else {
    fail(ImpulseResponseError.unsupportedFormat, 'not a WAV or FLAC file');
  }
  if (header.channels < 1 || header.channels > ImpulseResponse.maxChannels) {
    fail(
      ImpulseResponseError.unsupportedChannels,
      '${header.channels} channels, at most ${ImpulseResponse.maxChannels}',
    );
  }
  if (header.sampleRate <= 0) {
    fail(ImpulseResponseError.unsupportedFormat, 'no sample rate');
  }
  if (header.frames <= 0) {
    fail(ImpulseResponseError.empty, 'no sample');
  }
  final seconds = header.frames / header.sampleRate;
  if (seconds > ImpulseResponse.maxDuration.inSeconds) {
    fail(
      ImpulseResponseError.tooLong,
      '${seconds.toStringAsFixed(1)} s, at most '
      '${ImpulseResponse.maxDuration.inSeconds} s',
    );
  }
  return header;
}

/// The fields of a WAV `fmt ` chunk, the sub-format of an extensible one
/// in place of its tag.
typedef _WavFmt = ({
  int tag,
  int channels,
  int rate,
  int align,
  int bits,
  int? mask,
});

_WavFmt _wavFmt(ByteData view, int body, int size) {
  final tag = view.getUint16(body, Endian.little);
  // An extensible chunk cut short keeps its tag, which no stage reads.
  final extensible =
      tag == _waveExtensible && size >= 40 && body + 40 <= view.lengthInBytes;
  final channels = view.getUint16(body + 2, Endian.little);
  final mask = extensible ? view.getUint32(body + 20, Endian.little) : null;
  return (
    // The sub-format GUID starts with the format tag.
    tag: extensible ? view.getUint16(body + 24, Endian.little) : tag,
    channels: channels,
    rate: view.getUint32(body + 4, Endian.little),
    align: view.getUint16(body + 12, Endian.little),
    bits: view.getUint16(body + 14, Endian.little),
    mask: mask != null && irMaskNamesChannels(mask, channels) ? mask : null,
  );
}

/// Whether [mask] names [channels] speakers, all of the 18 of the WAV
/// spec: FFmpeg's WAV reader takes the default layout of the count for
/// any other mask, and so does a stage.
@internal
bool irMaskNamesChannels(int mask, int channels) {
  if (mask & ~0x3FFFF != 0) return false;
  var bits = 0;
  for (var m = mask; m != 0; m &= m - 1) {
    bits++;
  }
  return bits == channels;
}

/// Whether a stage reads the samples of [fmt]: PCM of 8 to 32 bits, or
/// float of 32 or 64.
bool _wavReadable(_WavFmt fmt) => fmt.tag == _waveFloat
    ? fmt.bits == 32 || fmt.bits == 64
    : fmt.tag == _wavePcm && const {8, 16, 24, 32}.contains(fmt.bits);

/// The `fmt ` chunk of a WAV and where its `data` chunk starts and how
/// long it is (-1 without one).
({_WavFmt? fmt, int dataOffset, int dataSize}) _wavChunks(
  ByteData view,
  String Function(int) tag,
) {
  _WavFmt? fmt;
  var dataOffset = -1;
  var dataSize = 0;
  var at = 12;
  while (at + 8 <= view.lengthInBytes) {
    final id = tag(at);
    final size = view.getUint32(at + 4, Endian.little);
    final body = at + 8;
    if (id == 'data' && dataOffset < 0) {
      // A size past the end (a stream written without its length) holds
      // what is there.
      dataOffset = body;
      dataSize = math.min(size, view.lengthInBytes - body);
      // The fmt chunk usually came first; else it follows the samples.
      if (fmt != null) break;
    }
    if (id == 'fmt ' && body + 16 <= view.lengthInBytes) {
      fmt = _wavFmt(view, body, size);
      if (dataOffset >= 0) break;
    }
    at = body + size + (size & 1);
  }
  return (fmt: fmt, dataOffset: dataOffset, dataSize: dataSize);
}

IrHeader _wavHeader(
  ByteData view,
  String Function(int) tag,
  Never Function(ImpulseResponseError, String) fail,
) {
  final (:fmt, :dataOffset, :dataSize) = _wavChunks(view, tag);
  if (fmt == null) fail(ImpulseResponseError.unsupportedFormat, 'no fmt chunk');
  if (dataOffset < 0) fail(ImpulseResponseError.empty, 'no data chunk');
  if (!_wavReadable(fmt)) {
    fail(
      ImpulseResponseError.unsupportedFormat,
      'WAV format ${fmt.tag} with ${fmt.bits} bits',
    );
  }
  // A frame is its channels' samples side by side: an align that says
  // otherwise would read the samples out of step, or past the end.
  final align = fmt.channels * (fmt.bits ~/ 8);
  if (fmt.align != align) {
    fail(
      ImpulseResponseError.unsupportedFormat,
      'block align ${fmt.align}, a frame of ${fmt.channels} channels of '
      '${fmt.bits} bits is $align',
    );
  }
  return (
    format: ImpulseResponseFormat.wav,
    sampleRate: fmt.rate,
    channels: fmt.channels,
    frames: align == 0 ? 0 : dataSize ~/ align,
    channelMask: fmt.mask,
    dataOffset: dataOffset,
    bitsPerSample: fmt.bits,
    isFloat: fmt.tag == _waveFloat,
  );
}

IrHeader _flacHeader(
  ByteData view,
  Never Function(ImpulseResponseError, String) fail,
) {
  // The first metadata block is STREAMINFO (type 0), 34 bytes.
  if (view.lengthInBytes < 8 + 34 || (view.getUint8(4) & 0x7F) != 0) {
    fail(ImpulseResponseError.unsupportedFormat, 'no FLAC STREAMINFO');
  }
  const info = 8;
  // Bits 80..99 the rate, 100..102 the channels minus 1, 103..107 the bits
  // minus 1, 108..143 the total samples.
  final a = view.getUint8(info + 10);
  final b = view.getUint8(info + 11);
  final c = view.getUint8(info + 12);
  final d = view.getUint8(info + 13);
  final rate = (a << 12) | (b << 4) | (c >> 4);
  final channels = ((c >> 1) & 0x07) + 1;
  final bits = (((c & 0x01) << 4) | (d >> 4)) + 1;
  final total = ((d & 0x0F) << 32) | view.getUint32(info + 14);
  return (
    format: ImpulseResponseFormat.flac,
    sampleRate: rate,
    channels: channels,
    frames: total,
    channelMask: null,
    dataOffset: -1,
    bitsPerSample: bits,
    isFloat: false,
  );
}

// ── Analysis ────────────────────────────────────────────────────────────

/// The longest response whose spectrum is computed (2^22 samples).
const int _maxFftSize = 1 << 22;

/// The samples of the WAV [bytes] described by [header], one list per
/// channel, as doubles of full scale 1.
@internal
List<Float64List> wavChannels(Uint8List bytes, IrHeader header) {
  final view = ByteData.sublistView(bytes);
  final n = header.channels;
  final step = header.bitsPerSample ~/ 8;
  final out = [for (var c = 0; c < n; c++) Float64List(header.frames)];
  var at = header.dataOffset;
  for (var i = 0; i < header.frames; i++) {
    for (var c = 0; c < n; c++) {
      out[c][i] = _sample(view, at, header.bitsPerSample, header.isFloat);
      at += step;
    }
  }
  return out;
}

double _sample(ByteData v, int at, int bits, bool isFloat) {
  if (isFloat) {
    return bits == 32
        ? v.getFloat32(at, Endian.little)
        : v.getFloat64(at, Endian.little);
  }
  switch (bits) {
    case 8:
      return (v.getUint8(at) - 128) / 128;
    case 16:
      return v.getInt16(at, Endian.little) / 32768;
    case 24:
      final raw =
          v.getUint8(at) |
          (v.getUint8(at + 1) << 8) |
          (v.getUint8(at + 2) << 16);
      return (raw >= 0x800000 ? raw - 0x1000000 : raw) / 8388608;
    default:
      return v.getInt32(at, Endian.little) / 2147483648;
  }
}

/// The analysis of the WAV [bytes] described by [header].
@internal
ImpulseResponseAnalysis analyseWav(Uint8List bytes, IrHeader header) =>
    analyseChannels(wavChannels(bytes, header), header.sampleRate);

/// The analysis of the response [channels] at [sampleRate].
@internal
ImpulseResponseAnalysis analyseChannels(
  List<Float64List> channels,
  int sampleRate,
) {
  var peakAt = 0;
  var peak = -1.0;
  var dc = 0.0;
  var l1 = 0.0;
  for (final ch in channels) {
    var sum = 0.0;
    var abs = 0.0;
    for (var i = 0; i < ch.length; i++) {
      final s = ch[i];
      sum += s;
      final a = s.abs();
      abs += a;
      if (a > peak) {
        peak = a;
        peakAt = i;
      }
    }
    dc = math.max(dc, sum.abs());
    l1 = math.max(l1, abs);
  }
  double? peakGain;
  final frames = channels.first.length;
  if (frames <= _maxFftSize) {
    var top = 0.0;
    for (final ch in channels) {
      top = math.max(top, _peakMagnitude(ch));
    }
    peakGain = _db(top);
  }
  return ImpulseResponseAnalysis(
    latencySamples: peakAt,
    phase: _phase(channels, peakAt, sampleRate),
    peakGainDb: peakGain,
    dcGainDb: _db(dc),
    l1GainDb: _db(l1),
  );
}

double _db(double gain) =>
    gain <= 0 ? double.negativeInfinity : 20 * math.log(gain) / math.ln10;

ImpulseResponsePhase _phase(
  List<Float64List> channels,
  int peakAt,
  int sampleRate,
) {
  final frames = channels.first.length;
  if (peakAt <= math.min(frames * 0.05, sampleRate * 0.01)) {
    return ImpulseResponsePhase.minimum;
  }
  final centre = (frames - 1) / 2;
  if ((peakAt - centre).abs() <= math.max(1, frames * 0.01)) {
    // Symmetric: the response against itself reversed.
    var dot = 0.0;
    var energy = 0.0;
    for (final ch in channels) {
      for (var i = 0; i < frames; i++) {
        dot += ch[i] * ch[frames - 1 - i];
        energy += ch[i] * ch[i];
      }
    }
    if (energy > 0 && dot / energy > 0.9) return ImpulseResponsePhase.linear;
  }
  return ImpulseResponsePhase.mixed;
}

/// The largest magnitude of the spectrum of [h], zero-padded to twice its
/// length (rounded up to a power of 2, at most [_maxFftSize]), so a peak
/// between two bins is read within a fraction of a dB.
double _peakMagnitude(Float64List h) {
  var n = 1;
  while (n < 2 * h.length && n < _maxFftSize) {
    n <<= 1;
  }
  final re = Float64List(n)..setRange(0, math.min(h.length, n), h);
  final im = Float64List(n);
  _fft(re, im);
  var top = 0.0;
  for (var k = 0; k <= n ~/ 2; k++) {
    top = math.max(top, re[k] * re[k] + im[k] * im[k]);
  }
  return math.sqrt(top);
}

/// An in-place radix-2 FFT of ([re], [im]), whose length is a power of 2.
void _fft(Float64List re, Float64List im) {
  final n = re.length;
  for (var i = 1, j = 0; i < n; i++) {
    var bit = n >> 1;
    for (; j & bit != 0; bit >>= 1) {
      j ^= bit;
    }
    j ^= bit;
    if (i < j) {
      final tr = re[i];
      re[i] = re[j];
      re[j] = tr;
      final ti = im[i];
      im[i] = im[j];
      im[j] = ti;
    }
  }
  for (var len = 2; len <= n; len <<= 1) {
    final angle = -2 * math.pi / len;
    final wr = math.cos(angle);
    final wi = math.sin(angle);
    for (var i = 0; i < n; i += len) {
      var cr = 1.0;
      var ci = 0.0;
      for (var k = 0; k < len ~/ 2; k++) {
        final a = i + k;
        final b = a + len ~/ 2;
        final xr = re[b] * cr - im[b] * ci;
        final xi = re[b] * ci + im[b] * cr;
        re[b] = re[a] - xr;
        im[b] = im[a] - xi;
        re[a] += xr;
        im[a] += xi;
        final nr = cr * wr - ci * wi;
        ci = cr * wi + ci * wr;
        cr = nr;
      }
    }
  }
}
