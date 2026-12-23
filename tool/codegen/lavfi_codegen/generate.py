#!/usr/bin/env python3
"""Stage 2 of the lavfi codegen: read `schema.json` and emit the typed
effects API under `lib/src/generated/` (paths from `[output]` in the
consumer TOML):
  - `audio_effects.dart`: the `AudioFilter` id enum and every Dart enum
    derived from libavfilter AVOption `.unit` groups.
  - `audio_effects_settings.dart`: the sealed `AudioEffect` stage, the
    `RawAudioEffect` escape hatch, one `<FilterPascal>Effect` class per
    whitelisted filter and the chain helpers (`audioEffectsChain`,
    `audioEffectsDiff`). Imports the enums file.
  - `audio_effects_extensions.dart`: the hand-written typed helpers from
    `static/`, re-emitted with the generated banner.

Run through the CLI (tool/codegen/regen.sh does it):

    python3 -m lavfi_codegen --config mpv_audio_kit.toml generate

Idempotent. Runs `dart format` on each emitted file.

Naming rules:
  - Effect class:     `<FilterPascal>Effect` (e.g. `AcompressorEffect`).
  - Param field:      ffmpeg AVOption.name in camelCase (`level_in` →
                      `levelIn`). Dart reserved word → trailing underscore
                      (`type` → `type_`). Digit-prefix names → routed via
                      `Map<String, T> params` keyed by the exact ffmpeg
                      identifier.
  - Enum type:        `<FilterPascal><UnitPascal>` (e.g. `AgateMode`).
                      Members are the ffmpeg CONST name in camelCase;
                      digit-prefix members get an `n` prefix (`n50fm` →
                      `'50fm'`).

Wire format: every enabled stage emits `lavfi-NAME=k=v:...`, joined with
`,` in list order. With `features.emit_af_labels` each typed stage is
wrapped in its stable `@aek_<filter>_<n>:` label, which the
`af-command` diff addresses.
"""
from __future__ import annotations

import json
import re
import subprocess
import sys
from pathlib import Path

from .config import Config, NamingConfig, WireConfig
from .required_params import REQUIRED_PARAMS, SAMPLE_VALUES, required_for

# Sentinel default for required constructor params. A required field is
# non-nullable, has NO `= default`, and is emitted as a `required this.x`
# arg in the const constructor. `_ctor_field_spec` returns this in the
# default-literal slot so the const-ctor emitter can branch on identity.
_REQUIRED = object()

# Per-run wire-format config. Populated by run(); the per-class
# emission helpers consult it for the lavfi-/empty prefix and for the
# enum accessor name (`mpvValue`/`fromMpv` vs `ffmpegValue`/
# `fromFfmpeg`). Kept as a module-level handle because the emission
# helpers are called recursively from many points; threading config
# through every call would explode the diff for no gain.
_WIRE: WireConfig = WireConfig()

# Feature-gated emission (set from config in run()): `@label:` chain
# syntax and the af-command runtime diff are mpv-specific wire features.
_EMIT_LABELS: bool = False
_EMIT_DIFF: bool = False

# Per-run domain naming (set from config in run()): the Dart identifiers + doc
# nouns that differ between the audio and video flavors. Defaults reproduce the
# historical audio output verbatim.
_NAMING: NamingConfig = NamingConfig()
# Basename of the enums file the settings file imports (e.g.
# `audio_effects.dart` / `video_effects.dart`). Set in run() from output paths.
_ENUMS_IMPORT: str = "audio_effects.dart"

# Whitelist of (filter, param) pairs whose ffmpeg AVOption table is
# internally inconsistent — the C source itself declares a default
# outside the [min, max] range. The codegen omits the bound assert
# for these so default-constructed Settings don't blow up. Anything
# else that triggers the same condition is almost always a parser
# bug; the codegen prints a WARNING to stderr in that case.
_INTERNALLY_INCONSISTENT_DEFAULTS: set[tuple[str, str]] = {
    ("acrusher", "dc"),  # default=1, min=4 (af_acrusher.c)
}

# Options that give the filter a video output (ff_append_outpad with
# AVMEDIA_TYPE_VIDEO in af_aiir.c, af_anequalizer.c and f_ebur128.c). mpv
# takes a filter with one output only, so it refused the whole chain. The
# fields stay, deprecated, and are never sent.
VIDEO_OUTPUT_OPTIONS: set[tuple[str, str]] = {
    ("aiir", "response"),
    ("anequalizer", "curves"),
    ("ebur128", "video"),
}

DART_RESERVED_WORDS = {
    "abstract", "as", "assert", "async", "await", "break", "case", "catch",
    "class", "const", "continue", "covariant", "default", "deferred", "do",
    "dynamic", "else", "enum", "export", "extends", "extension", "external",
    "factory", "false", "final", "finally", "for", "function", "get", "hide",
    "if", "implements", "import", "in", "interface", "is", "late", "library",
    "mixin", "new", "null", "of", "on", "operator", "part", "rethrow", "return",
    "set", "show", "static", "super", "switch", "sync", "this", "throw", "true",
    "try", "typedef", "var", "void", "while", "with", "yield",
    "bool", "double", "int", "num", "String", "List", "Map", "Set",
    "Object", "Function", "Future", "Stream", "Iterable",
}


# ── Identifier helpers ─────────────────────────────────────────────────


def _to_pascal(snake: str) -> str:
    parts = re.split(r"[^A-Za-z0-9]+", snake)
    return "".join(p[:1].upper() + p[1:] for p in parts if p)


def _settings_class_name(filter_name: str) -> str:
    """`equalizer` → `EqualizerEffect`: the filter's lavfi name, suffixed so
    short names (Bass, Pan, Surround) never collide with app classes."""
    sanitised = re.sub(r"[^A-Za-z0-9_]", "_", filter_name)
    return sanitised[:1].upper() + sanitised[1:] + "Effect"


def _camel(snake: str) -> str:
    """ffmpeg's snake_case → Dart lowerCamelCase: `level_in` → `levelIn`,
    `lr_to_l_plus_r` → `lrToLPlusR`, an all-caps word lowered (`LUFS` →
    `lufs`)."""
    parts = [p for p in snake.split("_") if p]
    if not parts:
        return snake
    head = parts[0]
    head = head.lower() if head.isupper() else head[:1].lower() + head[1:]
    return head + "".join(p[:1].upper() + p[1:] for p in parts[1:])


def effect_params(fdata: dict) -> dict:
    """The params an effect class exposes: every settable (non-readonly)
    option, minus case-only aliases. ffmpeg declares some options twice
    for the same field (loudnorm's `I` and `i`, `LRA` and `lra`), which
    would collapse onto one camelCase name; the lowercase spelling wins."""
    params = {n: p for n, p in fdata["params"].items() if not p.get("readonly")}
    by_dart: dict[str, str] = {}
    for name in params:
        dart = _param_dart_name(name)
        kept = by_dart.get(dart)
        if kept is None or (kept != kept.lower() and name == name.lower()):
            by_dart[dart] = name
    keep = set(by_dart.values())
    return {n: p for n, p in params.items() if n in keep}


# Members every effect class already has; a param whose Dart name lands on
# one gets a `Value` suffix instead.
_EFFECT_MEMBERS = {
    "enabled", "filter", "filterName", "copyWith", "toFilterString",
    "hashCode", "runtimeType", "toString", "noSuchMethod",
}


def _bundle_field_name(filter_name: str) -> str:
    if filter_name in DART_RESERVED_WORDS:
        return filter_name + "_"
    return filter_name


def _param_dart_name(name: str) -> str:
    dart = _camel(name)
    if dart in DART_RESERVED_WORDS:
        return dart + "_"
    if dart in _EFFECT_MEMBERS:
        return dart + "Value"
    return dart


_CODE_SPAN = re.compile(r"(`[^`]*`)")


def _doc_text(text: str) -> str:
    """Escapes square brackets in FFmpeg prose outside code spans.

    dartdoc reads `[x]` as a reference, so ranges such as `[0 - 1]` and
    option grammars such as `[delay [gain]]` would become broken links.
    """
    parts = _CODE_SPAN.split(text)
    for i in range(0, len(parts), 2):
        parts[i] = parts[i].replace("[", r"\[").replace("]", r"\]")
    return "".join(parts)


_SPECIAL_CHAR_MAP = {
    ">": "_to_",
    "+": "_plus_",
    "-": "_minus_",
}


def _enum_member_dart_name(name: str) -> str:
    """ffmpeg CONST names are reused verbatim modulo three escapes:
      - digit-prefix → `n` prefix (`50fm` → `n50fm`).
      - reserved word → trailing underscore (`true` → `true_`).
      - special chars (`>`, `+`, `-`) → readable replacements so members
        like `lr>l+r` and `lr>l-r` (both ffmpeg `mode` CONSTs of
        stereotools) don't collapse to the same identifier.
    The wire-side enum accessor always returns the original ffmpeg name."""
    if not name:
        return "valueUnknown"
    sanitised = "".join(_SPECIAL_CHAR_MAP.get(ch, ch) for ch in name)
    sanitised = re.sub(r"[^A-Za-z0-9_]", "_", sanitised)
    sanitised = re.sub(r"_+", "_", sanitised).strip("_")
    if not sanitised:
        sanitised = "value_unknown"
    if not re.match(r"^[A-Za-z_]", sanitised):
        sanitised = "n" + sanitised
    sanitised = _camel(sanitised)
    if sanitised in DART_RESERVED_WORDS:
        sanitised += "_"
    return sanitised


# ── Literal formatters ─────────────────────────────────────────────────

# C limit macros sometimes survive in `default` values from the runtime
# (`ffmpeg -h filter=`) introspection — the C-source AVOption parser resolves
# them numerically, the help text doesn't. Map them to Dart numeric literals so
# the emitted constructor defaults compile. (ffmpeg uses *_MAX sentinels as
# "unset" markers; emitting the same numeric keeps the "omit when == default"
# wire logic exact.)
_C_LIMIT_MACROS = {
    "DBL_MAX": "1.7976931348623157e+308",
    "-DBL_MAX": "-1.7976931348623157e+308",
    "FLT_MAX": "3.4028234663852886e+38",
    "-FLT_MAX": "-3.4028234663852886e+38",
    "DBL_MIN": "2.2250738585072014e-308",
    "FLT_MIN": "1.1754943508222875e-38",
    "INT_MAX": "2147483647",
    "INT_MIN": "-2147483648",
    "UINT32_MAX": "4294967295",
}


def _normalise_double_literal(raw: str) -> str:
    m = re.match(r"^(-?\d+(?:\.\d*)?(?:[eE][-+]?\d+)?)[fF]$", raw)
    if m:
        raw = m.group(1)
    if raw.endswith("."):
        return raw + "0"
    if "." in raw or "e" in raw or "E" in raw:
        return raw
    return raw + ".0"


def _dart_default_literal(dart_type: str, raw: str) -> str:
    raw = _C_LIMIT_MACROS.get(str(raw).strip(), raw)
    if dart_type == "bool":
        return "true" if raw in ("1", "true") else "false"
    if dart_type == "string":
        if raw.startswith('"') and raw.endswith('"'):
            return f"'{raw[1:-1]}'"
        return f"'{raw}'"
    if dart_type == "duration":
        # `Duration(microseconds: 0)` trips avoid_redundant_argument_values
        # (0 is the constructor default) — emit the canonical zero instead.
        return (
            "Duration.zero"
            if str(raw).strip() in ("0", "0.0")
            else f"const Duration(microseconds: {raw})"
        )
    if dart_type == "double":
        return _normalise_double_literal(raw)
    if dart_type in ("int",):
        return raw
    # Fallback (e.g. channel-layout strings such as `"stereo"`): normalise
    # any double-quoted literal to Dart single quotes (prefer_single_quotes).
    if raw.startswith('"') and raw.endswith('"'):
        return f"'{raw[1:-1]}'"
    return raw


def _dart_field_type(dart_type: str, enum_id: str | None) -> str:
    """Returns the Dart type for a regular param (not nullable, not Map)."""
    if dart_type == "double":
        return "double"
    if dart_type == "int":
        return "int"
    if dart_type == "bool":
        return "bool"
    if dart_type == "string":
        return "String"
    if dart_type == "duration":
        return "Duration"
    if dart_type == "chlayout":
        return "String"
    if dart_type == "enum":
        return enum_id or "int"
    if dart_type == "flags":
        return f"Set<{enum_id}>" if enum_id else "Set<String>"
    return "Object"


def _format_value_expr(name: str, dart_type: str, nullable: bool) -> str:
    dn = _param_dart_name(name) + ("!" if nullable else "")
    if dart_type == "double":
        return f"_wireDouble({dn})"
    if dart_type == "int":
        return f"{dn}.toString()"
    if dart_type == "bool":
        return f"({dn} ? '1' : '0')"
    if dart_type == "duration":
        return f"_wireDuration({dn})"
    if dart_type == "enum":
        return f"{dn}.{_WIRE.value_getter}"
    if dart_type == "flags":
        # Render as `+v1+v2` per ffmpeg flag CSV conventions; the
        # leading `+` makes the chain string equivalent to a CSV write.
        return (
            f"{dn}.map((e) => e.{_WIRE.value_getter}).join('+')"
        )
    if dart_type in ("string", "chlayout"):
        # Quoted so mpv's filter-args parser doesn't split on internal
        # `:` `=` `,` `|` characters within the value (see _wireString).
        return f"_wireString({dn})"
    return dn


# ── Emission ───────────────────────────────────────────────────────────


_COPYRIGHT = (
    "// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.\n"
    "// All rights reserved.\n"
    "// Use of this source code is governed by BSD 3-Clause license\n"
    "// that can be found in the LICENSE file.\n"
    "//\n"
    "// AUTO-GENERATED: do not edit by hand.\n"
)

# The enums and the settings carry, in their documentation comments, the
# descriptions FFmpeg gives its filters and options (doc/filters.texi and the
# AVOption help of libavfilter): that text is FFmpeg's, not ours.
_COPYRIGHT_FFMPEG_TEXT = _COPYRIGHT + (
    "//\n"
    "// The descriptions of the filters and of their options in the\n"
    "// documentation comments are FFmpeg's (doc/filters.texi and the option\n"
    "// help of libavfilter, https://ffmpeg.org) and keep FFmpeg's licenses: the\n"
    "// LGPL, version 2.1 or later (FFmpeg's LICENSE.md), and for the option help of\n"
    "// deesser, arnndn and hdcd the MIT or BSD terms of their source files; the BSD\n"
    "// 3-Clause license above covers the rest of this file.\n"
)


def _emit_test_filter_names(sorted_names: list[str]) -> str:
    """Test-side mirror of every typed audio filter name. Imported by
    runtime tests that exercise the bundled libmpv binary's filter
    registry without consuming the public effect classes."""
    body = [_COPYRIGHT, ""]
    body.append("library;")
    body.append("")
    body.append(
        f"/// Names of every typed {_NAMING.noun} filter of the public API, in"
    )
    body.append("/// alphabetical order. Kept in `test/` because no production code")
    body.append("/// consumes the list.")
    body.append(f"const List<String> {_NAMING.test_names_const} = [")
    for name in sorted_names:
        body.append(f"  '{name}',")
    body.append("];")
    return "\n".join(body) + "\n"


def _emit_audio_effect_enum(sorted_names: list[str]) -> str:
    """Singular `AudioEffect` enum — one value per typed audio filter.
    Identifies one typed effect class for APIs that pick a
    single filter (e.g. `PlayerStream.tap`). Enum value name == mpv
    filter type name, exposed verbatim through [filterName]. Appended
    to the multi-enum `audio_effects.dart` file alongside the AVOption
    enums to avoid a near-identical second filename in the directory.
    """
    body: list[str] = []
    body.append("")
    body.append(f"/// Identifies one of the typed {_NAMING.noun} filters: one value per")
    body.append("/// `XxxEffect` class, i.e. per filter compiled into the bundled")
    body.append("/// libmpv. Use it as a typed identifier in APIs that pick a filter,")
    body.append(
        f"/// e.g. `player.stream.tap({_NAMING.enum_name}.equalizer, "
        "side: TapSide.post)`."
    )
    body.append(f"enum {_NAMING.enum_name} {{")
    for name in sorted_names:
        body.append(f"  /// The `{name}` {_NAMING.noun} filter.")
        body.append(f"  {_bundle_field_name(name)},")
    body.append("  ;")
    body.append("")
    body.append("  /// mpv filter-type name. Coincides with the enum value")
    body.append("  /// [name] for every entry on the current whitelist; the")
    body.append("  /// getter exists so consumers don't depend on that")
    body.append("  /// coincidence (a future filter colliding with a Dart")
    body.append("  /// reserved word would gain a trailing `_` on its enum")
    body.append("  /// value, which this getter would strip).")
    body.append("  String get filterName {")
    body.append("    final n = name;")
    body.append("    return n.endsWith('_') ? n.substring(0, n.length - 1) : n;")
    body.append("  }")
    body.append("}")
    return "\n".join(body)




def _emit_enums_header() -> str:
    return (
        _COPYRIGHT_FFMPEG_TEXT
        # unnecessary_ignore: the names below cover every flavor, and an
        # audio file needs fewer of them.
        + "// ignore_for_file: unnecessary_ignore, constant_identifier_names,"
        " camel_case_types,"
        " non_constant_identifier_names\n"
    )


# The lints the settings library and its parts leave off: the generated
# code spells strings and control flow the generator's way.
_SETTINGS_IGNORES = (
    "// ignore_for_file: unnecessary_ignore, non_constant_identifier_names,"
    " constant_identifier_names, camel_case_types,"
    " curly_braces_in_flow_control_structures,"
    " prefer_adjacent_string_concatenation,"
    " prefer_interpolation_to_compose_strings\n"
)


def _emit_settings_part_header(library: str) -> str:
    """The head of one effect's part of the settings library."""
    return _COPYRIGHT_FFMPEG_TEXT + _SETTINGS_IGNORES + "\n" + f"part of '{library}';\n"


def _import_line(entry: str) -> str:
    """The import directive of an [hand_parts] import entry: a URI,
    optionally followed by ` as <prefix>`."""
    uri, _, prefix = entry.partition(" as ")
    return f"import '{uri}'" + (f" as {prefix}" if prefix else "") + ";\n"


def _emit_settings_header(
    *,
    needs_set: bool = True,
    needs_map: bool = True,
    needs_duration: bool = True,
    parts: list[str] = (),
    imports: tuple[str, ...] = (),
) -> str:
    # `_setEq` / `_mapEq` are emitted only when some field actually uses them
    # (Set / Map params). Audio has both, so its output is unchanged; a flavor
    # with neither (video) omits them rather than tripping `unused_element`.
    parts: list[str] = [
        _COPYRIGHT_FFMPEG_TEXT,
        _SETTINGS_IGNORES,
        "\n",
        *sorted(
            _import_line(u) for u in ("dart:convert", *imports)
            if u.startswith("dart:")
        ),
        "\n"
        "import 'package:meta/meta.dart';\n"
        "\n",
        *sorted(
            _import_line(u)
            for u in (_NAMING.sentinel_import, _ENUMS_IMPORT, *imports)
            if not u.startswith("dart:")
        ),
        "\n",
        # One part per effect class.
        *(f"part '{uri}';\n" for uri in parts),
        "\n" if parts else "",
        "// Collection equality helpers used by the generated `==`. Kept\n"
        "// inline to avoid a transitive `package:collection` dependency.\n",
    ]
    if needs_set:
        parts.append(
            "bool _setEq<T>(Set<T> a, Set<T> b) {\n"
            "  if (identical(a, b)) return true;\n"
            "  if (a.length != b.length) return false;\n"
            "  for (final e in a) {\n"
            "    if (!b.contains(e)) return false;\n"
            "  }\n"
            "  return true;\n"
            "}\n"
            "\n"
        )
    if needs_map:
        parts.append(
            "bool _mapEq<K, V>(Map<K, V> a, Map<K, V> b) {\n"
            "  if (identical(a, b)) return true;\n"
            "  if (a.length != b.length) return false;\n"
            "  for (final entry in a.entries) {\n"
            "    if (!b.containsKey(entry.key) || b[entry.key] != entry.value) {\n"
            "      return false;\n"
            "    }\n"
            "  }\n"
            "  return true;\n"
            "}\n"
            "\n"
        )
    parts.append(
        f"/// Wire-format a double for the lavfi {_NAMING.wire_word}-chain. "
        "Uses 3-decimal\n"
        "/// fixed-point when that is exact, 6 decimals when it is not (so\n"
        "/// `0.0014` keeps its digits), and an exponential for tiny values\n"
        "/// that would otherwise round to `0.000` (e.g. `1e-6` for\n"
        "/// `asoftclip.threshold`'s minimum).\n"
        "/// `toStringAsExponential()` is deterministic across runtimes\n"
        "/// (Dart's `toString()` chooses between decimal and exponential\n"
        f"/// based on magnitude and platform), and {_WIRE.accessor}'s "
        "AVOption parser\n"
        "/// accepts exponential floats natively.\n"
        "String _wireDouble(double v) {\n"
        "  final fixed = v.toStringAsFixed(3);\n"
        "  if (v == 0 || double.parse(fixed) == v) return fixed;\n"
        "  if (v.abs() < 0.001) return v.toStringAsExponential();\n"
        "  return v.toStringAsFixed(6);\n"
        "}\n"
        "\n"
        "/// Wire-format a string option. `[...]` keeps `:` `=` `,` `|` in the\n"
        "/// value, but ends at the `]` that balances the first `[`: a value\n"
        "/// with a bracket takes mpv's `%len%` form instead, its length in\n"
        "/// UTF-8 bytes, which holds any text.\n"
        "String _wireString(String v) {\n"
        "  if (!v.contains('[') && !v.contains(']')) return '[' + v + ']';\n"
        "  return '%' + utf8.encode(v).length.toString() + '%' + v;\n"
        "}\n"
    )
    if needs_map:
        parts.append(
            "\n"
            "final RegExp _paramKey = RegExp(r'^[A-Za-z0-9_-]+$');\n"
            "\n"
            "/// The key of a raw `params` entry, an FFmpeg option name: a `:` or a\n"
            "/// `,` in it would add options or filters to the chain.\n"
            "String _wireKey(String k) {\n"
            "  if (_paramKey.hasMatch(k)) return k;\n"
            "  throw ArgumentError.value(k, 'params', 'not an option name');\n"
            "}\n"
        )
    if needs_duration:
        parts.append(
            "\n"
            "/// Wire-format a duration option, in seconds: 3 decimals when that is\n"
            "/// exact, 6 when it is not, which holds every microsecond. Never an\n"
            "/// exponent: duration options go through av_parse_time, which refuses\n"
            "/// one.\n"
            "String _wireDuration(Duration d) {\n"
            "  final v = d.inMicroseconds / 1e6;\n"
            "  final fixed = v.toStringAsFixed(3);\n"
            "  return double.parse(fixed) == v ? fixed : v.toStringAsFixed(6);\n"
            "}\n"
        )
    return "".join(parts)


def _emit_enum(
    enum_id: str,
    members: list[dict],
    filter_name: str,
    option: str | None,
) -> str:
    """One Dart enum per AVOption `.unit` group. Members carry their
    exact ffmpeg CONST name in the wire accessor (`mpvValue` for the
    mpv-flavoured consumer, `ffmpegValue` for the plain-FFmpeg one).
    The `fromX` parser is non-throwing — defaults to the first member
    on unknown input — per project conventions."""
    getter = _WIRE.value_getter
    parser = _WIRE.from_method
    consumer_label = "mpv" if _WIRE.accessor == "mpv" else "ffmpeg"
    lines: list[str] = []
    lines.append("")
    if option:
        lines.append(
            f"/// Values for the `{option}` option of the `{filter_name}` "
            f"{_NAMING.noun} filter."
        )
    else:
        lines.append(
            f"/// Enumerated option values for the `{filter_name}` "
            f"{_NAMING.noun} filter."
        )
    lines.append(f"enum {enum_id} {{")
    for m in members:
        member_name = _enum_member_dart_name(m["name"])
        desc = (m.get("desc") or "").replace("\n", " ").strip()
        if desc:
            lines.append(f"  /// {desc}")
        else:
            lines.append(f"  /// The `{m['name']}` option value.")
        lines.append(f"  {member_name},")
    lines.append("  ;")
    lines.append("")
    lines.append(f"  /// Wire-side string consumed by {consumer_label}.")
    # The one place a member meets its FFmpeg name; the parser below
    # reads it back.
    lines.append(f"  String get {getter} => switch (this) {{")
    for m in members:
        member_name = _enum_member_dart_name(m["name"])
        lines.append(f"    {member_name} => '{m['name']}',")
    lines.append("  };")
    lines.append("")
    lines.append(f"  /// Parses a {consumer_label} wire string back into a [{enum_id}].")
    lines.append("  /// Unknown or empty input falls back to the first member.")
    first = _enum_member_dart_name(members[0]["name"])
    lines.append(
        f"  static {enum_id} {parser}(String? raw) => "
        f"values.firstWhere((v) => v.{getter} == raw, orElse: () => {first});"
    )
    lines.append("}")
    return "\n".join(lines)


def _resolve_enum_default(enum_id: str | None, raw_default: str | None) -> str | None:
    """Map an enum default back to a member name.

    Three strategies, tried in order:
      1. INT default `{.i64=42}` → match the member with matching value.
      2. SYMBOL default `{.i64=QFACTOR}` → match the member whose CONST
         row was itself `{.i64=QFACTOR}` (parse.py captures these as
         `symbol` on the EnumValue).
      3. Positional fallback for unit enums whose CONST rows are ALL
         symbol-typed (every `value` is None) — common pattern when
         a unit's CONSTs reference a C `enum {…}` rather than int
         literals. C enums number sequentially from 0, so default N
         picks members[N] when in range. Mirrors the convention
         ffmpeg's own help text uses to print these defaults.

    Returns the member's option name (Dart-cased) or `None` if no
    strategy resolves — caller makes the field nullable in that case.
    """
    if not enum_id or raw_default is None:
        return None
    members = _ENUM_LOOKUP.get(enum_id, [])
    if not members:
        return None
    # 1) Integer default.
    default_int: int | None = None
    try:
        default_int = int(str(raw_default))
        chosen = next(
            (m for m in members if m.get("value") == default_int),
            None,
        )
        if chosen is not None:
            return _enum_member_dart_name(chosen["name"])
    except (ValueError, TypeError):
        pass
    # 2) Symbol default.
    raw = str(raw_default).strip()
    if re.match(r"^[A-Za-z_][A-Za-z0-9_]*$", raw):
        chosen = next(
            (m for m in members if m.get("symbol") == raw),
            None,
        )
        if chosen is not None:
            return _enum_member_dart_name(chosen["name"])
    # 3) Positional fallback (all-symbol unit).
    if default_int is not None and all(m.get("value") is None for m in members):
        if 0 <= default_int < len(members):
            return _enum_member_dart_name(members[default_int]["name"])
    return None


def _ctor_field_spec(pname: str, p: dict) -> tuple[str, str, bool]:
    """Returns (dart_type, default_literal_or_empty, nullable). The dart_type
    is the field's declared type. The default literal is "" when the field
    is nullable (no default needed). nullable=True means the field accepts
    null and the copyWith path needs the sentinel.

    Required params (init/config fails in ffmpeg if unset) are emitted as
    non-nullable, default-less `required` ctor args: the dart_type is the
    bare (non-nullable) type, the default slot is the `_REQUIRED` sentinel,
    and nullable is False."""
    if p.get("required"):
        return _dart_field_type(p["type"], p.get("enum_id")), _REQUIRED, False
    ptype = p["type"]
    enum_id = p.get("enum_id")
    field_type = _dart_field_type(ptype, enum_id)
    if ptype == "flags":
        return field_type, f"<{enum_id}>{{}}", False
    if ptype == "enum":
        member = _resolve_enum_default(enum_id, p.get("default"))
        if member is not None:
            return field_type, f"{enum_id}.{member}", False
        return f"{field_type}?", "", True
    if p.get("default") is not None:
        return field_type, _dart_default_literal(ptype, p["default"]), False
    return f"{field_type}?", "", True


def _js_safe_int_literal(lit: str) -> str:
    """An int bound that also compiles to JavaScript, where an integer
    literal beyond 2^53 is an error: such a bound (the int64 limits of
    libavfilter, 2^63 - 1) is written as `<hi> * 1024 + <lo>`, the same
    value natively and the nearest double in JavaScript."""
    try:
        value = int(lit)
    except ValueError:
        return lit
    if abs(value) <= 2**53:
        return lit
    hi, lo = divmod(value, 1024)
    return f"{hi} * 1024 + {lo}"


def _emit_param_constants(params: dict) -> list[str]:
    """For every numeric parameter (`double` / `int`) with a `min`,
    `max`, or `default` declared by ffmpeg, emit a public
    `static const` field exposing that bound.

    Naming: `<dartName>Min`, `<dartName>Max`, `<dartName>Default`. UI
    builders consume these to populate slider / knob bounds, runtime
    validators, tooltips — everything that today would otherwise have
    to grep the source or guess (and crash on the asserts in
    `toFilterString()`).

    Single source of truth: the same `p["min"]` / `p["max"]` /
    `p["default"]` values feed the consts AND the asserts AND the
    constructor's default literal, so they cannot drift across
    regeneration runs.

    Skipped:
    - non-numeric params (bool / enum / flags / string / duration —
      either type-safe, range-less, or not knob-able);
    - bounds that fail to parse as the declared Dart numeric type
      (rare AVOption corner cases).
    """
    out: list[str] = []
    for pname, p in params.items():
        if p["type"] not in ("double", "int"):
            continue
        dart_name = _param_dart_name(pname)
        type_name = "double" if p["type"] == "double" else "int"
        const_doc = {"Default": "Default", "Min": "Minimum", "Max": "Maximum"}
        for suffix, key in (("Default", "default"), ("Min", "min"), ("Max", "max")):
            raw = p.get(key)
            if raw is None:
                continue
            try:
                lit = _dart_default_literal(type_name, str(raw))
            except Exception:
                continue
            if type_name == "int":
                lit = _js_safe_int_literal(lit)
            out.append(f"  /// {const_doc[suffix]} value for [{dart_name}].")
            out.append(
                f"  static const {type_name} {dart_name}{suffix} = {lit};"
            )
    return out


# A field of a settings class: (Dart name, Dart type, default literal or
# _REQUIRED, nullable).
_Field = tuple[str, str, object, bool]


def _map_value_type(invalid: dict) -> str:
    """The Map value type for the digit-prefix routes. If every invalid
    param is the same Dart type we can keep the map typed; otherwise fall
    back to Object."""
    invalid_types = {p["type"] for p in invalid.values()}
    if invalid_types == {"double"}:
        return "double"
    if invalid_types == {"int"}:
        return "int"
    if invalid_types and len(invalid_types) == 1:
        only = next(iter(invalid_types))
        return _dart_field_type(only, None)
    return "Object"


def _settings_fields(
    filter_name: str, params: dict, invalid: dict, map_value_type: str
) -> list[_Field]:
    """Every (name, dart_type, default, nullable) tuple of the class. The
    rest of the emission is a fold over this list — keeps the bookkeeping
    for ctor / copyWith / == / hashCode / toString in lockstep."""
    fields: list[_Field] = []
    fields.append(("enabled", "bool", "true", False))
    for pname, p in params.items():
        dart_name = _param_dart_name(pname)
        ftype, default_lit, nullable = _ctor_field_spec(pname, p)
        fields.append((dart_name, ftype, default_lit, nullable))
    _names = [f[0] for f in fields]
    if len(_names) != len(set(_names)):
        sys.exit(f"{filter_name}: Dart field names collide: {sorted(_names)}")
    if invalid:
        map_type = f"Map<String, {map_value_type}>"
        fields.append(
            ("params", map_type, f"<String, {map_value_type}>{{}}", False)
        )
    return fields


def _emit_class_doc(
    filter_name: str, description: str, params: dict, invalid: dict
) -> list[str]:
    """The doc comment of the class: the filter's description, then one
    line per parameter."""
    lines: list[str] = []
    lines.append("")
    lines.append(f"/// Configuration for the `{filter_name}` {_NAMING.noun} effect.")
    if description:
        lines.append("///")
        for dl in description.splitlines():
            stripped = _doc_text(dl.rstrip())
            lines.append(f"/// {stripped}" if stripped else "///")
    if params:
        lines.append("///")
        lines.append("/// Parameters:")
        for pname, p in params.items():
            extras: list[str] = []
            if p.get("min") is not None and p.get("max") is not None:
                extras.append(f"range {p['min']}..{p['max']}")
            if p.get("default") is not None:
                extras.append(f"default {p['default']}")
            # AVOption flag bits — surface in the doc so consumers
            # don't have to grep the ffmpeg source. Only the bits
            # that change usage are surfaced (export+readonly = stat
            # output, runtime = live-tunable, array = wire as
            # separator-joined string, deprecated = phasing out).
            if p.get("is_array"):
                extras.append(
                    f"array, base={p.get('av_type', 'AV_OPT_TYPE_STRING')}, "
                    f"sep='{p.get('array_sep', '|')}'"
                )
            if p.get("readonly") and p.get("export"):
                extras.append("readonly stat output")
            elif p.get("runtime"):
                extras.append("runtime-tunable")
            if p.get("deprecated") or p.get("video_output"):
                extras.append("DEPRECATED")
            extra_str = f" ({', '.join(extras)})" if extras else ""
            desc = _doc_text(
                (p.get("desc_long") or p.get("desc") or "").replace("\n", " ").strip()
            )
            lines.append(f"/// - [{_param_dart_name(pname)}]: {desc}{extra_str}")
    if invalid:
        lines.append("///")
        lines.append("/// Parameters whose names start with a digit, addressed by")
        lines.append("/// their original key in the [params] map:")
        for pname, p in invalid.items():
            extras = []
            if p.get("min") is not None and p.get("max") is not None:
                extras.append(f"range {p['min']}..{p['max']}")
            if p.get("default") is not None:
                extras.append(f"default {p['default']}")
            extra_str = f" ({', '.join(extras)})" if extras else ""
            desc = _doc_text(
                (p.get("desc_long") or p.get("desc") or "").replace("\n", " ").strip()
            )
            lines.append(f"/// - `{pname}`: {desc}{extra_str}")
    return lines


_VIDEO_OUTPUT_DEPRECATED = (
    "@Deprecated('It has no effect: it asks for a video output. "
    "It goes away in 0.10.0.')"
)


def _emit_fields(fields: list[_Field], params: dict) -> list[str]:
    """The final fields, each with its doc comment. @Deprecated lands on
    the field itself so a consumer's reference (constructor, copyWith,
    direct read) is called out by `dart analyze`. The bundle's `enabled`
    field never carries an annotation; only AVOptions tagged with
    AV_OPT_FLAG_DEPRECATED do."""
    lines: list[str] = []
    _dep_params = {
        pname for pname, p in params.items() if p.get("deprecated")
    }
    # ffmpeg short description per Dart-cased field name, reused verbatim
    # as the field's doc comment so the public API is self-documenting.
    _field_desc = {
        _param_dart_name(pn): _doc_text(
            (p.get("desc") or "").replace("\n", " ").strip()
        )
        for pn, p in params.items()
    }
    for name, ftype, _, _ in fields:
        # Field doc — the effect's `enabled` flag, the digit-prefixed
        # `params` escape hatch, or the per-AVOption ffmpeg description.
        if name == "enabled":
            lines.append(
                "  /// Whether this effect is applied. `false` keeps it in the"
            )
            lines.append(
                "  /// list, with its settings, without inserting it in the chain."
            )
            lines.append("  @override")
        elif name == "params":
            lines.append(
                "  /// Raw values for parameters whose names start with a digit,"
            )
            lines.append("  /// keyed by their original ffmpeg option name.")
        else:
            d = _field_desc.get(name)
            lines.append(f"  /// {d}" if d else f"  /// The `{name}` parameter.")
        # `name` is the Dart-cased param name; find the matching
        # ffmpeg-side name (one of `params.keys()` after _param_dart_name).
        if name in _dep_params or any(
            _param_dart_name(pn) == name and params[pn].get("deprecated")
            for pn in params
        ):
            lines.append(
                "  @Deprecated('marked AV_OPT_FLAG_DEPRECATED in libavfilter')"
            )
        if any(
            _param_dart_name(pn) == name and p.get("video_output")
            for pn, p in params.items()
        ):
            lines.append(f"  {_VIDEO_OUTPUT_DEPRECATED}")
        lines.append(f"  final {ftype} {name};")
    return lines


def _emit_ctor(cls: str, fields: list[_Field], params: dict) -> list[str]:
    """The const constructor. Collection defaults (Set<>{} / Map<,>{})
    must be const-prefixed to be valid in a parameter default position."""
    lines: list[str] = []
    lines.append(f"  /// Creates an [{cls}] with the given parameter values.")
    lines.append("  ///")
    lines.append("  /// Each parameter defaults to its ffmpeg default.")
    lines.append(f"  const {cls}({{")
    video = {_param_dart_name(pn) for pn, p in params.items() if p.get("video_output")}
    for name, ftype, default_lit, nullable in fields:
        if name in video:
            lines.append(f"    {_VIDEO_OUTPUT_DEPRECATED}")
        if default_lit is _REQUIRED:
            # Mandatory ffmpeg option — no Dart default, must be supplied.
            lines.append(f"    required this.{name},")
        elif nullable:
            lines.append(f"    this.{name},")
        else:
            lit = default_lit
            if (
                lit
                and (ftype.startswith("Set<") or ftype.startswith("Map<"))
                and not lit.startswith("const ")
            ):
                lit = "const " + lit
            lines.append(f"    this.{name} = {lit},")
    lines.append("  });")
    return lines


def _emit_copy_with(cls: str, fields: list[_Field]) -> list[str]:
    """copyWith — sentinel for nullable fields, `??` for non-nullable."""
    lines: list[str] = []
    lines.append(
        f"  /// Returns a copy of this [{cls}] with the given fields replaced."
    )
    lines.append(f"  {cls} copyWith({{")
    for name, ftype, _, nullable in fields:
        if nullable:
            lines.append(f"    Object? {name} = unset,")
        else:
            lines.append(f"    {ftype}? {name},")
    lines.append(f"  }}) => {cls}(")
    for name, ftype, _, nullable in fields:
        if nullable:
            lines.append(
                f"    {name}: identical({name}, unset) "
                f"? this.{name} : {name} as {ftype},"
            )
        else:
            lines.append(f"    {name}: {name} ?? this.{name},")
    lines.append("  );")
    return lines


def _emit_equality(cls: str, fields: list[_Field]) -> list[str]:
    """operator== and hashCode."""
    lines: list[str] = []
    lines.append("  @override")
    lines.append("  bool operator ==(Object other) =>")
    cmp_parts = [
        "      identical(this, other) ||",
        f"      (other is {cls}",
    ]
    for name, ftype, _, _ in fields:
        if ftype.startswith("Set<"):
            cmp_parts.append(f"          && _setEq({name}, other.{name})")
        elif ftype.startswith("Map<"):
            cmp_parts.append(f"          && _mapEq({name}, other.{name})")
        else:
            cmp_parts.append(f"          && other.{name} == {name}")
    cmp_parts[-1] = cmp_parts[-1] + ");"
    lines.extend(cmp_parts)
    lines.append("")
    # hashCode — collection fields contribute their content via
    # hashAllUnordered (Set: members; Map: entry-pair hashes), so two
    # equal collections always hash the same regardless of insertion
    # order. The contract holds: == compares contents semantically, and
    # hashCode mirrors that without falling back to length-as-proxy.
    hash_args = []
    for name, ftype, _, _ in fields:
        if ftype.startswith("Set<"):
            hash_args.append(f"Object.hashAllUnordered({name})")
        elif ftype.startswith("Map<"):
            hash_args.append(
                f"Object.hashAllUnordered({name}.entries.map("
                f"(e) => Object.hash(e.key, e.value)))"
            )
        else:
            hash_args.append(name)
    lines.append("  @override")
    if len(hash_args) == 1:
        # Object.hash requires ≥2 positional args. Single-field classes
        # fall back to the field's own hashCode.
        lines.append(f"  int get hashCode => {hash_args[0]}.hashCode;")
    elif len(hash_args) <= 20:
        lines.append(f"  int get hashCode => Object.hash({', '.join(hash_args)});")
    else:
        lines.append(
            f"  int get hashCode => Object.hashAll([{', '.join(hash_args)}]);"
        )
    return lines


def _emit_bound_asserts(filter_name: str, params: dict) -> list[str]:
    """Range asserts (debug-only). Always emitted on numeric params
    with a parsable default — enums and flags are already type-safe.

    ffmpeg's own AVOption table is occasionally internally
    inconsistent (the canonical case: `acrusher.dc` declares
    default=1 with min=4). For those known cases, the bound is
    explicitly elided via [_INTERNALLY_INCONSISTENT_DEFAULTS]. ANY
    other default-outside-[min,max] pairing prints a WARNING during
    codegen — that's almost always a parser bug masquerading as an
    ffmpeg quirk (drmeter.length got past for months because the
    parser misread `.01` as a designated initialiser, leaving
    min=10 and the assert silently elided)."""
    lines: list[str] = []
    for pname, p in params.items():
        if p["type"] not in ("double", "int") or p.get("default") is None:
            continue
        dart_name = _param_dart_name(pname)
        try:
            df = float(p["default"])
        except (ValueError, TypeError):
            df = None
        skip_lo = (filter_name, pname) in _INTERNALLY_INCONSISTENT_DEFAULTS
        skip_hi = skip_lo
        if p.get("min") is not None:
            try:
                pm = float(p["min"])
            except (ValueError, TypeError):
                pm = None
            if df is not None and pm is not None and df < pm and not skip_lo:
                print(
                    f"WARNING: {filter_name}.{pname} default {df} < min {pm} "
                    "— add to _INTERNALLY_INCONSISTENT_DEFAULTS or fix the "
                    "parser",
                    file=sys.stderr,
                )
            if not skip_lo:
                # Reference the public `<name>Min` const so the message
                # and the bound stay aligned across regeneration runs.
                lines.append(
                    f"    assert({dart_name} >= {dart_name}Min,"
                    f" '{filter_name}.{pname} must be >= {p['min']}');"
                )
        if p.get("max") is not None:
            try:
                pM = float(p["max"])
            except (ValueError, TypeError):
                pM = None
            if df is not None and pM is not None and df > pM and not skip_hi:
                print(
                    f"WARNING: {filter_name}.{pname} default {df} > max {pM} "
                    "— add to _INTERNALLY_INCONSISTENT_DEFAULTS or fix the "
                    "parser",
                    file=sys.stderr,
                )
            if not skip_hi:
                lines.append(
                    f"    assert({dart_name} <= {dart_name}Max,"
                    f" '{filter_name}.{pname} must be <= {p['max']}');"
                )
    return lines


def _emit_wire_parts(params: dict, invalid: dict, map_value_type: str) -> list[str]:
    """The body of toFilterString after the asserts: one `parts.add` per
    option, written only when it differs from its default."""
    lines: list[str] = []
    lines.append("    final parts = <String>[];")
    for pname, p in params.items():
        if p.get("video_output"):
            continue
        ptype = p["type"]
        enum_id = p.get("enum_id")
        dart_name = _param_dart_name(pname)
        if p.get("required"):
            # Mandatory option — non-nullable, no default to omit, so emit
            # unconditionally. (All five curated required params are string
            # type, but format generically for safety.)
            fmt = _format_value_expr(pname, ptype, nullable=False)
            lines.append(f"    parts.add('{pname}=' + {fmt});")
            continue
        if ptype == "flags":
            # Empty flag set is the natural "default" — only emit when
            # the consumer actually populated the set.
            lines.append(
                f"    if ({dart_name}.isNotEmpty) "
                f"parts.add('{pname}=' + {dart_name}.map((e) => e.{_WIRE.value_getter}).join('+'));"
            )
            continue
        if ptype == "enum":
            # Reuse the single resolver — defaults can be int OR symbol,
            # and symbol-based defaults are common in af_biquads.c via
            # WIDTH_TYPE_OPTION(QFACTOR) / TRANSFORM_OPTION(DI) / etc.
            member = _resolve_enum_default(enum_id, p.get("default"))
            if member is not None:
                lines.append(
                    f"    if ({dart_name} != {enum_id}.{member}) "
                    f"parts.add('{pname}=' + {dart_name}.{_WIRE.value_getter});"
                )
            else:
                lines.append(
                    f"    if ({dart_name} != null) "
                    f"parts.add('{pname}=' + {dart_name}!.{_WIRE.value_getter});"
                )
            continue
        # Numeric / bool / string / duration.
        formatted = _format_value_expr(pname, ptype, nullable=p.get("default") is None)
        if p.get("default") is not None:
            default_lit = _dart_default_literal(ptype, p["default"])
            lines.append(
                f"    if ({dart_name} != {default_lit}) "
                f"parts.add('{pname}=' + {formatted});"
            )
        else:
            lines.append(
                f"    if ({dart_name} != null) "
                f"parts.add('{pname}=' + {formatted});"
            )
    if invalid:
        if map_value_type == "double":
            lines.append(
                "    params.forEach("
                "(k, v) => parts.add(_wireKey(k) + '=' + _wireDouble(v)));"
            )
        else:
            lines.append(
                "    params.forEach("
                "(k, v) => parts.add(_wireKey(k) + '=' + v.toString()));"
            )
    return lines


def _emit_settings_class(filter_name: str, fdata: dict) -> str:
    """One `final class` per filter. Hand-rolled fields, const constructor,
    copyWith with sentinel-based null semantics for nullable params,
    operator==, hashCode, toString, and toFilterString. No `@freezed`,
    no generated mixin — the Python codegen IS the generator. Drops
    ~50000 lines of `*.freezed.dart` for the 144 filters while keeping
    the public API identical (same constructor shape, same copyWith,
    same value-equality semantics)."""
    cls = _settings_class_name(filter_name)
    # AVOption flag AV_OPT_FLAG_READONLY (and typically EXPORT) marks
    # an option as a filter OUTPUT, not an input — ebur128 publishes
    # its integrated-loudness / range / peak measurements that way.
    # FFmpeg rejects attempts to set them at chain build, so we
    # exclude them from the Settings surface entirely. Consumers
    # read these via `af-metadata/<label>` at runtime, not as
    # constructor args.
    params: dict = effect_params(fdata)
    # Flag the mandatory params (ffmpeg init/config fails if unset) so the
    # field loop below emits them as `required` ctor args and toFilterString
    # always writes them. Must run before `_ctor_field_spec` is consulted.
    req = required_for(filter_name)
    for pname, p in params.items():
        p["required"] = pname in req
        p["video_output"] = (filter_name, pname) in VIDEO_OUTPUT_OPTIONS
    invalid: dict = {
        n: p
        for n, p in fdata.get("params_invalid", {}).items()
        if not p.get("readonly")
    }
    map_value_type = _map_value_type(invalid)
    fields = _settings_fields(filter_name, params, invalid, map_value_type)

    lines = _emit_class_doc(
        filter_name, fdata.get("description") or "", params, invalid
    )
    lines.append(f"final class {cls} extends {_NAMING.bundle_name[:-1]} {{")
    # Public bound + default constants — let UI builders read engine
    # constraints (`Settings.fooMin`, `Settings.fooMax`,
    # `Settings.fooDefault`) without parsing source. See
    # [_emit_param_constants] for what's emitted.
    const_lines = _emit_param_constants(params)
    if const_lines:
        lines.extend(const_lines)
        lines.append("")
    lines.extend(_emit_fields(fields, params))
    lines.append("")
    lines.extend(_emit_ctor(cls, fields, params))
    lines.append("")
    lines.append("  @override")
    lines.append(f"  String get filterName => '{filter_name}';")
    lines.append("")
    lines.append("  @override")
    lines.append(
        f"  {_NAMING.enum_name} get filter => "
        f"{_NAMING.enum_name}.{_bundle_field_name(filter_name)};"
    )
    lines.append("")
    lines.extend(_emit_copy_with(cls, fields))
    lines.append("")
    lines.extend(_emit_equality(cls, fields))
    lines.append("")
    # toString
    field_names = [name for name, _, _, _ in fields]
    lines.append("  @override")
    body_parts = ", ".join([f"{n}: ${n}" for n in field_names])
    lines.append(f"  String toString() => '{cls}({body_parts})';")
    lines.append("")
    # toFilterString
    lines.append(f"  /// Returns the {_NAMING.noun} chain entry for this effect.")
    lines.append("  /// Only non-default parameters are emitted.")
    lines.append("  @override")
    lines.append("  String toFilterString() {")
    if not params and not invalid:
        lines.append(f"    return '{_WIRE.label_prefix}{filter_name}';")
        lines.append("  }")
        lines.append("}")
        return "\n".join(lines)
    lines.extend(_emit_bound_asserts(filter_name, params))
    lines.extend(_emit_wire_parts(params, invalid, map_value_type))
    lines.append(
        f"    return parts.isEmpty ? '{_WIRE.label_prefix}{filter_name}' : "
        f"'{_WIRE.label_prefix}{filter_name}=' + parts.join(':');"
    )
    lines.append("  }")
    if _EMIT_DIFF and fdata.get("supports_commands"):
        lines.extend(_emit_runtime_diff(filter_name, cls, params, invalid))
    lines.append("}")
    return "\n".join(lines)


def _emit_runtime_diff(filter_name, cls, params, invalid):
    """`_runtimeDiff(prev)` for a filter whose source defines
    `.process_command`: `(option, wire value)` pairs for every changed
    runtime-tunable AVOption, or null when any change needs a rebuild.
    String values are emitted RAW (no `[...]` wrap) — that escape is for
    mpv's `af` list parser; `af-command` hands the argument verbatim to
    avfilter_process_command."""
    out = [""]
    out.append("  /// Runtime-tunable option diff against [prev]: the `(option,")
    out.append(
        f"  /// wire value)` pairs the live graph can apply via "
        f"`{_NAMING.wire_word}-command`,"
    )
    out.append("  /// or `null` when a changed option requires a chain rebuild.")
    out.append("  @override")
    out.append(f"  List<(String, String)>? _runtimeDiff(covariant {cls} prev) {{")
    out.append("    final out = <(String, String)>[];")
    for pname, p in params.items():
        if p.get("video_output"):
            continue
        ptype = p["type"]
        dn = _param_dart_name(pname)
        nullable = p.get("default") is None and not p.get("required")
        changed = (
            f"!_setEq({dn}, prev.{dn})"
            if ptype == "flags"
            else f"{dn} != prev.{dn}"
        )
        if not p.get("runtime"):
            out.append(f"    if ({changed}) return null;")
            continue
        if ptype == "flags":
            out.append(f"    if ({changed}) {{")
            out.append(f"      if ({dn}.isEmpty) return null;")
            out.append(
                f"      out.add(('{pname}', "
                f"{dn}.map((e) => e.{_WIRE.value_getter}).join('+')));"
            )
            out.append("    }")
            continue
        if ptype in ("string", "chlayout"):
            fmt = dn + ("!" if nullable else "")
        else:
            fmt = _format_value_expr(pname, ptype, nullable=nullable)
        out.append(f"    if ({changed}) {{")
        if nullable:
            out.append(f"      if ({dn} == null) return null;")
        out.append(f"      out.add(('{pname}', {fmt}));")
        out.append("    }")
    if invalid:
        out.append("    if (!_mapEq(params, prev.params)) return null;")
    out.append("    return out;")
    out.append("  }")
    return out


def _emit_param_keys(filters: dict, sorted_names: list[str]) -> str:
    """`audioEffectParamKeys(effect)`: the raw `params` keys of a stage,
    for the check the chain passes before the state changes. The filters
    with a `params` map are the ones with options named from a digit.
    Empty when no filter has one."""
    with_map = [
        _settings_class_name(fname)
        for fname in sorted_names
        if any(
            not p.get("readonly")
            for p in filters[fname].get("params_invalid", {}).values()
        )
    ]
    if not with_map:
        return ""
    base = _NAMING.bundle_name[:-1]
    arms = "".join(
        f"    {cls}(:final params) => params.keys,\n" for cls in with_map
    )
    return (
        "\n"
        "/// The keys of the raw `params` of [effect] that are no option name,\n"
        "/// none for a stage without `params`. They are checked before the\n"
        "/// chain is built, so a refused key never reaches the state.\n"
        "@internal\n"
        f"Iterable<String> {_camel(base)}BadParamKeys({base} effect) {{\n"
        "  final keys = switch (effect) {\n"
        f"{arms}"
        "    _ => const <String>[],\n"
        "  };\n"
        "  return keys.where((k) => !_paramKey.hasMatch(k));\n"
        "}\n"
    )


def _bundle_default_ctor(filter_name: str) -> str:
    """Const default-constructor expression for a filter's bundle field.

    Most filters use the zero-arg `<Cls>()` (every param defaulted,
    `enabled: false`). Filters with REQUIRED params have no zero-arg
    constructor, so we supply a const placeholder for each required arg.
    The default instance is always `enabled: false`, so it never enters
    the chain — these placeholders are inert wire-wise; SAMPLE_VALUES are
    reused where present (arnndn has none, so a literal placeholder is
    used for `model`)."""
    cls = _settings_class_name(filter_name)
    req = REQUIRED_PARAMS.get(filter_name)
    if not req:
        return f"{cls}()"
    samples = SAMPLE_VALUES.get(filter_name, {})
    args = []
    for pname in req:
        # All five curated required params are string type; the bundle
        # default is never enabled, so any const String satisfies the
        # `required` arg. Prefer the runtime SAMPLE_VALUES when available.
        val = samples.get(pname, "")
        args.append(f"{_param_dart_name(pname)}: '{val}'")
    return f"{cls}({', '.join(args)})"






def _emit_chain() -> str:
    """The chain model: the sealed [AudioEffect] base every generated
    `XxxEffect` extends, [RawAudioEffect] for hand-written lavfi entries,
    and the internal functions that turn an ordered effect list into the
    `af` chain and diff two lists into live `af-command` updates.

    Labels are per instance, `aek_<filter>_<n>` with n the occurrence of
    that filter in the list (disabled entries count too), so a filter keeps
    its label, its af-metadata and its tap when the user toggles or
    reorders the others."""
    base = _NAMING.bundle_name[:-1]  # AudioEffect
    cmd = _NAMING.command_type
    pfx = _NAMING.chain_label_prefix
    w = _NAMING.wire_word
    n = _NAMING.noun
    return f"""
/// One stage of the {n} effects chain: an entry of the ordered list given
/// to `Player.{_NAMING.setter}`. Stages run in list order, and the same
/// filter may appear more than once.
///
/// Every typed `XxxEffect` extends it; [Raw{base}] carries a lavfi
/// entry written by hand.
///
/// {{@category Effects}}
sealed class {base} {{
  const {base}();

  /// Whether this stage is applied. `false` keeps it in the list, with
  /// its settings, without inserting it in the chain.
  bool get enabled;

  /// The lavfi filter this stage runs, e.g. `equalizer`.
  String get filterName;

  /// The filter this stage runs, as a typed identifier (`null` for a
  /// [Raw{base}]).
  {_NAMING.enum_name}? get filter;

  /// The chain entry for this stage.
  String toFilterString();

  /// Runtime-tunable option diff against [prev], the same filter one
  /// step earlier: the `(option, wire value)` pairs the live graph can
  /// apply via `{w}-command`, or `null` when the change needs a rebuild.
  List<(String, String)>? _runtimeDiff(covariant {base} prev) =>
      this == prev ? const [] : null;

  /// The live commands for a change from [prev]: `(filter, option, wire
  /// value)` triples, the filter being the one inside the stage that
  /// takes the command (a stage written by hand runs a graph of several),
  /// or `null` when the change needs a rebuild.
  List<(String, String, String)>? _runtimeCommands(covariant {base} prev) {{
    final d = _runtimeDiff(prev);
    return d == null ? null : [for (final (o, v) in d) (filterName, o, v)];
  }}

  /// The steps of a ramp from [prev] to this: lists of `(filter, option,
  /// wire value)` triples sent [{n}EffectsRampStep] apart, before the
  /// commands of [_runtimeCommands], which end the ramp. Empty for a
  /// change applied at once, the default.
  List<List<(String, String, String)>> _rampCommands(
    covariant {base} prev,
  ) => const [];
}}

/// A chain stage written as a raw lavfi entry, for filters or option
/// forms the typed effects do not cover, e.g.
/// `Raw{base}('lavfi-aeval=val(0)*0.5|val(1)*0.5')`.
///
/// It is inserted as is, without a chain label, so it is never updated
/// live: a change to it rebuilds the chain.
///
/// {{@category Effects}}
final class Raw{base} extends {base} {{
  /// Creates a raw chain stage from [entry].
  const Raw{base}(this.entry, {{this.enabled = true}});

  /// The lavfi entry, inserted verbatim.
  final String entry;

  @override
  final bool enabled;

  @override
  String get filterName {{
    final start = entry.startsWith('lavfi-') ? 'lavfi-'.length : 0;
    final end = entry.indexOf('=', start);
    return entry.substring(start, end < 0 ? entry.length : end);
  }}

  @override
  {_NAMING.enum_name}? get filter => null;

  @override
  String toFilterString() => entry;

  /// Returns a copy with the given fields replaced.
  Raw{base} copyWith({{String? entry, bool? enabled}}) =>
      Raw{base}(entry ?? this.entry, enabled: enabled ?? this.enabled);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is Raw{base} && other.entry == entry && other.enabled == enabled);

  @override
  int get hashCode => Object.hash(entry, enabled);

  @override
  String toString() => 'Raw{base}($entry, enabled: $enabled)';
}}

/// One incremental `{w}-command` update produced by [{n}EffectsDiff]:
/// applies [option] = [value] to the live chain stage labelled [label]
/// (an instance of the ffmpeg filter [filterName]).
typedef {cmd} = ({{String label, String option, String value, String filterName}});

/// The chain label of the [instance]th [filterName] stage in a list
/// (0 for the first), e.g. `{pfx}_equalizer_1`.
@internal
String {n}EffectLabel(String filterName, int instance) =>
    '{pfx}_${{filterName}}_$instance';

/// The chain labels of [effects], in order; `null` for raw stages,
/// which carry none.
@internal
List<String?> {n}EffectLabels(List<{base}> effects) {{
  final seen = <String, int>{{}};
  return [
    for (final e in effects)
      if (e is Raw{base})
        null
      else
        {n}EffectLabel(
          e.filterName,
          seen.update(e.filterName, (i) => i + 1, ifAbsent: () => 0),
        ),
  ];
}}

/// The `{w}` chain for [effects]: every enabled stage in list order,
/// typed stages under their [{n}EffectLabels]. A blank raw stage is
/// skipped, since an empty chain entry is a syntax error for mpv.
@internal
String {n}EffectsChain(List<{base}> effects) {{
  final labels = {n}EffectLabels(effects);
  return [
    for (var i = 0; i < effects.length; i++)
      if (effects[i].enabled &&
          effects[i].toFilterString().trim().isNotEmpty)
        labels[i] == null
            ? effects[i].toFilterString()
            : '@${{labels[i]}}:${{effects[i].toFilterString()}}',
  ].join(',');
}}

/// The incremental `{w}-command` updates that turn the live chain built
/// from [prev] into the one for [next], or `null` when only a rebuild
/// can: a stage was added, removed, reordered, enabled or disabled, a
/// non-runtime-tunable option changed, or the filter takes no live
/// commands. Empty when the two lists build the same chain.
@internal
List<{cmd}>? {n}EffectsDiff(List<{base}> prev, List<{base}> next) {{
  if (prev.length != next.length) return null;
  final labels = {n}EffectLabels(next);
  final out = <{cmd}>[];
  for (var i = 0; i < next.length; i++) {{
    final a = prev[i];
    final b = next[i];
    if (identical(a, b)) continue;
    if (a.runtimeType != b.runtimeType || a.enabled != b.enabled) return null;
    if (b is Raw{base}) {{
      if (a != b) return null;
      continue;
    }}
    if (!b.enabled) continue;
    final d = b._runtimeCommands(a);
    if (d == null) return null;
    for (final (filter, option, value) in d) {{
      out.add((
        label: labels[i]!,
        option: option,
        value: value,
        filterName: filter,
      ));
    }}
  }}
  return out;
}}

/// The interval between two steps of a ramp of [{n}EffectsRamp].
@internal
const Duration {n}EffectsRampStep = Duration(milliseconds: 10);

/// The ramps from [prev] to [next], for two lists [{n}EffectsDiff] turns
/// into live commands: step k holds the k-th step of every stage that
/// ramps, and the commands of the diff come after the last step. Empty
/// when no stage ramps.
@internal
List<List<{cmd}>> {n}EffectsRamp(List<{base}> prev, List<{base}> next) {{
  if (prev.length != next.length) return const [];
  final labels = {n}EffectLabels(next);
  final steps = <List<{cmd}>>[];
  for (var i = 0; i < next.length; i++) {{
    final a = prev[i];
    final b = next[i];
    if (identical(a, b) || b is Raw{base} || !b.enabled) continue;
    if (a.runtimeType != b.runtimeType) continue;
    final ramp = b._rampCommands(a);
    for (var k = 0; k < ramp.length; k++) {{
      if (steps.length == k) steps.add([]);
      for (final (filter, option, value) in ramp[k]) {{
        steps[k].add((
          label: labels[i]!,
          option: option,
          value: value,
          filterName: filter,
        ));
      }}
    }}
  }}
  return steps;
}}
"""


# Populated by main(); read by _emit_settings_class for enum default
# resolution (we need the int → member-name mapping when the C source
# declares e.g. `{.i64=0}` as the default of an `enum` param).
_ENUM_LOOKUP: dict[str, list[dict]] = {}


def _emit_extensions(src_path: Path) -> str:
    """Re-emit the hand-maintained typed string-/map-DSL helpers with
    the AUTO-GENERATED banner. The decoder logic lives in the shared
    `static/` dir (or a consumer-specific override path) — never in
    the consumer repo. Drift against the generated `*Effect` classes
    is caught by `flutter analyze` after codegen."""
    src = src_path.read_text()
    # Drop the source file's own leading comment block; _COPYRIGHT (which
    # carries the AUTO-GENERATED line) replaces it.
    lines = src.splitlines(keepends=True)
    i = 0
    while i < len(lines) and (
        lines[i].lstrip().startswith("//") or lines[i].strip() == ""
    ):
        i += 1
    return _COPYRIGHT + "\n" + "".join(lines[i:])


def _emit_hand_part(src_path: Path) -> str:
    """An effect class written by hand, with a banner that names the file
    to edit: the copy under lib/src/generated is overwritten by the next
    codegen run."""
    banner = _COPYRIGHT.replace(
        "// AUTO-GENERATED: do not edit by hand.\n",
        "// AUTO-GENERATED copy. Written by hand in tool/codegen/"
        f"{src_path.parent.name}/{src_path.name}:\n"
        "// edit that file, then run tool/codegen/regen.sh.\n",
    )
    return banner + _emit_extensions(src_path)[len(_COPYRIGHT):]


def run(config: Config) -> int:
    """Read the schema produced by parse.run() and emit every Dart
    output configured in [config]. Returns 0 on success."""
    global _WIRE, _EMIT_LABELS, _EMIT_DIFF, _NAMING, _ENUMS_IMPORT
    _WIRE = config.wire
    _EMIT_LABELS = config.features.emit_af_labels
    _EMIT_DIFF = config.features.emit_diff_commands
    _NAMING = config.naming
    _ENUMS_IMPORT = config.output.enums.name

    schema = json.loads(config.output.schema.read_text())
    filters: dict = schema["filters"]
    sorted_names = sorted(filters.keys())
    # Build the global enum lookup before any class emission so per-filter
    # default resolution can map an int default → enum member name.
    _ENUM_LOOKUP.clear()
    for fname in sorted_names:
        for enum_id, members in filters[fname]["enums"].items():
            _ENUM_LOOKUP[enum_id] = members

    # File 1: enums (no Freezed, no part directive — pure Dart enums).
    # Includes the singular `AudioEffect` filter-id enum at the end so
    # the directory doesn't accumulate near-identical filenames
    # (`audio_effect.dart` vs `audio_effects.dart`).
    enum_pieces: list[str] = [_emit_enums_header()]
    seen_enums: set[str] = set()
    for fname in sorted_names:
        for enum_id, members in filters[fname]["enums"].items():
            if enum_id in seen_enums or not members:
                continue
            seen_enums.add(enum_id)
            option = next(
                (
                    pn
                    for pn, p in {
                        **filters[fname]["params"],
                        **filters[fname].get("params_invalid", {}),
                    }.items()
                    if p.get("enum_id") == enum_id
                ),
                None,
            )
            enum_pieces.append(_emit_enum(enum_id, members, fname, option))
    enum_pieces.append(_emit_audio_effect_enum(sorted_names))
    config.output.enums.parent.mkdir(parents=True, exist_ok=True)
    config.output.enums.write_text("\n".join(enum_pieces))

    # File 2: settings + AudioEffects bundle + AudioEffectsX.active
    # extension. Imports the enums file for typed enum / flags param
    # fields and for the singular `AudioEffect` enum used by the
    # extension. Each effect class goes in a part of its own, in the
    # directory named after the library (`audio_effects_settings/`).
    settings = config.output.settings
    part_dir = settings.with_suffix("")
    parts = {
        fname: part_dir / f"{fname}.part.dart" for fname in sorted_names
    }
    class_bodies = {
        fname: _emit_settings_class(fname, filters[fname])
        for fname in sorted_names
    }
    chain = _emit_chain()
    param_keys = _emit_param_keys(filters, sorted_names)
    # The Set/Map equality helpers and the duration formatter are emitted only
    # when a field uses them, so a flavor without them (video) doesn't trip
    # `unused_element`.
    _body = "\n".join([chain, *class_bodies.values(), param_keys])
    settings_pieces: list[str] = [
        _emit_settings_header(
            needs_set="_setEq(" in _body,
            needs_map="_mapEq(" in _body,
            needs_duration="_wireDuration(" in _body,
            parts=[
                f"{part_dir.name}/{p.name}"
                for p in [
                    *parts.values(),
                    *(part_dir / h.name for h in config.hand_parts),
                ]
            ],
            imports=config.hand_imports,
        ),
        chain,
        param_keys,
    ]
    settings.parent.mkdir(parents=True, exist_ok=True)
    settings.write_text("\n".join(settings_pieces))
    part_dir.mkdir(parents=True, exist_ok=True)
    # A filter that left the build leaves no part behind.
    hand = [part_dir / h.name for h in config.hand_parts]
    clash = set(hand) & set(parts.values())
    if clash:
        sys.exit(f"hand parts named like generated ones: {sorted(clash)}")
    for stale in part_dir.glob("*.part.dart"):
        if stale not in parts.values() and stale not in hand:
            stale.unlink()
    part_header = _emit_settings_part_header(f"../{settings.name}")
    for fname, path in parts.items():
        header = part_header
        if any(f == fname for f, _ in VIDEO_OUTPUT_OPTIONS):
            # The class reads its own deprecated field.
            header = header.replace(
                "\n\npart of",
                ", deprecated_member_use_from_same_package\n\npart of",
            )
        path.write_text(header + class_bodies[fname] + "\n")
    # The parts written by hand, with the generated banner: their own
    # `part of` stays, after the leading comment block it replaces.
    for src, path in zip(config.hand_parts, hand):
        path.write_text(_emit_hand_part(src))

    written: list[Path] = [
        config.output.enums, settings, *parts.values(), *hand,
    ]

    # File 2b (optional): typed string-/map-DSL extension helpers,
    # re-emitted verbatim from the codegen's static source so the
    # consumer repo carries no hand-written decoder logic.
    if config.features.emit_extensions:
        assert config.output.extensions is not None
        assert config.extensions_source is not None
        config.output.extensions.parent.mkdir(parents=True, exist_ok=True)
        config.output.extensions.write_text(
            _emit_extensions(config.extensions_source)
        )
        written.append(config.output.extensions)

    # File 3: test-side filter manifest. Contains only the lavfi filter
    # names — no enums, no settings, no link to the public API.
    config.output.test_filter_names.parent.mkdir(parents=True, exist_ok=True)
    config.output.test_filter_names.write_text(
        _emit_test_filter_names(sorted_names)
    )
    written.append(config.output.test_filter_names)

    try:
        subprocess.run(
            ["dart", "format", *(str(p) for p in written)],
            check=True,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
    except (FileNotFoundError, subprocess.CalledProcessError):
        print("WARN: `dart format` failed for the generated files", file=sys.stderr)

    # `dart format` does NOT add the trailing commas that
    # `require_trailing_commas` wants on the lines it splits, so a strict
    # consumer would flag the emitted code. Apply that single fix in place.
    # Scoped to the generated directories (which hold only generated files),
    # so no hand-written source is touched. No-op when the consumer doesn't
    # enable the lint.
    for gen_dir in sorted({str(p.parent) for p in written}):
        try:
            subprocess.run(
                [
                    "dart", "fix", "--apply",
                    "--code=require_trailing_commas", gen_dir,
                ],
                check=True,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
        except (FileNotFoundError, subprocess.CalledProcessError):
            print(f"WARN: `dart fix` failed for {gen_dir}", file=sys.stderr)
    for path, label in [
        (config.output.enums, f"{len(seen_enums)} enums"),
        (config.output.settings,
         f"the chain model + {len(sorted_names)} effect parts"),
        *(
            [(config.output.extensions, "typed string-/map-DSL helpers")]
            if config.features.emit_extensions else []
        ),
        (config.output.test_filter_names,
         f"{len(sorted_names)} filter names"),
    ]:
        try:
            rel = path.relative_to(config.consumer_root)
        except ValueError:
            rel = path
        print(f"Wrote {rel} ({label})", file=sys.stderr)
    return 0
