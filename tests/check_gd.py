"""check_gd.py: a small static check for GDScript 4 files, for machines without Godot.

It does not replace the Godot parser. It catches the slips that are easy to
make when GDScript is written without running it:

* unbalanced or mismatched brackets, unclosed strings
* indentation: spaces where the file uses tabs, mixed tabs and spaces,
  an indented line that follows no block, a block with no body
* block statements (if/elif/else/for/while/func/class/match) without ':'
* ':=' outside a declaration, and ':= null' (the type cannot be inferred)
* Godot 3 leftovers (yield, setget, onready without @, File.new(), ...)
* the same function declared twice in one file, duplicate class_name
* preload()/load() of res:// files that do not exist, ext_resource paths,
  SubResource ids that are not defined, autoload paths in project.godot
* JSON files that do not parse

Usage:
    python -I tests/check_gd.py            # the whole project
    python -I tests/check_gd.py file.gd    # single files
Exit code 0 when no issue was found, 1 otherwise.
"""

from __future__ import annotations

import json
import re
import sys
from dataclasses import dataclass
from pathlib import Path

BLOCK_KEYWORDS = ("if", "elif", "else", "for", "while", "func", "class", "match")
OPENERS = {"(": ")", "[": "]", "{": "}"}
CLOSERS = {")": "(", "]": "[", "}": "{"}

GODOT3 = [
    (re.compile(r"\byield\s*\("), "yield() is Godot 3; use await"),
    (re.compile(r"\bsetget\b"), "setget is Godot 3; use set/get blocks"),
    (re.compile(r"^\s*onready\s+var\b"), "onready is Godot 3; use @onready"),
    (re.compile(r"^\s*export\b"), "export is Godot 3; use @export"),
    (re.compile(r"^\s*tool\s*$"), "tool is Godot 3; use @tool"),
    (re.compile(r"\bPool(String|Int|Real|Byte|Vector2|Vector3|Color)Array\b"), "Pool*Array is Godot 3; use Packed*Array"),
    (re.compile(r"\bFile\.new\s*\("), "File is Godot 3; use FileAccess.open()"),
    (re.compile(r"\bDirectory\.new\s*\("), "Directory is Godot 3; use DirAccess"),
    (re.compile(r"\.instance\s*\(\s*\)"), "instance() is Godot 3; use instantiate()"),
    (re.compile(r"\brand_range\s*\("), "rand_range() is Godot 3; use randf_range()"),
    (re.compile(r"\b(deg2rad|rad2deg)\s*\("), "deg2rad/rad2deg are Godot 3; use deg_to_rad/rad_to_deg"),
    (re.compile(r"\bstepify\s*\("), "stepify() is Godot 3; use snapped()"),
    (re.compile(r"\bfuncref\s*\("), "funcref() is Godot 3; use a Callable"),
    (re.compile(r"(?<![.\w])(?<!func )(to_json|parse_json)\s*\("), "to_json()/parse_json() are Godot 3; use JSON"),
    (re.compile(r"\bOS\.get_ticks_(msec|usec)\s*\("), "OS.get_ticks_* moved to Time"),
    (re.compile(r"\b(KinematicBody2D|KinematicBody|Spatial)\b"), "Godot 3 class name"),
    (re.compile(r"\.connect\s*\(\s*\"[^\"]*\"\s*,\s*self\s*,"), "connect(signal, self, method) is Godot 3"),
    (re.compile(r"\bchange_scene\s*\("), "change_scene() is Godot 3; use change_scene_to_file()"),
    (re.compile(r"^\s*(remote|master|puppet|remotesync)\s+func\b"), "RPC keywords are Godot 3; use @rpc"),
]


@dataclass
class Issue:
    path: str
    line: int
    message: str

    def __str__(self) -> str:
        return f"{self.path}:{self.line}: {self.message}"


@dataclass
class LogicalLine:
    """One GDScript statement: may span physical lines inside brackets."""

    start: int  # 1-based physical line number
    indent: str  # leading whitespace of the first physical line
    code: str  # code without strings' content and comments, lines joined
    top_level_code: str  # only the characters at bracket depth 0


def scan(path: str, text: str) -> tuple[list[LogicalLine], list[Issue]]:
    """Splits source into logical lines, blanking strings and comments.

    Returns the logical lines and the bracket/string issues found.
    """
    text = text.replace("\r\n", "\n")
    issues: list[Issue] = []
    lines: list[LogicalLine] = []
    stack: list[tuple[str, int]] = []
    line_no = 1
    i = 0
    n = len(text)
    current: list[str] = []
    top: list[str] = []
    start_line = 1
    indent = ""
    at_line_start = True
    continuation = False

    def flush() -> None:
        code = "".join(current)
        if code.strip():
            lines.append(LogicalLine(start_line, indent, code, "".join(top)))
        current.clear()
        top.clear()

    while i < n:
        ch = text[i]
        if at_line_start:
            j = i
            while j < n and text[j] in " \t":
                j += 1
            if not stack and not continuation:
                flush()
                start_line = line_no
                indent = text[i:j]
            at_line_start = False
            continuation = False
            i = j
            continue
        if ch == "\n":
            line_no += 1
            at_line_start = True
            current.append(" ")
            if not stack:
                top.append(" ")
            i += 1
            continue
        if ch == "\\" and text[i + 1 : i + 2] == "\n":
            continuation = True
            i += 1
            continue
        if ch == "#":
            while i < n and text[i] != "\n":
                i += 1
            continue
        if ch in "\"'":
            quote = text[i : i + 3] if text[i : i + 3] in ('"""', "'''") else ch
            # r"..." is a raw string (Godot 4.3+): backslashes do not escape
            raw = i > 0 and text[i - 1] in "rR" and (i < 2 or not (text[i - 2].isalnum() or text[i - 2] == "_"))
            begin_line = line_no
            i += len(quote)
            closed = False
            while i < n:
                if text[i] == "\n":
                    if len(quote) == 1:
                        break
                    line_no += 1
                if text[i] == "\\" and not raw:
                    i += 2
                    continue
                if text.startswith(quote, i):
                    i += len(quote)
                    closed = True
                    break
                i += 1
            if not closed:
                issues.append(Issue(path, begin_line, "unclosed string"))
            current.append('""')
            if not stack:
                top.append('""')
            continue
        if ch in OPENERS:
            stack.append((ch, line_no))
            current.append(ch)
            i += 1
            continue
        if ch in CLOSERS:
            if not stack:
                issues.append(Issue(path, line_no, f"'{ch}' without an opening bracket"))
            elif stack[-1][0] != CLOSERS[ch]:
                opener, opened_at = stack.pop()
                issues.append(Issue(path, line_no, f"'{ch}' closes '{opener}' opened on line {opened_at}"))
            else:
                stack.pop()
            current.append(ch)
            i += 1
            continue
        current.append(ch)
        if not stack:
            top.append(ch)
        i += 1
    flush()
    for opener, opened_at in stack:
        issues.append(Issue(path, opened_at, f"'{opener}' is never closed"))
    return lines, issues


def _first_word(code: str) -> str:
    stripped = code.strip()
    while stripped.startswith("@"):
        # annotations such as @export, @onready, @export_range(1, 2)
        match = re.match(r"@\w+(\([^)]*\))?\s*", stripped)
        if not match:
            break
        stripped = stripped[match.end() :]
    if stripped.startswith("static "):
        stripped = stripped[len("static ") :]
    return re.split(r"[\s(:]", stripped, maxsplit=1)[0]


def check_logical_lines(path: str, lines: list[LogicalLine]) -> list[Issue]:
    issues: list[Issue] = []
    style = None  # "\t" or " "
    functions: dict[str, int] = {}
    # A file may define its own to_json(); calling that is not a Godot 3 slip.
    own_functions = {m.group(1) for ln in lines for m in re.finditer(r"\bfunc\s+(\w+)", ln.code)}
    previous: LogicalLine | None = None
    for line in lines:
        code = line.code.strip()
        top = line.top_level_code.strip()
        word = _first_word(code)

        # indentation characters
        if " " in line.indent and "\t" in line.indent:
            issues.append(Issue(path, line.start, "indentation mixes tabs and spaces"))
        elif line.indent:
            kind = line.indent[0]
            if style is None:
                style = kind
            elif kind != style:
                issues.append(Issue(path, line.start, "indentation uses %s but the file uses %s"
                                    % ("spaces" if kind == " " else "tabs", "spaces" if style == " " else "tabs")))

        # indentation structure
        if previous is not None:
            opens_block = previous.top_level_code.rstrip().endswith(":")
            deeper = len(line.indent) > len(previous.indent) and line.indent.startswith(previous.indent)
            if opens_block and not deeper:
                issues.append(Issue(path, previous.start, "block has no indented body"))
            elif not opens_block and len(line.indent) > len(previous.indent):
                issues.append(Issue(path, line.start, "unexpected indent"))
        elif line.indent:
            issues.append(Issue(path, line.start, "first statement is indented"))

        # block statements need ':'
        if word in BLOCK_KEYWORDS and ":" not in top.replace(":=", ""):
            issues.append(Issue(path, line.start, f"'{word}' statement without ':'"))

        # ':=' only in declarations
        for match in re.finditer(r":=", top):
            if word not in ("var", "const"):
                issues.append(Issue(path, line.start, "':=' outside a var/const declaration"))
                break
            rest = top[match.end() :].strip()
            if rest == "null" or rest.startswith("null "):
                issues.append(Issue(path, line.start, "':= null' cannot infer a type; write the type"))

        # Godot 3 leftovers
        for pattern, message in GODOT3:
            found = pattern.search(code)
            if found and not (found.lastindex and found.group(found.lastindex) in own_functions):
                issues.append(Issue(path, line.start, message))

        # duplicate functions at class level
        if not line.indent and word == "func":
            name_match = re.search(r"\bfunc\s+(\w+)", code)
            if name_match:
                name = name_match.group(1)
                if name in functions:
                    issues.append(Issue(path, line.start, f"function '{name}' already declared on line {functions[name]}"))
                else:
                    functions[name] = line.start
        previous = line
    if previous is not None and previous.top_level_code.rstrip().endswith(":"):
        issues.append(Issue(path, previous.start, "block has no indented body"))
    return issues


def check_gdscript(path: str, text: str) -> list[Issue]:
    lines, issues = scan(path, text)
    issues += check_logical_lines(path, lines)
    return issues


RES_CALL = re.compile(r"\b(?:preload|load)\s*\(\s*\"(res://[^\"]+)\"")
EXT_RESOURCE = re.compile(r"\[ext_resource[^\]]*\bpath=\"(res://[^\"]+)\"")
SUB_DEF = re.compile(r"\[sub_resource[^\]]*\bid=\"([^\"]+)\"")
SUB_USE = re.compile(r"SubResource\(\s*\"([^\"]+)\"\s*\)")
AUTOLOAD = re.compile(r"^\s*\w+\s*=\s*\"\*?(res://[^\"]+)\"", re.MULTILINE)
CLASS_NAME = re.compile(r"^class_name\s+(\w+)", re.MULTILINE)


def res_exists(root: Path, res_path: str) -> bool:
    return (root / res_path[len("res://") :]).exists()


def check_project(root: Path, files: list[Path] | None = None) -> list[Issue]:
    """Checks every .gd, .tscn, .tres, .json and project.godot under root."""
    root = root.resolve()
    if files is None:
        files = sorted(
            p for p in root.rglob("*")
            if p.is_file() and p.suffix in (".gd", ".tscn", ".tres", ".json", ".godot", ".cfg")
            and not any(part.startswith(".") for part in p.relative_to(root).parts)
        )
    issues: list[Issue] = []
    class_names: dict[str, str] = {}
    for file in files:
        rel = file.relative_to(root).as_posix() if file.is_absolute() and file.is_relative_to(root) else str(file)
        text = file.read_text(encoding="utf-8")
        if file.suffix == ".gd":
            issues += check_gdscript(rel, text)
            for match in RES_CALL.finditer(text):
                if not res_exists(root, match.group(1)):
                    issues.append(Issue(rel, text.count("\n", 0, match.start()) + 1, f"missing file {match.group(1)}"))
            for match in CLASS_NAME.finditer(text):
                name = match.group(1)
                if name in class_names:
                    issues.append(Issue(rel, text.count("\n", 0, match.start()) + 1,
                                        f"class_name {name} is also declared in {class_names[name]}"))
                class_names[name] = rel
        elif file.suffix in (".tscn", ".tres"):
            for match in EXT_RESOURCE.finditer(text):
                if not res_exists(root, match.group(1)):
                    issues.append(Issue(rel, text.count("\n", 0, match.start()) + 1, f"missing file {match.group(1)}"))
            defined = set(SUB_DEF.findall(text))
            for match in SUB_USE.finditer(text):
                if match.group(1) not in defined:
                    issues.append(Issue(rel, text.count("\n", 0, match.start()) + 1,
                                        f"SubResource \"{match.group(1)}\" is not defined"))
        elif file.suffix == ".json":
            try:
                json.loads(text)
            except json.JSONDecodeError as err:
                issues.append(Issue(rel, err.lineno, f"invalid JSON: {err.msg}"))
        elif file.name == "project.godot":
            for match in AUTOLOAD.finditer(text):
                if not res_exists(root, match.group(1)):
                    issues.append(Issue(rel, text.count("\n", 0, match.start()) + 1, f"missing file {match.group(1)}"))
        elif file.name == "plugin.cfg":
            script = re.search(r"^script=\"([^\"]+)\"", text, re.MULTILINE)
            if script and not (file.parent / script.group(1)).exists():
                issues.append(Issue(rel, 1, f"plugin script {script.group(1)} not found"))
    return issues


def main(argv: list[str] | None = None) -> int:
    args = sys.argv[1:] if argv is None else argv
    root = Path(__file__).resolve().parent.parent
    if args:
        files = [Path(a).resolve() for a in args]
        issues = check_project(root, files)
        count = len(files)
    else:
        issues = check_project(root)
        count = sum(1 for p in root.rglob("*.gd") if not any(s.startswith(".") for s in p.relative_to(root).parts))
    for issue in issues:
        print(issue)
    print(f"check_gd: {count} GDScript file(s) checked, {len(issues)} issue(s)")
    return 1 if issues else 0


if __name__ == "__main__":
    sys.exit(main())
