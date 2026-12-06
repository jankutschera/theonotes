#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

"""One bad and one good Markdown fixture for scripts/check-doc-paths.py."""
import subprocess
import sys
import tempfile
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent.parent / "check-doc-paths.py"


def run(root, md):
    return subprocess.run([sys.executable, "-I", str(SCRIPT), "--root", str(root), str(md)],
                          capture_output=True, text=True)


with tempfile.TemporaryDirectory() as d:
    root = Path(d)
    (root / "docs").mkdir()
    (root / "docs" / "shot.png").write_bytes(b"x")
    good = root / "docs" / "good.md"
    good.write_text("![s](shot.png) [web](https://x.y/z.png) [a](#top) `docs/shot.png` `scripts/*.sh`\n")
    bad = root / "docs" / "bad.md"
    bad.write_text("ok\n![gone](missing.png)\nRun `docs/launch.md` now.\n")
    r = run(root, good)
    assert r.returncode == 0, r.stdout + r.stderr
    r = run(root, bad)
    assert r.returncode == 1, r.stdout
    assert "docs/bad.md:2: missing path: missing.png" in r.stdout, r.stdout
    assert "docs/bad.md:3: missing path: docs/launch.md" in r.stdout, r.stdout
print("test_check_doc_paths: ok")
