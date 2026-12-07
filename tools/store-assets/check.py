#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

"""Check store screenshots and launch copy before upload. Prints one plain line per problem; exit 1 if any.

  check.py shots DIR                                   every DIR/*.png rendered by frame.mjs (needs DIR/meta/)
  check.py copy LAUNCH.md --source README.md [...]     character limits per platform, numbers backed by a source

Screenshots: exact pixel size for the target, no alpha channel, capture not upscaled (>1.0x looks soft), the
capture covers at least 30% of the canvas, headline contrast against the real pixels behind it (WCAG AA).
Launch copy: one `## <field>` section per platform field (see LIMITS); every number in it must occur in a source.
"""
import json, re, struct, sys, zlib
from pathlib import Path

# Apple screenshot specifications, read 2026-12-07 (also in frame.mjs).
SIZES = {"iphone-6.9": (1320, 2868), "ipad-13": (2064, 2752), "mac": (2880, 1800)}
MIN_COVERAGE = 0.30
# Field limits in characters. App Store fields: Apple's App Store Connect reference pages "App information" and
# "Platform version information", read 2026-12-07 (keywords are 100 bytes, counted as UTF-8). Social and Product Hunt
# values are the platforms' published defaults, not re-read; adjust here if a platform changes them.
LIMITS = {
    "app store name": 30, "app store subtitle": 30, "app store promotional text": 170, "app store keywords": 100,
    "app store description": 4000, "app store whats new": 4000,
    "x": 280, "bluesky": 300, "mastodon": 500, "product hunt tagline": 60, "product hunt description": 260,
}


def read_png(path):
    """Return (width, height, has_alpha, rows of RGB tuples). 8-bit, non-interlaced gray/RGB(A) only."""
    data = Path(path).read_bytes()
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError("not a PNG")
    pos, idat, trns = 8, b"", False
    while pos < len(data):
        length, kind = struct.unpack(">I4s", data[pos:pos + 8])
        body = data[pos + 8:pos + 8 + length]
        if kind == b"IHDR":
            width, height, depth, ctype, _, _, interlace = struct.unpack(">IIBBBBB", body)
        elif kind == b"IDAT":
            idat += body
        elif kind == b"tRNS":
            trns = True
        pos += 12 + length
    has_alpha = ctype in (4, 6) or trns
    channels = {0: 1, 2: 3, 4: 2, 6: 4}.get(ctype)
    if depth != 8 or channels is None or interlace:
        raise ValueError("unsupported PNG format (export 8-bit RGB, not interlaced)")
    raw, stride, prev, rows = zlib.decompress(idat), width * channels, bytearray(width * channels), []
    for y in range(height):
        f, line = raw[y * (stride + 1)], bytearray(raw[y * (stride + 1) + 1:(y + 1) * (stride + 1)])
        for i in range(stride):
            a = line[i - channels] if i >= channels else 0
            b, c = prev[i], prev[i - channels] if i >= channels else 0
            if f == 1: line[i] = (line[i] + a) & 255
            elif f == 2: line[i] = (line[i] + b) & 255
            elif f == 3: line[i] = (line[i] + (a + b) // 2) & 255
            elif f == 4:
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                line[i] = (line[i] + (a if pa <= pb and pa <= pc else b if pb <= pc else c)) & 255
        prev = line
        rows.append(line)
    return width, height, has_alpha, rows, channels


def luminance(rgb):
    def lin(v):
        v /= 255
        return v / 12.92 if v <= 0.04045 else ((v + 0.055) / 1.055) ** 2.4
    r, g, b = (lin(v) for v in rgb)
    return 0.2126 * r + 0.7152 * g + 0.0722 * b


def contrast(l1, l2):
    hi, lo = max(l1, l2), min(l1, l2)
    return (hi + 0.05) / (lo + 0.05)


def min_contrast(plate, text_rgb, alpha=1.0):
    _, _, _, rows, ch = read_png(plate)
    seen, worst = set(), 99.0
    for line in rows:
        for i in range(0, len(line), ch):
            px = tuple(line[i:i + 3]) if ch >= 3 else (line[i],) * 3
            if px not in seen:
                seen.add(px)
                # Translucent text: composite it over this pixel first, as the browser drew it.
                fg = tuple(alpha * t + (1 - alpha) * b for t, b in zip(text_rgb, px))
                worst = min(worst, contrast(luminance(fg), luminance(px)))
    return worst


def check_shot(png, problems):
    name = png.name
    meta_file = png.parent / "meta" / (png.stem + ".json")
    try:
        width, height, has_alpha, _, _ = read_png(png)
    except ValueError as error:
        problems.append(f"{name}: {error}")
        return
    if has_alpha:
        problems.append(f"{name}: has an alpha channel; App Store Connect rejects it")
    if not meta_file.exists():
        if (width, height) not in SIZES.values():
            problems.append(f"{name}: {width}x{height} matches no target ({', '.join(f'{w}x{h}' for w, h in SIZES.values())})")
        problems.append(f"{name}: no meta/{meta_file.name}; render it with frame.mjs so layout and contrast can be checked")
        return
    meta = json.loads(meta_file.read_text())
    want = SIZES.get(meta["target"])
    if (width, height) != want:
        problems.append(f"{name}: {width}x{height}, {meta['target']} needs {want[0]}x{want[1]}")
    cap = meta["capture"]
    if cap["scale"] > 1.001:
        problems.append(f"{name}: capture upscaled {cap['scale']:.2f}x ({cap['naturalWidth']}x{cap['naturalHeight']} source), will look soft; use a larger capture")
    coverage = cap["width"] * cap["height"] / (width * height)
    if coverage < MIN_COVERAGE:
        problems.append(f"{name}: app UI covers {coverage:.0%} of the canvas, needs at least {MIN_COVERAGE:.0%}")
    head = meta["headline"]
    plate = png.parent / "meta" / (png.stem + ".plate.png")
    if not plate.exists():
        problems.append(f"{name}: no meta/{plate.name}; headline contrast not checked")
        return
    color = re.fullmatch(r"rgba?\(\s*([\d.]+),\s*([\d.]+),\s*([\d.]+)(?:,\s*([\d.]+))?\s*\)", head["color"])
    if not color:
        problems.append(f"{name}: headline colour '{head['color']}' is not rgb()/rgba(); render it again with frame.mjs")
        return
    text, alpha = tuple(float(v) for v in color.groups()[:3]), float(color.group(4) or 1)
    large = head["fontSize"] >= 24 or (head["fontSize"] >= 18.66 and head["fontWeight"] >= 700)
    need = 3.0 if large else 4.5
    ratio = min_contrast(plate, text, alpha)
    if ratio < need:
        problems.append(f"{name}: headline contrast {ratio:.2f}:1 against the pixels behind it, WCAG AA needs {need}:1")


def sections(md, problems, launch):
    out, key = {}, None
    for line in md.splitlines():
        m = re.match(r"##\s+(.+?)\s*$", line)
        if m:
            key = re.sub(r"[^a-z0-9 ]", "", m.group(1).lower()).strip()
            if key in out:
                problems.append(f"{launch}: field '{key}' appears twice; keep one section per field")
            out.setdefault(key, [])  # a repeated field keeps its earlier text, so every line is still checked
        elif key is not None:
            out[key].append(line)
    return {k: "\n".join(v).strip() for k, v in out.items()}


NUMBER = re.compile(r"\d+(?:[.,:]\d+)*")


def check_copy(launch, sources, problems):
    text = Path(launch).read_text()
    source_text = "\n".join(Path(s).read_text() for s in sources)
    known = set(NUMBER.findall(source_text))
    parts = sections(text, problems, launch)
    if not parts:
        problems.append(f"{launch}: no `## <field>` sections; use one per platform field ({', '.join(LIMITS)})")
    for field, body in parts.items():
        limit = LIMITS.get(field)
        if limit is None:
            problems.append(f"{launch}: unknown field '{field}'; known: {', '.join(LIMITS)}")
        else:
            size, unit = (len(body.encode()), "bytes") if field == "app store keywords" else (len(body), "characters")
            if size > limit:
                problems.append(f"{launch}: '{field}' has {size} {unit}, limit {limit}")
        for number in sorted(set(NUMBER.findall(body)) - known):
            problems.append(f"{launch}: '{field}' number {number} is in no source ({', '.join(Path(s).name for s in sources)})")


def main(argv):
    problems = []
    if len(argv) == 2 and argv[0] == "shots":
        shots = sorted(Path(argv[1]).glob("*.png"))
        if not shots:
            problems.append(f"{argv[1]}: no PNG files")
        for png in shots:
            check_shot(png, problems)
        count = len(shots)
    elif len(argv) >= 4 and argv[0] == "copy" and argv[2::2] == ["--source"] * len(argv[2::2]):
        check_copy(argv[1], argv[3::2], problems)
        count = 1
    else:
        print(__doc__.strip() + "\n\nCopy fields: " + ", ".join(f"{k} ({v})" for k, v in LIMITS.items()), file=sys.stderr)
        return 2
    for line in problems:
        print(line)
    if not problems:
        print(f"ok: {count} file(s) checked")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
