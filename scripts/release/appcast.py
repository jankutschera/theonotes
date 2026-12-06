#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

"""Release notes and the Sparkle appcast of the Mac app. Python standard library only.

    appcast.py check <version>
    appcast.py write --app "Theo Notes.app" --dmg <dmg> --signature '<sign_update output>' --out appcast.xml

The notes of a version are release-notes/<version>.md: 3 to 60 lines that each start with "- ", plain text,
optionally grouped under "## Heading" lines, nothing else but blank lines. The app bundles the same files (What's New) and the website renders them.
The feed holds one item, the newest release; the script that calls this signs the DMG before and the feed
after (scripts/release-mac.sh). Nothing is uploaded.
"""

import argparse
import email.utils
import html
import os
import plistlib
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
BASE_URL = "https://download.theonotes.app"
DOWNLOAD_PAGE = "https://theonotes.app/download"
HISTORY_PAGE = "https://github.com/jankutschera/theonotes/releases"
SIGNATURE = re.compile(r'^sparkle:edSignature="([A-Za-z0-9+/]{86}==)" length="([0-9]+)"$')
VERSION = re.compile(r"^[0-9]+(\.[0-9]+){1,3}$")


class Refused(Exception):
    pass


def notes_dir() -> Path:
    # Tests point this at their own folder.
    return Path(os.environ.get("THEONOTES_RELEASE_NOTES_DIR") or ROOT / "release-notes")


def sections(version: str) -> list:
    """[(heading or None, [bullet, ...]), ...] in file order."""
    if not VERSION.match(version):
        raise Refused("'%s' is not a version" % version)
    path = notes_dir() / (version + ".md")
    if not path.is_file():
        raise Refused("no release notes: write %s (3 to 60 lines starting with '- ')" % path)
    found = []
    for line in path.read_text(encoding="utf-8").splitlines():
        if not line.strip():
            continue
        if line.startswith("## ") and line[3:].strip():
            found.append((line[3:].strip(), []))
        elif line.startswith("- ") and line[2:].strip():
            if not found:
                found.append((None, []))
            found[-1][1].append(line[2:].strip())
        else:
            raise Refused("%s: every line must be a '## ' heading or a bullet starting with '- ', not: %s" % (path, line))
    if any(not group for _, group in found):
        raise Refused("%s: a heading without bullets" % path)
    count = sum(len(group) for _, group in found)
    if not 3 <= count <= 60:
        raise Refused("%s: %d bullets, 3 to 60 are allowed" % (path, count))
    return found


def bullets(version: str) -> list:
    return [text for _, group in sections(version) for text in group]


def feed(info: dict, dmg_name: str, dmg_size: int, signature: str, date: str) -> str:
    version = info["CFBundleShortVersionString"]
    build = info["CFBundleVersion"]
    minimum = info["LSMinimumSystemVersion"]
    minimum += ".0" * (2 - minimum.count("."))
    match = SIGNATURE.match(signature.strip())
    if not match:
        raise Refused("the signature is not the output of sign_update: %s" % signature)
    if int(match.group(2)) != dmg_size:
        raise Refused("the signed length %s is not the size of %s (%d): sign the final DMG" % (match.group(2), dmg_name, dmg_size))
    items = "".join(
        ("<h3>%s</h3>" % html.escape(heading, quote=False) if heading else "")
        + "<ul>%s</ul>" % "".join("<li>%s</li>" % html.escape(text, quote=False) for text in group)
        for heading, group in sections(version))
    return """<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Theo Notes</title>
    <language>en</language>
    <item>
      <title>Version {version}</title>
      <link>{page}</link>
      <pubDate>{date}</pubDate>
      <sparkle:version>{build}</sparkle:version>
      <sparkle:shortVersionString>{version}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>{minimum}</sparkle:minimumSystemVersion>
      <sparkle:fullReleaseNotesLink>{history}</sparkle:fullReleaseNotesLink>
      <description><![CDATA[{items}]]></description>
      <enclosure url="{base}/{name}" sparkle:edSignature="{signature}" length="{size}" type="application/octet-stream"/>
    </item>
  </channel>
</rss>
""".format(version=html.escape(version), page=DOWNLOAD_PAGE, date=date, build=html.escape(build),
           minimum=html.escape(minimum), history=HISTORY_PAGE, items=items, base=BASE_URL,
           name=html.escape(dmg_name), signature=match.group(1), size=dmg_size)


def main(argv: list) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("check").add_argument("version")
    write = commands.add_parser("write")
    for name in ("--app", "--dmg", "--signature", "--out"):
        write.add_argument(name, required=True)
    args = parser.parse_args(argv)
    try:
        if args.command == "check":
            print("release notes %s: %d bullets" % (args.version, len(bullets(args.version))))
            return 0
        info = plistlib.loads((Path(args.app) / "Contents/Info.plist").read_bytes())
        dmg = Path(args.dmg)
        text = feed(info, dmg.name, dmg.stat().st_size, args.signature, email.utils.formatdate(usegmt=False))
        Path(args.out).write_text(text, encoding="utf-8")
        print("appcast: %s" % args.out)
        return 0
    except (Refused, KeyError, OSError) as error:
        print("appcast: %s" % error, file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
