#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors
"""AI access is part of the Mac app only. Fails when any other target compiles it in.

Every target in project.yml except the Mac app and its tests is resolved to the files it compiles. None of those files,
and none of the targets' own settings, may mention AI access, its build switch or its approval link.
"""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ALLOWED = {"TheoNotes", "TheoNotesMacTests"}
# Core code is shared with every app; it stays, and the guard reads only the files each target compiles. Any name of AI
# access (screens, scheduler, subscription key, own key), its build switch, its approval link and its Keychain services is
# forbidden there.
FORBIDDEN = re.compile(r"AIAccess|THEONOTES_AI_ACCESS|ai-approve|theonotes-ai-(device|subscription)-key")


def targets(text):
    """Maps each target name to its block of project.yml text."""
    body = text.split("\ntargets:\n", 1)[1]
    body = re.split(r"\n(?=\S)", body, maxsplit=1)[0]
    parts = re.split(r"(?m)^  (\w+):\n", body)
    return {parts[i]: parts[i + 1] for i in range(1, len(parts) - 1, 2)}


def files(path):
    p = ROOT / path
    if p.is_dir():
        return [f for f in p.rglob("*") if f.is_file() and f.suffix in {".swift", ".plist", ".yml", ".json", ".entitlements"}]
    return [p] if p.is_file() else []


def main():
    problems = []
    for name, block in targets((ROOT / "project.yml").read_text()).items():
        if name in ALLOWED:
            continue
        for hit in FORBIDDEN.finditer(block):
            problems.append(f"project.yml: target {name} mentions {hit.group(0)}")
        for path in re.findall(r"(?m)^\s*(?:-\s+)?(?:path|INFOPLIST_FILE|CODE_SIGN_ENTITLEMENTS):\s*(\S+)", block):
            for f in files(path):
                if FORBIDDEN.search(f.read_text(errors="ignore")):
                    problems.append(f"{f.relative_to(ROOT)}: compiled into {name}")
    for line in problems:
        print(line)
    if problems:
        print(f"{len(problems)} problem(s): AI access must stay out of every target except the Mac app.")
        return 1
    print("ok: AI access is compiled into the Mac app only")
    return 0


if __name__ == "__main__":
    sys.exit(main())
