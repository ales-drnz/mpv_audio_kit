// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.
//
// Builds and configures the slow-core libmpv interposer
// (`native/mak_slow_core_shim.c`). Tests point
// `MpvAudioKit.ensureInitialized(libmpv: shim.path)` at the compiled shim
// so every synchronous property/command call pays a configurable stall —
// a deterministic stand-in for a busy mpv playloop (e.g. CoreAudio waking
// a Bluetooth/AirPlay device for seconds during AO init).

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';

import 'libmpv_resolver.dart';
import 'setter_test_helpers.dart';

/// Why the shim cannot be built on this host, or `null` when a C compiler
/// answers. Checked while the tests are declared, so a missing compiler
/// skips them (or fails them on CI) instead of letting them pass empty.
String? shimSkipReason() {
  try {
    if (Process.runSync('cc', ['--version']).exitCode == 0) return null;
  } on ProcessException {
    // Not on PATH.
  }
  return 'no host C compiler, cannot build the slow-core shim';
}

/// Declares a suite that runs [body] against libmpv behind the shim.
/// [shim] is set before [body]'s own setup runs. Without libmpv, a
/// fixture or a C compiler, the tests are skipped, and on CI they fail:
/// there all of them are always there. With `initialize: false` the suite
/// leaves `MpvAudioKit.ensureInitialized` to [body], which passes it
/// `libmpv: shim().path`.
void slowCoreShimSuite(
  void Function(SlowCoreShim Function() shim) body, {
  int getDelayUs = 0,
  String? fixturePath,
  List<String> extraFixtures = const [],
  bool initialize = true,
}) {
  final noCc = shimSkipReason();
  if (noCc != null) {
    if (Platform.environment['CI'] == 'true') {
      test('a host C compiler is available', () => fail(noCc));
      return;
    }
    group(
      'slow-core shim',
      () => body(() => throw StateError(noCc)),
      skip: noCc,
    );
    return;
  }
  SlowCoreShim? built;
  runtimeSuite(
    initialize: false,
    fixturePath: fixturePath,
    extraFixtures: extraFixtures,
    () {
      setUpAll(() async {
        // rootBundle must work for the TLS CA bundle extraction in bring-up.
        TestWidgetsFlutterBinding.ensureInitialized();
        final shim = (await SlowCoreShim.build())!;
        shim.configure(
          realLibmpvPath: resolveLibmpv()!,
          getDelayUs: getDelayUs,
        );
        if (initialize) {
          MpvAudioKit.ensureInitialized(
            libmpv: shim.path,
            hotRestartCleanup: false,
          );
        }
        built = shim;
      });
      body(() => built!);
    },
  );
}

/// A compiled slow-core shim library, ready to be handed to
/// `MpvAudioKit.ensureInitialized(libmpv: …)`.
class SlowCoreShim {
  SlowCoreShim._(this.path) : _lib = DynamicLibrary.open(path);

  /// Absolute path of the compiled shim dylib/so.
  final String path;

  final DynamicLibrary _lib;

  /// Compiles the shim with the host C compiler into a fresh temp dir.
  /// Returns `null` when no usable `cc` is on PATH.
  static Future<SlowCoreShim?> build() async {
    if (shimSkipReason() != null) return null;
    final src =
        '${Directory.current.path}/test/_helpers/native/mak_slow_core_shim.c';
    final outDir = Directory.systemTemp.createTempSync('mak_slow_core_shim');
    final ext = Platform.isMacOS ? 'dylib' : 'so';
    final out = '${outDir.path}/libmpv_slow_core_shim.$ext';
    final result = await Process.run('cc', [
      '-shared',
      '-fPIC',
      '-O1',
      '-o',
      out,
      src,
      '-ldl',
      '-lpthread',
    ]);
    if (result.exitCode != 0) {
      throw StateError(
        'shim compile failed (rc=${result.exitCode}):\n'
        '${result.stdout}\n${result.stderr}',
      );
    }
    return SlowCoreShim._(out);
  }

  /// Points the shim at the real libmpv and sets the stall of the
  /// synchronous reads.
  /// Must run BEFORE the first `Player()` — the shim resolves the real
  /// symbols here, and every isolate that later dlopens the same path
  /// shares this process-wide state.
  void configure({required String realLibmpvPath, int getDelayUs = 0}) {
    final fn = _lib
        .lookupFunction<
          Void Function(Pointer<Utf8>, Int32),
          void Function(Pointer<Utf8>, int)
        >('mak_shim_configure');
    _withString(realLibmpvPath, (p) => fn(p, getDelayUs));
  }

  /// Sets a probe knob: `hook_add_delay_us` (a sleep in front of every
  /// `mpv_hook_add`), `destroy_delay_us` (a sleep in front of every
  /// `mpv_terminate_destroy`), `hide_eof` (non-zero: synchronous flag
  /// reads of `eof-reached` answer 0, the reads the event isolate makes),
  /// `freeze_park` (non-zero: those of `eof-reached`, `pause` and
  /// `keep-open-parked` answer 1, a park the player never sees mpv leave),
  /// `pause_zero_once` (non-zero: the next of `pause` answers 0, and
  /// the `keep-open-parked` after it, as when the read lands while an
  /// unpause that keep-open undoes is in effect), `park_zero_once`
  /// (non-zero: the next of `keep-open-parked` answers 0, as when that
  /// unpause comes after the read of `pause`), `mute_park` (non-zero: the
  /// changes of `eof-reached`, `pause` and `keep-open-parked` never reach
  /// the event isolate, as when mpv samples none of them) or
  /// `stall_park_read_us` (the next of `pause` that answers 1, the read of
  /// a park, returns after that many microseconds, counted in
  /// `park_reads_stalled`).
  void set(String knob, int value) {
    final fn = _lib
        .lookupFunction<
          Void Function(Pointer<Utf8>, Int32),
          void Function(Pointer<Utf8>, int)
        >('mak_shim_set');
    _withString(knob, (p) => fn(p, value));
  }

  /// Makes the synchronous reads of `mpv-version` answer [version], as a
  /// libmpv of another release would, until [reset]. Cut to the length of
  /// the real version.
  void fakeVersion(String version) {
    final fn = _lib
        .lookupFunction<
          Void Function(Pointer<Utf8>),
          void Function(Pointer<Utf8>)
        >('mak_shim_fake_version');
    _withString(version, fn);
  }

  /// Counts the synchronous reads of the property [name] from now on.
  /// Read the count with `counter('watched_gets')`.
  void watchGet(String name) {
    final fn = _lib
        .lookupFunction<
          Void Function(Pointer<Utf8>),
          void Function(Pointer<Utf8>)
        >('mak_shim_watch_get');
    _withString(name, fn);
  }

  /// Holds the reply to the next async request naming [name] (a command
  /// such as `loadfile`, or the property of a get or a set) for [hold]:
  /// mpv runs the request at once, and the reply reaches the player late,
  /// with every event behind it. `counter('replies_held')` counts the
  /// holds that started.
  void holdReply(String name, Duration hold) {
    final fn = _lib
        .lookupFunction<
          Void Function(Pointer<Utf8>, Int32),
          void Function(Pointer<Utf8>, int)
        >('mak_shim_hold_reply');
    _withString(name, (p) => fn(p, hold.inMicroseconds));
  }

  /// Defers the async request naming [name] (a command's first argument,
  /// or the property of a set) that comes after [skip] of them: mpv gets
  /// it only once an event of [afterEvent] has gone to the event isolate,
  /// from this call on, and the isolate asked for the next event, by which
  /// time it has sent the reads that event takes. The reply then reaches
  /// the player behind those reads. `counter('deferred_sent')` counts the
  /// requests sent. A request an earlier call still defers goes to mpv at
  /// once.
  ///
  /// With [afterParkRead] the event is not enough: the isolate must also
  /// have read the keep-open park after it. A restart reaches the isolate
  /// before mpv has found the end again, by a few turns of its playloop,
  /// so the reads of the restart of a seek to the end can still answer
  /// that the file is not at its end; the park then comes with its own
  /// notifications, and their read is the one waited for.
  void deferRequest(
    String name, {
    required int afterEvent,
    int skip = 0,
    bool afterParkRead = false,
  }) {
    final fn = _lib
        .lookupFunction<
          Void Function(Pointer<Utf8>, Int32, Int32, Int32),
          void Function(Pointer<Utf8>, int, int, int)
        >('mak_shim_defer_request');
    _withString(name, (p) => fn(p, afterEvent, skip, afterParkRead ? 1 : 0));
  }

  /// Holds the next async request naming [name] (a command's first
  /// argument, or the property of a set) off mpv until the next request of
  /// that name: it is sent then, just ahead of that one, which goes on as
  /// it would have ([deferRequest] still applies to it). Two requests of
  /// one name reach mpv in their order, and the second cannot come first,
  /// whatever the player reads in between. `counter('held_requests_sent')`
  /// counts the held requests sent.
  void holdRequest(String name) {
    final fn = _lib
        .lookupFunction<
          Void Function(Pointer<Utf8>),
          void Function(Pointer<Utf8>)
        >('mak_shim_hold_request');
    _withString(name, fn);
  }

  /// Answers every synchronous node read of the property [name] from now
  /// on with a byte array of `SIZE_MAX` bytes, which the client cannot
  /// decode. `counter('broken_gets')` counts them.
  void breakNodeGet(String name) {
    final fn = _lib
        .lookupFunction<
          Void Function(Pointer<Utf8>),
          void Function(Pointer<Utf8>)
        >('mak_shim_break_node_get');
    _withString(name, fn);
  }

  /// Refuses every `loadfile` whose URL contains [marker] before it
  /// reaches mpv, with the error of a full reply queue
  /// ([MpvError.mpvErrorEventQueueFull]), the only way mpv turns down an
  /// append. An empty [marker] refuses none. `counter('loadfiles_refused')`
  /// counts them.
  void refuseLoadfile(String marker) {
    final fn = _lib
        .lookupFunction<
          Void Function(Pointer<Utf8>),
          void Function(Pointer<Utf8>)
        >('mak_shim_refuse_loadfile');
    _withString(marker, fn);
  }

  /// A probe counter: `hook_adds_entered`, `hook_adds_inflight`,
  /// `inflight_at_destroy` (the most `mpv_hook_add` calls still running at
  /// an `mpv_terminate_destroy`), `late_hook_adds` (calls on a handle
  /// already destroyed, which the shim does not forward), `destroys`,
  /// `destroys_done_at_create` (the destroys that had returned when the
  /// last `mpv_create` began), `hooks_pending_at_destroy` (hooks mpv fired and nobody continued
  /// before the destroy), `watched_gets`, `pause_zero_reads`,
  /// `park_reads_stalled`, `broken_gets`, `replies_held`,
  /// `loadfiles_refused`, `deferred_sent` and `held_requests_sent`.
  int counter(String name) {
    final fn = _lib
        .lookupFunction<
          Int32 Function(Pointer<Utf8>),
          int Function(Pointer<Utf8>)
        >('mak_shim_counter');
    return _withString(name, fn);
  }

  /// Zeroes the counters and the knobs. The stalls stay. A request
  /// [deferRequest] or [holdRequest] still keeps goes to mpv now, so the
  /// call that made it does not wait forever.
  void reset() =>
      _lib.lookupFunction<Void Function(), void Function()>('mak_shim_reset')();

  static T _withString<T>(String s, T Function(Pointer<Utf8>) f) {
    final p = s.toNativeUtf8();
    try {
      return f(p);
    } finally {
      calloc.free(p);
    }
  }
}
