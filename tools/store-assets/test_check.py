#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

"""check.py: a good and a bad framed shot, and good and bad launch copy. Run: python3 -I tools/store-assets/test_check.py"""
import importlib.util, json, struct, tempfile, zlib
from pathlib import Path

spec = importlib.util.spec_from_file_location("check", Path(__file__).with_name("check.py"))
check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check)


def png(path, width, height, rgb, alpha=False):
    ctype, px = (6, bytes(rgb) + b"\xff") if alpha else (2, bytes(rgb))
    raw = b"".join(b"\x00" + px * width for _ in range(height))
    chunk = lambda kind, body: struct.pack(">I", len(body)) + kind + body + struct.pack(">I", zlib.crc32(kind + body))
    Path(path).write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, ctype, 0, 0, 0))
                           + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))


def shot(folder, name, size, alpha, scale, cap_size, plate_rgb, color="rgb(255, 255, 255)"):
    (folder / "meta").mkdir(exist_ok=True)
    png(folder / f"{name}.png", *size, (27, 101, 115), alpha)
    png(folder / "meta" / f"{name}.plate.png", 40, 10, plate_rgb)
    meta = {"target": "mac", "capture": {"width": cap_size[0], "height": cap_size[1], "naturalWidth": 1440, "naturalHeight": 900, "scale": scale},
            "headline": {"color": color, "fontSize": 92, "fontWeight": 700}}
    (folder / "meta" / f"{name}.json").write_text(json.dumps(meta))


with tempfile.TemporaryDirectory() as tmp:
    good, bad = Path(tmp, "good"), Path(tmp, "bad")
    good.mkdir(), bad.mkdir()
    shot(good, "ok", (2880, 1800), False, 0.9, (2300, 1400), (27, 101, 115))
    assert check.main(["shots", str(good)]) == 0

    shot(bad, "wrong", (2000, 1800), True, 1.6, (800, 500), (240, 240, 240))
    problems = []
    check.check_shot(bad / "wrong.png", problems)
    text = "\n".join(problems)
    for needle in ("2000x1800, mac needs 2880x1800", "alpha channel", "upscaled 1.60x", "covers 11%", "contrast 1.1"):
        assert needle in text, (needle, text)
    assert len(problems) == 5, problems

    # Translucent white on the brand teal is unreadable even though opaque white passes.
    shot(bad, "faint", (2880, 1800), False, 0.9, (2300, 1400), (27, 101, 115), "rgba(255, 255, 255, 0.1)")
    problems = []
    check.check_shot(bad / "faint.png", problems)
    assert len(problems) == 1 and "headline contrast 1.2" in problems[0], problems

    readme = Path(tmp, "README.md")
    readme.write_text("Theo Notes syncs 3 devices and exports 7 formats.")
    launch = Path(tmp, "launch.md")
    launch.write_text("## App Store subtitle\nNotes in 7 formats\n\n## X\nExport to 7 formats.\n")
    assert check.main(["copy", str(launch), "--source", str(readme)]) == 0
    launch.write_text("## App Store subtitle\nPlain Markdown notes for every device you own\n\n## X\nNow 12 formats.\n\n## Fax\nhi\n")
    problems = []
    check.check_copy(launch, [readme], problems)
    text = "\n".join(problems)
    for needle in ("'app store subtitle' has 45 characters, limit 30", "number 12 is in no source", "unknown field 'fax'"):
        assert needle in text, (needle, text)
    assert len(problems) == 3, problems
    launch.write_text("## X\nNow 999 formats.\n\n## X\nPlain notes.\n")
    problems = []
    check.check_copy(launch, [readme], problems)
    assert any("appears twice" in p for p in problems), problems
    assert any("number 999" in p for p in problems), problems

    shot(bad, "oddcolor", (2880, 1800), False, 0.9, (2300, 1400), (255, 255, 255), "color(srgb 1 1 1)")
    problems = []
    check.check_shot(bad / "oddcolor.png", problems)
    assert len(problems) == 1 and "not rgb()/rgba()" in problems[0], problems
print("test_check: ok")
