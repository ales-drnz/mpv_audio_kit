# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

"""The generator's output for five filters of the schema, against golden
files: a change to an emitter shows up here as a diff of the Dart it
writes, before the full regeneration.

The fixture (fixtures/schema.json) is a frozen piece of the schema the
parse stage writes: acompressor (enums, doubles, live options), aeval
(a required option), afade (durations and ints), compand (a `params`
map with digit-prefix options) and ebur128 (flags). The output is
compared before `dart format`, so the goldens hold the generator's
own text and do not depend on the Dart SDK.

Run from tool/codegen:

    python3 -m unittest discover -s tests -t .

After an intended change of the output, rewrite the goldens with
UPDATE_GOLDEN=1 and review their diff.
"""
from __future__ import annotations

import dataclasses
import json
import os
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from lavfi_codegen import generate, generate_studio_catalog, generate_tests, parse
from lavfi_codegen.config import SHARED_ROOT, load_config

HERE = Path(__file__).resolve().parent
GOLDEN = HERE / "golden"
FIXTURE = HERE / "fixtures" / "schema.json"


def _config(out: Path):
    """The package's config, with every output in [out], the fixture as
    the schema, and no copy of the hand-written extensions."""
    config = load_config(SHARED_ROOT / "mpv_audio_kit.toml")
    paths = {
        f.name: out / getattr(config.output, f.name).name
        for f in dataclasses.fields(config.output)
        if getattr(config.output, f.name) is not None
    }
    paths["schema"] = FIXTURE
    paths["extensions"] = None
    return dataclasses.replace(
        config,
        output=dataclasses.replace(config.output, **paths),
        features=dataclasses.replace(config.features, emit_extensions=False),
        hand_parts=(),
        hand_imports=(),
    )


def _run_quietly(config) -> int:
    with mock.patch("subprocess.run"), mock.patch(
        "sys.stderr", new=open(os.devnull, "w")
    ) as devnull:
        try:
            return generate.run(config)
        finally:
            devnull.close()


class GeneratorOutputTest(unittest.TestCase):
    maxDiff = None

    def test_output_matches_the_goldens(self):
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp)
            config = _config(out)
            # No dart format or dart fix: the goldens are the raw output.
            with mock.patch("subprocess.run"), mock.patch(
                "sys.stderr", new=open(os.devnull, "w")
            ) as devnull:
                try:
                    self.assertEqual(generate.run(config), 0)
                    self.assertEqual(generate_tests.run(config), 0)
                finally:
                    devnull.close()
            written = sorted(
                (p for p in out.rglob("*") if p.is_file()),
                key=lambda p: str(p.relative_to(out)),
            )
            self.assertTrue(written)
            if os.environ.get("UPDATE_GOLDEN"):
                for p in GOLDEN.rglob("*.golden"):
                    p.unlink()
                for p in written:
                    g = GOLDEN / (str(p.relative_to(out)) + ".golden")
                    g.parent.mkdir(parents=True, exist_ok=True)
                    g.write_text(p.read_text())
            goldens = sorted(
                str(p.relative_to(GOLDEN)).removesuffix(".golden")
                for p in GOLDEN.rglob("*.golden")
            )
            self.assertEqual(
                [str(p.relative_to(out)) for p in written], goldens,
                "the generator writes other files than the goldens",
            )
            for p in written:
                rel = str(p.relative_to(out))
                with self.subTest(file=rel):
                    expected = (GOLDEN / (rel + ".golden")).read_text()
                    self.assertEqual(
                        p.read_text(), expected,
                        f"{rel} differs from its golden"
                        " (UPDATE_GOLDEN=1 rewrites it)",
                    )


class HandPartsTest(unittest.TestCase):
    """The effect classes written by hand ([hand_parts]) join the settings
    library, whose sealed base they extend, as parts of it."""

    def _hand_config(self, out: Path, name: str = "convolution_effect.part.dart"):
        src = out / "static" / name
        src.parent.mkdir()
        src.write_text(
            "// The leading comment the banner replaces.\n"
            "\n"
            "part of '../audio_effects_settings.dart';\n"
            "\n"
            "final class ConvolutionEffect {}\n"
        )
        return dataclasses.replace(
            _config(out / "gen"),
            hand_parts=(src,),
            hand_imports=("dart:math as math", "../effects/impulse_response.dart"),
        )

    def test_a_hand_part_is_a_part_of_the_settings_library(self):
        with tempfile.TemporaryDirectory() as tmp:
            config = self._hand_config(Path(tmp))
            self.assertEqual(_run_quietly(config), 0)
            settings = config.output.settings.read_text()
            self.assertIn(
                "part 'audio_effects_settings/convolution_effect.part.dart';",
                settings,
            )
            self.assertIn("import '../effects/impulse_response.dart';", settings)
            # A dart: import joins dart:convert, ahead of the packages.
            self.assertLess(
                settings.index("import 'dart:math' as math;"),
                settings.index("import 'package:meta/meta.dart';"),
            )
            part = (
                config.output.settings.with_suffix("")
                / "convolution_effect.part.dart"
            ).read_text()
            self.assertIn("AUTO-GENERATED", part)
            # The banner names the file to edit, not "do not edit".
            self.assertIn(
                "Written by hand in tool/codegen/static/"
                "convolution_effect.part.dart",
                part,
            )
            self.assertNotIn("do not edit by hand", part)
            self.assertNotIn("The leading comment", part)
            self.assertIn("part of '../audio_effects_settings.dart';", part)
            self.assertIn("final class ConvolutionEffect {}", part)

    def test_a_second_run_keeps_the_hand_part(self):
        with tempfile.TemporaryDirectory() as tmp:
            config = self._hand_config(Path(tmp))
            self.assertEqual(_run_quietly(config), 0)
            self.assertEqual(_run_quietly(config), 0)
            self.assertTrue(
                (
                    config.output.settings.with_suffix("")
                    / "convolution_effect.part.dart"
                ).is_file()
            )

    def test_a_hand_part_named_like_a_generated_one_is_refused(self):
        with tempfile.TemporaryDirectory() as tmp:
            config = self._hand_config(Path(tmp), "afade.part.dart")
            with self.assertRaises(SystemExit):
                _run_quietly(config)


class EnumMemberNameTest(unittest.TestCase):
    def test_ffmpeg_names_become_dart_identifiers(self):
        cases = {
            "peak": "peak",
            "50fm": "n50fm",
            "true": "true_",
            "lr>l+r": "lrToLPlusR",
            "lr>l-r": "lrToLMinusR",
            "": "valueUnknown",
        }
        for ffmpeg, dart in cases.items():
            with self.subTest(ffmpeg=ffmpeg):
                self.assertEqual(generate._enum_member_dart_name(ffmpeg), dart)


class StudioCatalogTest(unittest.TestCase):
    def test_an_option_that_asks_for_a_video_output_is_not_a_control(self):
        flag = {"type": "bool", "default": "false"}
        config = load_config(SHARED_ROOT / "mpv_audio_kit.toml")
        with (
            mock.patch.object(generate_studio_catalog, "_WIRE", config.wire),
            mock.patch.object(
                generate_studio_catalog, "_ENUM", config.naming.enum_name
            ),
        ):
            for name, option in sorted(generate.VIDEO_OUTPUT_OPTIONS):
                with self.subTest(filter=name):
                    dart = generate_studio_catalog._filter_descriptor(
                        name,
                        {"params": {option: dict(flag), "other": dict(flag)}},
                        "utility",
                        False,
                        set(),
                    )
                    self.assertNotIn(f"BoolParam('{option}'", dart)
                    self.assertIn("BoolParam('other'", dart)


if __name__ == "__main__":
    unittest.main()


class OptionsTest(unittest.TestCase):
    """The options of ffmpeg_options.json become the schema, and what the
    codegen cannot turn into an effect stops it."""

    def _read(self, options, whitelist=("f",), version="1.0"):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "ffmpeg_options.json"
            path.write_text(json.dumps({
                "ffmpeg": "1.0",
                "filters": {"f": {"commands": True, "options": options}},
            }))
            return parse.read_options(path, set(whitelist), version)["filters"]["f"]

    def test_the_default_of_an_enum_is_its_value_not_its_place(self):
        # asoftclip: `hard` comes first and is -1, the default 0 is `tanh`.
        got = self._read([
            {"name": "type", "type": "INT", "unit": "t", "default": 0, "min": -1, "max": 7},
            {"name": "hard", "type": "CONST", "unit": "t", "value": -1},
            {"name": "tanh", "type": "CONST", "unit": "t", "value": 0},
        ])
        with mock.patch.dict(generate._ENUM_LOOKUP, got["enums"], clear=True):
            self.assertEqual(generate._resolve_enum_default("FT", "0"), "tanh")
            self.assertIsNone(generate._resolve_enum_default("FT", "9"))

    def test_the_names_of_one_field_are_one_param(self):
        row = {"type": "DOUBLE", "default": 0.1, "min": 1e-06, "max": 1}
        got = self._read([
            {"name": "f", **row}, {"name": "frequency", "alias_of": "f", **row}])
        self.assertEqual(list(got["params"]), ["frequency"])
        self.assertEqual(got["params"]["frequency"]["min"], "0.000001")

    def test_what_has_no_dart_form_stops_the_codegen(self):
        row = {"name": "x", "default": 0, "min": 0, "max": 1}
        for case in (
            {"options": [{**row, "type": "PIXEL_FMT"}]},
            {"options": [], "whitelist": ("f", "missing")},
            {"options": [], "version": "2.0"},
        ):
            with self.subTest(case=case), self.assertRaises(SystemExit):
                self._read(**case)
