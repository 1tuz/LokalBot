"""The update feed is rendered whole, and never for a placeholder repository."""
import base64
import contextlib
import importlib.util
import io
import plistlib
from pathlib import Path
import re
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "Scripts" / "release" / "generate_appcast.py"
TEMPLATE = ROOT / "Scripts" / "release" / "appcast.template.xml"
spec = importlib.util.spec_from_file_location("generate_appcast", SCRIPT)
appcast = importlib.util.module_from_spec(spec)
spec.loader.exec_module(appcast)


class AppcastTests(unittest.TestCase):
    def tokens_main_fills(self):
        return set(re.findall(r'"(\{\{[A-Z_]+\}\})":', SCRIPT.read_text(encoding="utf-8")))

    def test_every_template_placeholder_gets_a_value(self):
        wanted = set(re.findall(r"\{\{[A-Z_]+\}\}", TEMPLATE.read_text(encoding="utf-8")))
        self.assertTrue(wanted)
        self.assertEqual(wanted, self.tokens_main_fills())
        rendered = appcast.render_appcast(TEMPLATE, {token: "a&b" for token in wanted})
        self.assertNotIn("{{", rendered)
        self.assertIn("a&amp;b", rendered)

    def test_a_placeholder_with_no_value_stops_the_render(self):
        with tempfile.TemporaryDirectory() as folder:
            template = Path(folder) / "appcast.template.xml"
            template.write_text(TEMPLATE.read_text(encoding="utf-8").replace(
                "<language>en</language>", "<language>{{FEED_LANGUAGE}}</language>"), encoding="utf-8")
            with self.assertRaises(SystemExit) as stopped:
                appcast.render_appcast(template, {token: "x" for token in self.tokens_main_fills()})
            self.assertIn("{{FEED_LANGUAGE}}", str(stopped.exception))

    def test_the_placeholder_repository_is_refused_before_anything_is_signed(self):
        with tempfile.TemporaryDirectory() as folder:
            archive = Path(folder) / "LokalBot.dmg"
            archive.write_bytes(b"not a disk image")
            output = Path(folder) / "appcast.xml"
            argv = ["generate_appcast.py", "--archive", str(archive), "--short-version", "1.0.0",
                    "--build-version", "1", "--output", str(output)]
            with patch("sys.argv", argv), patch.object(appcast, "sign_archive") as sign, \
                    contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit) as stopped:
                appcast.main()
            self.assertIn("--repo", str(stopped.exception))
            sign.assert_not_called()
            self.assertFalse(output.exists())

    def test_appcast_feed_must_be_isolated_to_the_release_repository(self):
        with tempfile.TemporaryDirectory() as folder:
            app = Path(folder) / "LokalBot.app"
            info_path = app / "Contents" / "Info.plist"
            info_path.parent.mkdir(parents=True)
            info_path.write_bytes(plistlib.dumps({
                "SUFeedURL": "https://github.com/stevyhacker/lokalbot/releases/latest/download/appcast.xml",
                "SUPublicEDKey": "R1A2lIfQ82UnkmUd12kwgpiS3tOlb6D0pVK8sKSrZdA=",
            }))
            with self.assertRaisesRegex(SystemExit, "must point to this release repository"):
                appcast.validate_app_update_configuration(app, "1tuz/LokalBot")

    def test_missing_sparkle_key_fails_before_release_signing(self):
        with tempfile.TemporaryDirectory() as folder:
            app = Path(folder) / "LokalBot.app"
            info_path = app / "Contents" / "Info.plist"
            info_path.parent.mkdir(parents=True)
            info_path.write_bytes(plistlib.dumps({
                "SUFeedURL": "https://github.com/1tuz/LokalBot/releases/latest/download/appcast.xml",
                "SUPublicEDKey": "REPLACE_WITH_GENERATED_SPARKLE_PUBLIC_ED_KEY",
            }))
            with self.assertRaisesRegex(SystemExit, "Generate a Sparkle key"):
                appcast.validate_app_update_configuration(app, "1tuz/LokalBot")

    def test_checked_in_appcast_feed_does_not_point_to_upstream(self):
        info = plistlib.loads((ROOT / "LokalBot/Info.plist").read_bytes())
        expected = "https://github.com/1tuz/LokalBot/releases/latest/download/appcast.xml"
        self.assertEqual(info["SUFeedURL"], expected)
        self.assertNotIn("stevyhacker/lokalbot", info["SUFeedURL"])
        public_key = info["SUPublicEDKey"]
        self.assertNotEqual(public_key, appcast.SPARKLE_KEY_PLACEHOLDER)
        self.assertEqual(len(base64.b64decode(public_key, validate=True)), 32)
        project = (ROOT / "project.yml").read_text(encoding="utf-8")
        project_key = re.search(r"^\s+SUPublicEDKey:\s*([^\s#]+)", project, re.MULTILINE)
        self.assertTrue(project_key and project_key[1] == public_key)
        update_source = (ROOT / "LinuxWindows/crates/lokalbot-update/src/lib.rs").read_text(encoding="utf-8")
        embedded_key = re.search(r'^pub const PUBLIC_KEY: &str = "([^"]+)";', update_source, re.MULTILINE)
        self.assertTrue(embedded_key and embedded_key[1] == public_key)


if __name__ == "__main__":
    unittest.main()
