#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

"""Fail when a Markdown guide names a file, image or path that does not exist.

Usage: check-doc-paths.py [--root DIR] [FILE.md ...]
With no files: every tracked README*.md and docs/**/*.md under the root.
Checks relative links/images and inline-code spans that look like repo paths.
A path counts as present if it exists relative to the file or to the root.
"""
import argparse
import re
import subprocess
import sys
from pathlib import Path

LINK = re.compile(r'!?\[[^\]]*\]\(\s*(<[^>]*>|[^)\s]+)(?:\s+"[^"]*")?\s*\)')
SPAN = re.compile(r'`([^`\n]+)`')
ROOT_DIRS = ("docs/", "scripts/", "Apps/", "Packages/", "web/", "release-notes/")
SKIP_RE = re.compile(r'^[a-zA-Z][a-zA-Z0-9+.-]*:|^[#/~$]|[*?<>{}|$\s=]|\.\.\.')
FILE_EXT = re.compile(r'\.[A-Za-z0-9]{1,6}$')

# Historical evidence files may name paths that no longer exist: "path": "reason".
IGNORE = {
    "docs/legal/fonts/README.md:def/mathjax-stix2.ts": "file inside the upstream MathJax package, not this repo",
    "docs/legal/licence-compatibility.md:third_party/sources/elkjs-0.9.3.tgz": "audit evidence tarball, removed with elkjs",
    "docs/legal/open-source-notice.md:docs/decisions.md": "decision log kept in the private repo",
    "docs/readme/PROVENANCE.md:website/public/img/app/library-light.png": "source file in the private website repo",
    "docs/readme/PROVENANCE.md:website/public/img/app/rich-dark.png": "source file in the private website repo",
    "docs/readme/PROVENANCE.md:website/public/img/app/search-dark.png": "source file in the private website repo",
    "docs/readme/PROVENANCE.md:docs/release/store-screenshots/1.0/iphone/02-recipe-editor.png": "release assets are not in the public export",
    "docs/readme/PROVENANCE.md:website/og/social-preview.html": "source file in the private website repo",
    "docs/reports/2026-12-26-ui-ux-pro-max-review.md:references/pro-rules.md": "file in the external ui-ux-pro-max skill repository, not this repo",
    "docs/reports/2026-12-26-ui-ux-pro-max-review.md:data/stacks/swiftui.csv": "file in the external ui-ux-pro-max skill repository, not this repo",
    "docs/reports/2026-12-26-ui-ux-pro-max-review.md:data/styles.csv": "file in the external ui-ux-pro-max skill repository, not this repo",
    "docs/roadmap/obsidian-folder-sync.md:FolderSync/run.lock": "a file in the user's library, not in this repo",
    "docs/roadmap/obsidian-folder-sync.md:photo.jpg": "an example attachment link inside a note",
    "docs/roadmap/obsidian-folder-sync.md:.obsidian/workspace.json": "a file in the user's Obsidian vault, not in this repo",
}


def looks_like_path(span):
    if SKIP_RE.search(span):
        return False
    return span.startswith(ROOT_DIRS) or ("/" in span and bool(FILE_EXT.search(span)))


def check_file(md, root):
    misses = []
    fenced = False
    for n, line in enumerate(md.read_text(encoding="utf-8", errors="replace").splitlines(), 1):
        if line.lstrip().startswith(("```", "~~~")):
            fenced = not fenced
            continue
        if fenced:
            continue
        cands = []
        for m in LINK.finditer(line):
            t = m.group(1).strip("<>").split("#")[0].split("?")[0]
            if t and not SKIP_RE.search(t.replace(" ", "")) or t.startswith("/") and not t.startswith("//"):
                cands.append(t)
        no_links = LINK.sub("", line)
        cands += [s.rstrip(".,:;") for s in SPAN.findall(no_links) if looks_like_path(s.rstrip(".,:;"))]
        for t in cands:
            rel = t.lstrip("/") if t.startswith("/") else t
            if not t or "*" in t or "<" in t:
                continue
            if (md.parent / rel).exists() or (root / rel).exists():
                continue
            misses.append((n, t))
    return misses


def default_files(root):
    out = subprocess.run(["git", "-C", str(root), "ls-files", "README*.md", "docs/**/*.md", "docs/*.md"],
                         capture_output=True, text=True, check=True).stdout.split()
    return sorted({root / f for f in out})


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("files", nargs="*")
    ap.add_argument("--root", default=str(Path(__file__).resolve().parent.parent))
    a = ap.parse_args(argv)
    root = Path(a.root).resolve()
    files = [Path(f).resolve() for f in a.files] or default_files(root)
    bad = 0
    for f in files:
        try:
            name = str(f.relative_to(root))
        except ValueError:
            name = str(f)
        for n, t in check_file(f, root):
            if IGNORE.get(f"{name}:{t}"):
                continue
            print(f"{name}:{n}: missing path: {t}")
            bad += 1
    if bad:
        print(f"check-doc-paths: {bad} missing path(s)", file=sys.stderr)
        return 1
    print(f"check-doc-paths: ok ({len(files)} file(s))")
    return 0


if __name__ == "__main__":
    sys.exit(main())
