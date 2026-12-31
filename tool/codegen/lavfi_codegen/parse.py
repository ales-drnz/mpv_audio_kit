"""Stage 1 of the lavfi codegen: the options of every audio filter in the
pinned libmpv and FFmpeg's `doc/filters.texi`, in a single `schema.json`.

Usage (from tool/codegen; tool/codegen/regen.sh does it):
    python3 -m lavfi_codegen --config mpv_audio_kit.toml parse

The options come from `ffmpeg_options.json`, which ffmpeg_options.sh writes
from a compiled libavfilter: names, types, defaults, ranges and enum values
are the ones FFmpeg runs with. The descriptions come from the FFmpeg tree
that fetch_ffmpeg_src.sh unpacks in `.ffmpeg-src/ffmpeg-<version>/`. A filter
without options, another FFmpeg version or a type with no Dart form stops
the codegen: nothing is left out in silence.

Output is `[output].schema` (`.build/<consumer>/schema.json`, a build
product git ignores).

Schema shape:
    {
      "ffmpeg_version": "9.0.3",
      "filters": {
        "<filter>": {
          "description": "...long text from filters.texi if available...",
          "supports_commands": <bool>,
          "params": {
            "<name>": {
              "type": "double|int|bool|string|duration|chlayout|enum|flags",
              "default": <literal-or-null>,
              "min": <num>,
              "max": <num>,
              "desc": "...short, the help of the option...",
              "desc_long": "...long from texi if available...",
              "enum_id": "<enum-name>"  // only for enum/flags
            },
            ...
          },
          "params_invalid": { "<digit-prefixed-name>": { ... } },
          "enums": {
            "<enum-name>": [
              {"name": "<member>", "value": <int>, "desc": "..."},
              ...
            ]
          }
        }
      }
    }

Naming: enum names are `<FilterPascal><UnitPascal>` so two filters that
both ship a `mode` unit (e.g. acompressor, aemphasis) keep distinct
types.
"""
from __future__ import annotations

import json
import re
import sys
from decimal import Decimal
from pathlib import Path

from .config import Config, resolve_whitelist
from .required_params import apply_effective_ranges, apply_not_live, apply_nullable

# The Dart form of each AVOption type. SAMPLE_FMT, IMAGE_SIZE and VIDEO_RATE
# are opaque strings on the wire (aformat, anequalizer.size, etc.).
OPTION_DART_TYPE = {
    "DOUBLE": "double",
    "FLOAT": "double",
    "INT": "int",
    "INT64": "int",
    "UINT": "int",
    "BOOL": "bool",
    "STRING": "string",
    "DURATION": "duration",
    "CHLAYOUT": "chlayout",
    "FLAGS": "flags",
    "SAMPLE_FMT": "string",
    "IMAGE_SIZE": "string",
    "VIDEO_RATE": "string",
}


# ── Options ────────────────────────────────────────────────────────────


def _to_pascal(snake: str) -> str:
    parts = re.split(r"[^A-Za-z0-9]+", snake)
    return "".join(p[:1].upper() + p[1:] for p in parts if p)


def _is_dart_invalid_param(name: str) -> bool:
    """True if the param name cannot legally be a Dart identifier and
    must be routed via Map<String, T>."""
    if not name:
        return True
    return bool(name[0].isdigit() or not re.match(r"^[A-Za-z_][A-Za-z0-9_]*$", name))


def _number(value) -> str:
    """The Dart literal of a default or a bound: no exponent where the
    digits read well, INT64_MAX as the integer it stands for."""
    if isinstance(value, float) and abs(value) == 2 ** 63:
        return str(2 ** 63 - 1) if value > 0 else str(-(2 ** 63))
    if isinstance(value, float) and 1e-6 <= abs(value) < 1e16:
        return format(Decimal(repr(value)), "f")
    return str(value)


def _preferred_name(names: list[str]) -> str:
    """The name kept of the ones that set one field (equalizer's `f` and
    `frequency`): the longest, and at equal length the lowercase one, as in
    effect_params (loudnorm's `measured_LRA` and `measured_lra`)."""
    return max(names, key=lambda n: (len(n), n == n.lower()))


def _param(fname: str, option: dict) -> dict:
    kind = option["type"]
    dart_type = OPTION_DART_TYPE.get(kind)
    if dart_type is None:
        sys.exit(f"{fname}.{option['name']}: no Dart form for the option type {kind}")
    unit = option.get("unit")
    default = option.get("default")
    # An option with named values is an enum; an array, whatever it holds, is
    # the string its values make when joined.
    if "sep" in option:
        dart_type = "string"
    elif unit is not None and kind in ("INT", "INT64", "UINT"):
        dart_type = "enum"
    # No default means that FFmpeg leaves the option out, and so does the
    # effect while its string is empty.
    if dart_type in ("string", "chlayout") and not isinstance(default, int):
        default = f'"{default or ""}"'
    else:
        default = _number(default)
    entry = {
        "type": dart_type,
        "default": default,
        "min": None if dart_type in ("string", "chlayout") else _number(option["min"]),
        "max": None if dart_type in ("string", "chlayout") else _number(option["max"]),
        "desc": option.get("help", ""),
        "desc_long": "",
    }
    if unit is not None and dart_type in ("enum", "flags"):
        entry["enum_id"] = f"{_to_pascal(fname)}{_to_pascal(unit)}"
    if "sep" in option:
        entry["is_array"] = True
        entry["array_sep"] = option["sep"]
        entry["av_type"] = f"AV_OPT_TYPE_{kind}"
    for flag in ("readonly", "runtime", "deprecated", "export"):
        if option.get(flag):
            entry[flag] = True
    return entry


def _filter(fname: str, data: dict) -> dict:
    options = [o for o in data["options"] if o["type"] != "CONST"]
    names: dict[str, list[str]] = {}
    for o in options:
        names.setdefault(o.get("alias_of", o["name"]), []).append(o["name"])
    by_name = {o["name"]: o for o in options}
    params: dict[str, dict] = {}
    params_invalid: dict[str, dict] = {}
    for group in names.values():
        name = _preferred_name(group)
        target = params_invalid if _is_dart_invalid_param(name) else params
        target[name] = _param(fname, by_name[name])
    enums: dict[str, list[dict]] = {}
    for o in data["options"]:
        enum_id = f"{_to_pascal(fname)}{_to_pascal(o.get('unit') or '')}"
        used = any(p.get("enum_id") == enum_id for p in params.values())
        if o["type"] == "CONST" and used:
            enums.setdefault(enum_id, []).append(
                {"name": o["name"], "value": o["value"], "desc": o.get("help", "")}
            )
    return {
        "description": "",
        "supports_commands": data["commands"],
        "params": params,
        "params_invalid": params_invalid,
        "enums": enums,
    }


def read_options(path: Path, whitelist: set[str], version: str) -> dict:
    """The schema of [whitelist], without the texi descriptions."""
    data = json.loads(path.read_text())
    if data["ffmpeg"] != version:
        sys.exit(f"{path.name} is of FFmpeg {data['ffmpeg']}, the manifest of "
                 f"{version}: run tool/codegen/ffmpeg_options.sh")
    missing = sorted(whitelist - set(data["filters"]))
    if missing:
        sys.exit(f"{path.name} lacks {', '.join(missing)}: "
                 "run tool/codegen/ffmpeg_options.sh")
    return {
        "ffmpeg_version": version,
        "filters": {n: _filter(n, data["filters"][n]) for n in sorted(whitelist)},
    }


# ── filters.texi parsing ───────────────────────────────────────────────


_TEXI_ITEM_RE = re.compile(
    r"^@item\s+(?P<name>\S[^\n]*)\n(?P<body>.*?)(?=^@item\s|\Z)",
    re.MULTILINE | re.DOTALL,
)


def _strip_texi_markup(text: str) -> str:
    """Best-effort plain-text rendering of a texi snippet. Strips the
    common markup commands without pulling in a real texinfo parser."""
    s = text
    # @code{X}, @file{X}, @var{X}, @dfn{X}, @emph{X}, @strong{X}, @t{X}
    s = re.sub(r"@(?:code|file|var|dfn|emph|strong|t|samp|option|command|key)\{([^}]*)\}", r"`\1`", s)
    # @ref{LABEL,, TEXT} → TEXT, @ref{LABEL} → LABEL
    s = re.sub(r"@ref\{([^,}]+)(?:,[^}]*)?\}", r"\1", s)
    # @url{URL,, TEXT} → TEXT  /  @url{URL} → URL
    s = re.sub(r"@url\{([^,}]+)(?:,[^}]*)?\}", r"\1", s)
    # Quoting / accent commands — drop the wrapper, keep the text.
    s = re.sub(r"@(?:i|b|sc|asis)\{([^}]*)\}", r"\1", s)
    # @itemize / @enumerate / @bullet style markers — strip the directives.
    s = re.sub(r"^@(?:itemize|enumerate)(?:\s+\S+)?\s*$", "", s, flags=re.MULTILINE)
    s = re.sub(r"^@end\s+(?:itemize|enumerate)\s*$", "", s, flags=re.MULTILINE)
    s = re.sub(r"^@item\s*", "- ", s, flags=re.MULTILINE)
    # Anything else that begins with @ on its own — strip the directive.
    s = re.sub(r"^@\w+(?:\s+[^\n]*)?$", "", s, flags=re.MULTILINE)
    # @{ → {, @} → }
    s = s.replace("@{", "{").replace("@}", "}")
    # Collapse runs of blank lines to a single blank line.
    s = re.sub(r"\n{3,}", "\n\n", s)
    return s.strip()


def parse_filters_texi(path: Path) -> dict[str, dict]:
    """Return {filter_name -> {description, params: {name -> desc_long}}}.
    The texi splits filter docs by `@section <name>`; some sections cover
    multiple filters via `@anchor` cross-refs (rare for audio), which we
    handle by also indexing on every `@anchor` we encounter inside a
    section body."""
    text = path.read_text(errors="replace")
    sections = re.split(r"(?m)^@section\s+([^\n]+)\n", text)
    # split() yields [pre, name1, body1, name2, body2, ...]
    out: dict[str, dict] = {}
    for i in range(1, len(sections), 2):
        raw_name = sections[i].strip()
        body = sections[i + 1] if i + 1 < len(sections) else ""
        # Multi-filter sections (e.g. "abuffer, abuffersink"): same body
        # applies to each named filter.
        names = [n.strip() for n in re.split(r"[,/]\s*", raw_name) if n.strip()]
        # Description: text up to the first `@table @option` that
        # documents the parameters.
        desc_match = re.split(r"(?m)^@table\s+@option\s*$", body, maxsplit=1)
        description = _strip_texi_markup(desc_match[0])
        # Params: walk every top-level `@table @option` in the body and
        # collect `@item NAME / body` entries. Nested option tables (used
        # for documenting enum CONST values inline) are stripped first
        # so they don't pollute the outer items.
        params: dict[str, str] = {}
        # A non-greedy match on `@table @option ... @end table` would
        # latch on to the FIRST `@end table` even when the outer table
        # contains nested ones. Use a manual depth counter instead.
        depth = 0
        outer_blocks: list[str] = []
        cursor = 0
        for m in re.finditer(r"@table\s+@option|@end\s+table", body):
            tok = m.group(0)
            if tok.startswith("@table"):
                if depth == 0:
                    cursor = m.end()
                depth += 1
            else:
                depth -= 1
                if depth == 0:
                    outer_blocks.append(body[cursor:m.start()])
        for table_body in outer_blocks:
            for m in _TEXI_ITEM_RE.finditer(table_body):
                pname = m.group("name").strip()
                # Some items list aliases on one line: `@item framelen, f`.
                # Split and apply the same description to each alias.
                aliases = [a.strip() for a in pname.split(",") if a.strip()]
                pbody = _strip_texi_markup(m.group("body"))
                for a in aliases:
                    if a not in params:
                        params[a] = pbody
        for n in names:
            out[n] = {"description": description, "params": params}
        # Anchors inside the section body let other filters share docs.
        for m in re.finditer(r"@anchor\{([^}]+)\}", body):
            label = m.group(1).strip()
            out.setdefault(label, {"description": description, "params": params})
    return out


def merge_texi_into_schema(schema: dict, texi: dict[str, dict]) -> None:
    for fname, fdata in schema["filters"].items():
        tinfo = texi.get(fname)
        if tinfo is None:
            continue
        if not fdata.get("description"):
            fdata["description"] = tinfo.get("description", "")
        long_descs = tinfo.get("params", {})
        for pname, pinfo in fdata["params"].items():
            if pname in long_descs:
                pinfo["desc_long"] = long_descs[pname]
        for pname, pinfo in fdata["params_invalid"].items():
            if pname in long_descs:
                pinfo["desc_long"] = long_descs[pname]


def run(config: Config) -> int:
    """Writes the schema JSON to config.output.schema. Returns 0."""
    whitelist = set(resolve_whitelist(config.whitelist_file, config.whitelist_var,
                                      config.whitelist_exclude))
    schema = read_options(config.options_file, whitelist, config.ffmpeg_version)
    texi_path = config.ffmpeg_source_dir / "doc/filters.texi"
    if not texi_path.is_file():
        sys.exit(f"{texi_path} not found: run tool/codegen/fetch_ffmpeg_src.sh")
    merge_texi_into_schema(schema, parse_filters_texi(texi_path))
    apply_effective_ranges(schema)
    apply_not_live(schema)
    apply_nullable(schema)
    out = config.output.schema
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(schema, indent=2, sort_keys=True) + "\n")
    print(f"FFmpeg {config.ffmpeg_version}: {len(whitelist)} filters, "
          f"wrote {out.name}", file=sys.stderr)
    return 0
