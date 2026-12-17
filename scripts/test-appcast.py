"""Run from the repository root with python3 scripts/test-appcast.py."""
import base64
import json
import os
from pathlib import Path
import plistlib
import runpy
import subprocess
import sys
import tempfile
import unittest
from unittest import mock
import xml.etree.ElementTree as ET

generator = Path(__file__).with_name("append-appcast-entry.py")
appcast = runpy.run_path(str(generator))
namespace = "{" + appcast["SPARKLE_NS"] + "}"


class AppcastTests(unittest.TestCase):
    def test_published_metadata(self):
        info = plistlib.loads(Path("Info.plist").read_bytes())
        self.assertEqual(len(base64.b64decode(info["SUPublicEDKey"], validate=True)), 32)
        channel = ET.parse("docs/appcast.xml").find("channel")
        self.assertEqual(channel.findtext("link"), info["SUFeedURL"])
        for tag in ["link", namespace + "fullReleaseNotesLink", "item/" + namespace + "releaseNotesLink"]:
            for link in channel.findall(tag):
                appcast["https_url"](link.text)
        for item in channel.findall("item"):
            attributes = item.find("enclosure").attrib
            appcast["https_url"](attributes["url"])
            self.assertEqual(len(base64.b64decode(attributes[namespace + "edSignature"], validate=True)), 64)
            self.assertGreater(int(attributes["length"]), 0)

    def test_combined_changelog_escapes_metadata_and_flattens_pages(self):
        changelog = runpy.run_path(str(generator.with_name("generate-combined-changelog-html.py")))
        pages = [[{"tag_name": "v1", "body": "before][after"}],
                 [{"tag_name": 'v2.0"&', "name": "<title>'", "published_at": "2026-01-02"},
                  {"tag_name": "private", "draft": True}]]
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / "index.html"
            render = mock.Mock(return_value="<p>Rendered</p>")
            args = ["generate", "--repo", "owner/repo", "--output", str(output)]
            with mock.patch.object(sys, "argv", args), mock.patch.dict(os.environ, GH_TOKEN="fixture"), \
                    mock.patch.object(subprocess, "run") as api, \
                    mock.patch.dict(changelog["main"].__globals__, render_markdown=render):
                api.return_value.stdout = json.dumps(pages)
                changelog["main"]()
            self.assertIn("--slurp", api.call_args.args[0])
            render.assert_called_once_with("before][after", "fixture")
            page = output.read_text()
            self.assertIn('id="2-0&quot;&amp;"', page)
            self.assertIn("&lt;title&gt;&#x27;", page)
            self.assertLess(page.index("v2.0&quot;&amp;"), page.index(">v1<"))
            self.assertNotIn("private", page)

    def test_append_and_retry(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "feed.xml"
            path.write_text("<rss><channel/></rss>")
            signature = base64.b64encode(bytes(64)).decode()
            url = "https://example.org/update?a=1&b=2"
            command = [sys.executable, str(generator), str(path), "--version", "1.0.0", "--build", "1",
                       "--pub-date", "Fri, 1 Jan 2027 00:00:00 +0000", "--url", url,
                       "--sig-attrs", f'sparkle:edSignature="{signature}" length="12"']
            subprocess.run(command, check=True)
            saved = path.read_bytes()
            self.assertEqual(ET.parse(path).find("channel/item/enclosure").attrib["url"], url)
            subprocess.run(command, check=True)
            for args in [["--url", "http://example.org"], ["--release-url", "file:///notes"],
                         ["--sig-attrs", "invalid"], ["--sig-attrs", command[-1].replace('length="12"', 'length="13"')]]:
                self.assertNotEqual(subprocess.run(command + args, capture_output=True).returncode, 0)
            self.assertEqual(path.read_bytes(), saved)


if __name__ == "__main__":
    unittest.main()
