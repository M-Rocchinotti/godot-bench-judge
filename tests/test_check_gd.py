"""Tests for tests/check_gd.py.

Run with:  python -I -m unittest discover -s tests
(pytest finds them too: python -I -m pytest tests)
"""

from __future__ import annotations

import tempfile
import unittest
from pathlib import Path

import check_gd

REPO = Path(__file__).resolve().parent.parent


def messages(source: str) -> list[str]:
    return [issue.message for issue in check_gd.check_gdscript("t.gd", source)]


class CleanCode(unittest.TestCase):
    def test_valid_gdscript_has_no_issues(self) -> None:
        source = (
            "@tool\n"
            "extends Node\n"
            "## doc comment with (unbalanced bracket in a comment\n"
            "const NAMES := [\"a\", \"b(\"]\n"
            "var total: int = 0\n"
            "\n"
            "func add(values: Array) -> int:\n"
            "\tfor v in values:\n"
            "\t\tif v > 0:\n"
            "\t\t\ttotal += v\n"
            "\t\telif v == 0:\n"
            "\t\t\tpass\n"
            "\t\telse:\n"
            "\t\t\ttotal -= 1\n"
            "\tvar d := {\n"
            "\t\t\"k\": 1,\n"
            "\t}\n"
            "\treturn total + d.size()\n"
        )
        self.assertEqual(messages(source), [])

    def test_raw_string_backslash_does_not_escape(self) -> None:
        self.assertEqual(messages('var p: String = r"C:\\"\n'), [])

    def test_line_continuation(self) -> None:
        self.assertEqual(messages("var x: int = 1 + \\\n\t2\n"), [])

    def test_own_to_json_is_not_godot3(self) -> None:
        source = "func to_json() -> String:\n\treturn \"\"\n\nfunc save() -> void:\n\tprint(to_json())\n"
        self.assertEqual(messages(source), [])


class Brackets(unittest.TestCase):
    def test_unclosed_bracket(self) -> None:
        self.assertIn("'(' is never closed", messages("var x: int = max(1, 2\n"))

    def test_mismatched_bracket(self) -> None:
        self.assertTrue(any("closes" in m for m in messages("var x := [1, 2)\n")))

    def test_stray_closer(self) -> None:
        self.assertIn("')' without an opening bracket", messages("var x := 1)\n"))

    def test_unclosed_string(self) -> None:
        self.assertIn("unclosed string", messages('var s := "abc\n'))


class Indentation(unittest.TestCase):
    def test_spaces_in_tab_file(self) -> None:
        source = "func a() -> void:\n\tpass\n\nfunc b() -> void:\n    pass\n"
        self.assertIn("indentation uses spaces but the file uses tabs", messages(source))

    def test_mixed_tabs_and_spaces(self) -> None:
        self.assertIn("indentation mixes tabs and spaces", messages("func a() -> void:\n\t pass\n"))

    def test_block_without_body(self) -> None:
        self.assertIn("block has no indented body", messages("func a() -> void:\npass\n"))

    def test_block_at_end_without_body(self) -> None:
        self.assertIn("block has no indented body", messages("func a() -> void:\n"))

    def test_unexpected_indent(self) -> None:
        self.assertIn("unexpected indent", messages("var a := 1\n\tvar b := 2\n"))

    def test_first_statement_indented(self) -> None:
        self.assertIn("first statement is indented", messages("\tvar a := 1\n"))


class Statements(unittest.TestCase):
    def test_if_without_colon(self) -> None:
        self.assertIn("'if' statement without ':'", messages("func a() -> void:\n\tif true\n\t\tpass\n"))

    def test_walrus_outside_declaration(self) -> None:
        self.assertIn("':=' outside a var/const declaration", messages("func a() -> void:\n\tx := 1\n"))

    def test_walrus_null(self) -> None:
        self.assertIn("':= null' cannot infer a type; write the type", messages("var x := null\n"))

    def test_typed_null_is_fine(self) -> None:
        self.assertEqual(messages("var x: Node = null\n"), [])

    def test_duplicate_function(self) -> None:
        source = "func a() -> void:\n\tpass\n\nfunc a() -> void:\n\tpass\n"
        self.assertTrue(any("already declared" in m for m in messages(source)))


class Godot3(unittest.TestCase):
    CASES = {
        "yield(get_tree(), \"idle_frame\")\n": "yield",
        "onready var a = 1\n": "onready",
        "var f = File.new()\n": "File",
        "var a: PoolStringArray\n": "Pool",
        "var x = rand_range(0, 1)\n": "rand_range",
        "var j = to_json({})\n": "to_json",
        "var t = OS.get_ticks_msec()\n": "Time",
    }

    def test_godot3_leftovers(self) -> None:
        for source, word in self.CASES.items():
            with self.subTest(source=source):
                self.assertTrue(any(word in m for m in messages(source)), messages(source))

    def test_method_call_on_other_object_is_fine(self) -> None:
        self.assertEqual(messages("var s: String = route.to_json()\n"), [])


class Project(unittest.TestCase):
    def test_missing_preload_and_sub_resource(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "a.gd").write_text('const B = preload("res://missing.gd")\n', encoding="utf-8")
            (root / "t.tres").write_text(
                '[gd_resource type="Theme" format=3]\n\n[resource]\nx = SubResource("nope")\n', encoding="utf-8")
            (root / "bad.json").write_text("{", encoding="utf-8")
            found = [i.message for i in check_gd.check_project(root)]
        self.assertIn("missing file res://missing.gd", found)
        self.assertIn('SubResource "nope" is not defined', found)
        self.assertTrue(any(m.startswith("invalid JSON") for m in found))

    def test_repository_is_clean(self) -> None:
        issues = check_gd.check_project(REPO)
        self.assertEqual([str(i) for i in issues], [])


if __name__ == "__main__":
    unittest.main()
