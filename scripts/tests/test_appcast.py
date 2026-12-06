#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

"""Tests for scripts/release/appcast.py and the shipped release notes. Nothing is signed or uploaded."""

import importlib.util
import os
import re
import tempfile
import unittest
import xml.etree.ElementTree as ET
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("appcast", ROOT / "scripts/release/appcast.py")
appcast = importlib.util.module_from_spec(spec)
spec.loader.exec_module(appcast)

SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
SIGNATURE = 'sparkle:edSignature="%s==" length="7"' % ("A" * 86)
INFO = {"CFBundleShortVersionString": "9.9.0", "CFBundleVersion": "42", "LSMinimumSystemVersion": "26.0"}


class AppcastTests(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        os.environ["THEONOTES_RELEASE_NOTES_DIR"] = self.folder.name

    def tearDown(self):
        os.environ.pop("THEONOTES_RELEASE_NOTES_DIR", None)
        self.folder.cleanup()

    def notes(self, text):
        Path(self.folder.name, "9.9.0.md").write_text(text, encoding="utf-8")

    def test_feed_carries_version_signature_and_escaped_notes(self):
        self.notes("- One <b> & two ]]> x.\n- Two.\n- Three.\n")
        text = appcast.feed(INFO, "Theo-Notes-9.9.0.dmg", 7, SIGNATURE, "Mon, 05 Oct 2026 19:20:11 +0000")
        item = ET.fromstring(text.encode()).find("channel/item")
        self.assertEqual(item.find(SPARKLE + "version").text, "42")
        self.assertEqual(item.find(SPARKLE + "shortVersionString").text, "9.9.0")
        self.assertEqual(item.find(SPARKLE + "minimumSystemVersion").text, "26.0.0")
        self.assertIn("<li>One &lt;b&gt; &amp; two ]]&gt; x.</li>", item.find("description").text)
        enclosure = item.find("enclosure")
        self.assertEqual(enclosure.get("url"), "https://download.theonotes.app/Theo-Notes-9.9.0.dmg")
        self.assertEqual(enclosure.get("length"), "7")
        self.assertEqual(enclosure.get(SPARKLE + "edSignature"), "A" * 86 + "==")

    def test_headings_become_h3_with_their_own_list(self):
        self.notes("## Mac\n- a\n- b\n## Phone\n- c\n")
        text = appcast.feed(INFO, "Theo-Notes-9.9.0.dmg", 7, SIGNATURE, "date")
        description = ET.fromstring(text.encode()).find("channel/item/description").text
        self.assertEqual(description, "<h3>Mac</h3><ul><li>a</li><li>b</li></ul><h3>Phone</h3><ul><li>c</li></ul>")

    def test_refuses_a_length_that_is_not_the_dmg(self):
        self.notes("- a\n- b\n- c\n")
        with self.assertRaises(appcast.Refused):
            appcast.feed(INFO, "x.dmg", 8, SIGNATURE, "date")

    def test_refuses_missing_short_long_or_loose_notes(self):
        with self.assertRaises(appcast.Refused):
            appcast.bullets("9.9.0")
        for text in ("- a\n- b\n", "- a\n" * 61, "# Title\n- a\n- b\n- c\n", "## Empty\n- a\n- b\n- c\n## Nothing\n"):
            self.notes(text)
            with self.assertRaises(appcast.Refused, msg=text):
                appcast.bullets("9.9.0")


class ShippedNotesTests(unittest.TestCase):
    def test_every_file_is_well_formed_and_the_current_version_has_one(self):
        for path in (ROOT / "release-notes").iterdir():
            self.assertEqual(path.suffix, ".md", path)
            appcast.bullets(path.stem)
        versions = set(re.findall(r'MARKETING_VERSION: "([0-9.]+)"', (ROOT / "project.yml").read_text()))
        for version in versions:
            appcast.bullets(version)


if __name__ == "__main__":
    unittest.main()
