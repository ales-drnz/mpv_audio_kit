// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license
// that can be found in the LICENSE file.
//
// AUTO-GENERATED: do NOT edit by hand.
//
// Schema-driven coverage of the effects chain (`audioEffectsChain`) and the
// per-filter `toFilterString()` wire output: every parameter of
// every libavfilter audio filter shipped with this build has at
// least one check pinning the wire shape, and every typed enum
// has its `mpvValue` and `fromMpv` round-trip checked exhaustively.
// The cases are data, in _audio_effects_coverage_cases.dart; this file runs them.

import 'package:test/test.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:mpv_audio_kit/src/generated/audio_effects_settings.dart'
    show audioEffectsChain;

part '_audio_effects_coverage_cases.dart';

/// Runs one check and keeps what it threw under [what]: a test then
/// reports every option that fails, not the first one alone.
void _check(List<String> failures, String what, void Function() check) {
  try {
    check();
  } catch (e) {
    failures.add('$what: $e');
  }
}

void main() {
  group('Per-filter wire coverage', () {
    for (final f in _filters) {
      test('${f.cls} (${f.name})', () {
        final label = '@aek_${f.name}_0:lavfi-${f.name}';
        final failures = <String>[];
        _check(failures, 'disabled drops out of the chain', () {
          expect(audioEffectsChain([f.disabled]), '');
        });
        if (f.required.isEmpty) {
          _check(failures, 'every option at its default is the bare name', () {
            expect(audioEffectsChain([f.enabled]), label);
          });
        } else {
          _check(failures, 'the name comes first', () {
            expect(audioEffectsChain([f.enabled]), startsWith(label));
          });
          for (final p in f.required) {
            _check(failures, 'required `$p` is sent', () {
              expect(audioEffectsChain([f.enabled]), contains('$p='));
            });
          }
        }
        for (final (param, effect, wire) in f.wire) {
          _check(failures, '`$param` off its default is sent', () {
            expect(effect.toFilterString(), contains(wire));
          });
        }
        for (final (param, bound, effect) in f.bounds) {
          _check(failures, '`$param` accepts `$bound`', effect.toFilterString);
        }
        for (final (param, effect, wire) in f.digits) {
          _check(failures, '`$param` is sent through params', () {
            expect(effect.toFilterString(), contains(wire));
          });
        }
        expect(failures, isEmpty, reason: failures.join('\n'));
      });
    }
  });

  group('Per-enum round-trip coverage', () {
    for (final e in _enums) {
      test('${e.name} (codegen enum)', () {
        final failures = <String>[];
        e.run(failures);
        expect(failures, isEmpty, reason: failures.join('\n'));
      });
    }
  });
}
