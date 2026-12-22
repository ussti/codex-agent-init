#!/usr/bin/env python3
"""Turn on Codex subagents: put the [features.multi_agent_v2] table into config.toml.

Usage: enable-subagents.py CONFIG_TOML TABLE_TEMPLATE
Exit 0: table added (a bare `multi_agent_v2 = true` is replaced by it: both at once break
the file). Exit 2: the table is already there and enabled, file untouched. Exit 3: the owner
set multi_agent_v2 some other way (off, or a table without enabled = true), file untouched.
Exit 4: no tomllib (Python < 3.11). Exit 5: the file cannot be read or edited safely,
file untouched. The result is written only after it parses and equals the old config plus
the table, so nothing else in the file can change. The table goes above the first table
header, as top-level dotted keys when the file has no [features] header: a key appended to
the file later then stays top-level.
"""
from __future__ import annotations

import copy
import os
import re
import sys
import tempfile

try:
    import tomllib
except ImportError:  # Python < 3.11
    sys.exit(4)

BARE = re.compile(r"^[ \t]*(features[ \t]*\.[ \t]*)?multi_agent_v2[ \t]*=[ \t]*true[ \t]*(#.*)?\r?\n?$")


def parse(text: str) -> dict | None:
    try:
        return tomllib.loads(text)
    except tomllib.TOMLDecodeError:
        return None


def same(a: dict | None, b: dict) -> bool:
    """Equal configs; an empty [features] counts as absent (a dotted key creates it)."""
    if a is None:
        return False
    strip = lambda c: {k: v for k, v in c.items() if not (k == "features" and v == {})}
    return strip(a) == strip(b)


def dotted_form(table: str) -> str:
    """The template's [features.multi_agent_v2] table as top-level dotted keys."""
    out, prefix, inside = [], "", False
    for line in table.splitlines(keepends=True):
        head = re.match(r"^\[\s*([A-Za-z0-9_.]+)\s*\]\s*$", line)
        if head and not inside:
            prefix = head.group(1) + "."
            continue
        if not inside and re.match(r"^[A-Za-z0-9_]+[ \t]*=", line):
            line = prefix + line
        if line.count('"""') % 2:
            inside = not inside
        out.append(line)
    return "".join(out)


def at(lines: list[str], i: int, block: str) -> str:
    """The file with block inserted before line i, a blank line on each side."""
    before, after = "".join(lines[:i]).rstrip("\r\n"), "".join(lines[i:])
    return ((before + "\n\n" if before.strip() else "") + block.rstrip("\n") + "\n"
            + ("\n" + after if after else ""))


def main() -> int:
    path, template = sys.argv[1], sys.argv[2]
    real = os.path.realpath(path)  # a symlinked config stays a symlink
    text = ""
    if os.path.exists(real):
        with open(real, encoding="utf-8") as fh:
            text = fh.read()
    cfg = parse(text)
    with open(template, encoding="utf-8") as fh:
        table = fh.read()
    tpl = parse(table)
    if cfg is None or tpl is None:
        return 5
    features = cfg.get("features", {})
    if not isinstance(features, dict):
        return 5
    current = features.get("multi_agent_v2")
    if isinstance(current, dict) and current.get("enabled") is True:
        return 2
    if current is not None and current is not True:
        return 3

    base = copy.deepcopy(cfg)
    base.get("features", {}).pop("multi_agent_v2", None)
    if current is True:  # drop the one bare line that holds it
        lines = text.splitlines(keepends=True)
        for i, line in enumerate(lines):
            if BARE.match(line):
                trimmed = "".join(lines[:i] + lines[i + 1:])
                if same(parse(trimmed), base):
                    text = trimmed
                    break
        else:
            return 5

    expected = copy.deepcopy(base)
    expected.setdefault("features", {})["multi_agent_v2"] = tpl["features"]["multi_agent_v2"]
    lines = text.splitlines(keepends=True)
    if lines and not lines[-1].endswith("\n"):
        lines[-1] += "\n"
    heads = [i for i, line in enumerate(lines) if line.lstrip().startswith("[")]
    # Dotted keys first, at the end of the top-level part: they are top-level keys themselves,
    # so a key the owner appends after them later stays top-level too (after a table header it
    # would land in that table). With a [features] header in the file only the table form parses.
    dotted = dotted_form(table)
    tries = [at(lines, (heads or [len(lines)])[0], dotted)]
    tries += [at(lines, i, table) for i in heads] + [at(lines, len(lines), table)]
    for new in tries:  # the first one that keeps the config exactly as it was, plus the table
        if same(parse(new), expected):
            break
    else:  # e.g. `features = { ... }` inline: a table cannot extend it
        return 5

    directory = os.path.dirname(real) or "."
    os.makedirs(directory, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=directory, prefix=".config.toml.")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(new)
        os.chmod(tmp, os.stat(real).st_mode & 0o7777 if os.path.exists(real) else 0o600)
        os.replace(tmp, real)
    except BaseException:
        os.unlink(tmp)
        raise
    return 0


if __name__ == "__main__":
    sys.exit(main())
