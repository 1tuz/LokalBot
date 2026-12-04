import subprocess
import json
import os
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
INSTALLER = ROOT / "Scripts" / "install.sh"


class ReleaseInstallerTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        source = INSTALLER.read_text()
        cls.metadata_program = source.split("<<'RUBY'\n", 1)[1].split("\nRUBY\n)", 1)[0]

    def run_installer(self, *args):
        return subprocess.run(
            ["bash", str(INSTALLER), *args],
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            check=False,
        )

    def select_release_asset(self, release):
        with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8") as fixture:
            json.dump(release, fixture)
            fixture.flush()
            env = os.environ | {"LOKALBOT_RELEASE_REPOSITORY": "owner/fork"}
            return subprocess.run(
                ["ruby", "-", fixture.name],
                input=self.metadata_program,
                text=True,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                env=env,
                check=False,
            )

    def release_fixture(self):
        return {
            "tag_name": "v1.2.3",
            "draft": False,
            "prerelease": False,
            "assets": [
                {
                    "name": "LokalBot-1.2.3-macos-arm64.dmg",
                    "digest": "sha256:" + "a" * 64,
                    "browser_download_url": "https://github.com/owner/fork/releases/download/v1.2.3/LokalBot-1.2.3-macos-arm64.dmg",
                }
            ],
        }

    def test_shell_syntax(self):
        result = subprocess.run(["bash", "-n", str(INSTALLER)], check=False)
        self.assertEqual(result.returncode, 0)

    def test_help_documents_options_without_network(self):
        result = self.run_installer("--help")
        self.assertEqual(result.returncode, 0)
        self.assertIn("--repository OWNER/REPO", result.stdout)
        self.assertIn("--tag vVERSION", result.stdout)

    def test_rejects_invalid_repository_before_platform_or_network_checks(self):
        result = self.run_installer("--repository", "https://example.invalid/repo")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("invalid repository", result.stderr)

    def test_rejects_invalid_tag_before_platform_or_network_checks(self):
        result = self.run_installer("--tag", "../latest")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("invalid release tag", result.stderr)

    def test_fails_closed_until_fork_team_id_is_pinned_in_script(self):
        result = self.run_installer()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("pin the fork's 10-character Developer ID Team ID", result.stderr)
        self.assertNotIn("LOKALBOT_TEAM_ID", INSTALLER.read_text())

    def test_install_contract_checks_digest_signature_and_installed_requirement(self):
        source = INSTALLER.read_text()
        self.assertIn('asset["digest"]', source)
        self.assertIn("shasum -a 256 --check", source)
        self.assertIn("codesign --verify --deep --strict", source)
        self.assertIn("spctl --assess --type execute", source)
        self.assertIn('codesign --verify --test-requirement="=$installed_requirement"', source)
        self.assertIn("installer never uses sudo", source)
        self.assertIn('EXPECTED_TEAM_ID="REPLACE_WITH_FORK_TEAM_ID"', source)
        self.assertNotIn("xattr -d", source)

    def test_release_metadata_selects_versioned_asset_for_the_fork(self):
        result = self.select_release_asset(self.release_fixture())
        self.assertEqual(result.returncode, 0, result.stderr)
        fields = result.stdout.strip().split("\t")
        self.assertEqual(fields[0], "v1.2.3")
        self.assertEqual(fields[1], "LokalBot-1.2.3-macos-arm64.dmg")
        self.assertEqual(fields[2], "a" * 64)
        self.assertTrue(fields[3].startswith("https://github.com/owner/fork/"))

    def test_release_metadata_rejects_prerelease(self):
        release = self.release_fixture()
        release["prerelease"] = True
        result = self.select_release_asset(release)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("draft or prerelease", result.stderr)

    def test_release_metadata_requires_sha256_digest(self):
        release = self.release_fixture()
        release["assets"][0]["digest"] = None
        result = self.select_release_asset(release)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("no SHA-256 digest", result.stderr)

    def test_release_metadata_rejects_ambiguous_dmg_assets(self):
        release = self.release_fixture()
        release["assets"].append(release["assets"][0].copy())
        result = self.select_release_asset(release)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("exactly one", result.stderr)

    def test_release_metadata_rejects_asset_from_another_repository(self):
        release = self.release_fixture()
        release["assets"][0]["browser_download_url"] = "https://github.com/other/repo/releases/download/v1.2.3/file.dmg"
        result = self.select_release_asset(release)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("does not belong", result.stderr)


if __name__ == "__main__":
    unittest.main()
