"""Static checks for the fork's ad hoc Sparkle release workflow."""

from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]
WORKFLOW = (ROOT / ".github/workflows/release.yml").read_text(encoding="utf-8")


def step(name: str) -> str:
    marker = f"      - name: {name}\n"
    start = WORKFLOW.index(marker)
    end = WORKFLOW.find("\n      - name: ", start + len(marker))
    return WORKFLOW[start:end if end >= 0 else None]


class ReleaseSigningBoundaryTests(unittest.TestCase):
    def test_archive_and_export_use_hardened_runtime_ad_hoc_signing(self):
        archive = step("Archive hardened runtime app ad hoc")
        stage = step("Stage and verify ad hoc app signature")
        self.assertIn("ENABLE_HARDENED_RUNTIME=YES", archive)
        self.assertIn('CODE_SIGN_IDENTITY="-"', archive)
        self.assertNotIn("DEVELOPMENT_TEAM", archive)
        self.assertIn("Scripts/build/sign-adhoc-app.sh", stage)
        signer = (ROOT / "Scripts/build/sign-adhoc-app.sh").read_text(encoding="utf-8")
        self.assertIn("--preserve-metadata=entitlements", signer)
        self.assertIn("Downloader.xpc", signer)
        self.assertIn("com.apple.security.cs.disable-library-validation", signer)
        self.assertNotIn("--force --deep", signer)
        self.assertIn("codesign --verify --deep --strict", stage)
        self.assertIn('[[ "$team_identifier" != "not set" ]]' , stage)
        self.assertNotIn("xcodebuild -exportArchive", stage)

    def test_only_sparkle_private_key_is_required_for_macos_release(self):
        secrets = step("Validate Sparkle signing secret")
        self.assertIn("SPARKLE_PRIVATE_KEY", secrets)
        for forbidden in ("MACOS_CERTIFICATE", "NOTARY_APPLE_ID", "NOTARY_APPLE_PWD", "KEYCHAIN_PWD"):
            self.assertNotIn(forbidden, WORKFLOW)

    def test_release_has_no_developer_id_or_notarization_steps(self):
        for forbidden in ("Developer ID Application", "notarytool", "stapler", "--timestamp"):
            self.assertNotIn(forbidden, WORKFLOW)
        self.assertIn("hdiutil verify build/LokalBot.dmg", step("Verify ad hoc app and DMG"))

    def test_sparkle_signature_and_appcast_are_generated_after_packaging(self):
        packaged = WORKFLOW.index("Build styled DMG")
        verify = WORKFLOW.index("Verify ad hoc app and DMG")
        fetch = WORKFLOW.index("Fetch Sparkle sign_update")
        appcast = WORKFLOW.index("Sparkle-sign + generate appcast")
        publish = WORKFLOW.index("Publish GitHub Release")
        self.assertLess(packaged, verify)
        self.assertLess(verify, fetch)
        self.assertLess(fetch, appcast)
        self.assertLess(appcast, publish)
        self.assertIn("--ed-key-file \"$key_file\"", step("Sparkle-sign + generate appcast"))


if __name__ == "__main__":
    unittest.main()
