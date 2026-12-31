#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# Writes ffmpeg_options.json: the options of every filter compiled into the
# pinned libmpv, asked to a libavfilter built from the same FFmpeg version
# (ffmpeg_options.c). regen.sh makes the typed effects from it. Run it when
# scripts/update_libmpv.sh changes the FFmpeg version or the filters of
# libmpv_manifest.json: regen.sh stops when the two do not agree.
#
#   tool/codegen/ffmpeg_options.sh           writes the file
#   tool/codegen/ffmpeg_options.sh --check   fails if it would change
#
# The patches of libmpv-scripts do not change any option, so FFmpeg is built
# as it is. Needs a C compiler, make, Python 3.11 or later and curl. About a
# minute at JOBS=2 (the default).
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT="$DIR/ffmpeg_options.json"
"$DIR/fetch_ffmpeg_src.sh"
manifest() { python3 -c "import json,sys; print($1)" "$DIR/libmpv_manifest.json"; }
VERSION="$(manifest "json.load(open(sys.argv[1]))['ffmpeg']")"
FILTERS="$(manifest "' '.join(json.load(open(sys.argv[1]))['audioFilters'])")"
SRC="$DIR/.ffmpeg-src/ffmpeg-$VERSION"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/ffmpeg_options.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
mkdir "$WORK/build"
(
  cd "$WORK/build"
  "$SRC/configure" --disable-everything --disable-autodetect --disable-programs \
    --disable-doc --disable-avdevice --disable-swscale --disable-network \
    --disable-asm --disable-debug --optflags=-O0 --enable-filter="${FILTERS// /,}" \
    > "$WORK/configure.log" 2>&1 || { tail -20 "$WORK/configure.log" >&2; exit 1; }
  make -j"${JOBS:-2}" > "$WORK/make.log" 2>&1 || { tail -20 "$WORK/make.log" >&2; exit 1; }
  # The libraries the build needs, as configure found them.
  libs="$(sed -n 's/^EXTRALIBS-[a-z]*=//p' ffbuild/config.mak | tr '\n' ' ')"
  # shellcheck disable=SC2086
  "${CC:-cc}" -w -I. -I"$SRC" -o "$WORK/options" "$DIR/ffmpeg_options.c" \
    libavfilter/libavfilter.a libavformat/libavformat.a libavcodec/libavcodec.a \
    libswresample/libswresample.a libavutil/libavutil.a $libs
)
# shellcheck disable=SC2086
"$WORK/options" $FILTERS > "$WORK/raw.json"

# One option to a line, so a change of FFmpeg reads as a diff. The struct
# offsets, which change with the platform, become the name of the first
# option that sets the same field.
python3 - "$VERSION" "$WORK/raw.json" "$WORK/new.json" <<'PY'
import json
import sys

version, raw, out = sys.argv[1:]
filters = json.load(open(raw))
lines = ['{', f'"ffmpeg": {json.dumps(version)},', '"filters": {']
for i, (name, f) in enumerate(sorted(filters.items())):
    first = {}
    rows = []
    for o in f['options']:
        field = o.pop('field')
        row = {'name': o.pop('name'), 'type': o.pop('type')}
        if row['type'] is None:
            sys.exit(f'{name}.{row["name"]}: a type ffmpeg_options.c does not know')
        if row['type'] == 'CONST':
            row.update(unit=o['unit'], value=o['default'])
        else:
            owner = first.setdefault(field, row['name'])
            if owner != row['name']:
                row['alias_of'] = owner
            for key in ('unit', 'default', 'sep'):
                if o.get(key) is not None:
                    row[key] = o[key]
            for key in ('default', 'min', 'max'):
                value = row.get(key, o[key])
                if key != 'default' or row['type'] in ('DOUBLE', 'FLOAT', 'RATIONAL'):
                    value = float(value)
                    value = int(value) if value.is_integer() and abs(value) < 2 ** 63 else value
                if value is not None:
                    row[key] = value
            row.update({k: True for k in ('runtime', 'deprecated', 'readonly', 'export') if o[k]})
        if o['help']:
            row['help'] = o['help']
        rows.append('  ' + json.dumps(row, ensure_ascii=False))
    lines.append(f'{json.dumps(name)}: {{"commands": {json.dumps(bool(f["commands"]))}, "options": [')
    if rows:
        lines.append(',\n'.join(rows))
    lines.append(']}' + (',' if i + 1 < len(filters) else ''))
lines += ['}', '}']
text = '\n'.join(lines) + '\n'
json.loads(text)
open(out, 'w').write(text)
PY

if [[ "${1:-}" == "--check" ]]; then
  diff -u "$OUT" "$WORK/new.json" || { echo "ffmpeg_options.json is not what FFmpeg $VERSION has: run $0" >&2; exit 1; }
  echo "ffmpeg_options.json agrees with FFmpeg $VERSION"
else
  mv "$WORK/new.json" "$OUT"
  echo "Wrote ${OUT#"$PWD"/}: FFmpeg $VERSION, $(wc -w <<< "$FILTERS" | tr -d ' ') filters"
fi
