"""Phase 2.3 regression: the signing patch must apply to the Flutter
3.35.7 KTS template (signingConfigs.getByName("debug")) and must fail
loudly instead of silently shipping a debug-signed release."""
import importlib.util
import pathlib
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]

KTS_3357 = '''
android {
    namespace = "com.example.app"
    defaultConfig {
        applicationId = "com.example.app"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
    }
    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}
'''

KTS_NO_SIGNING = KTS_3357.replace(
    'signingConfig = signingConfigs.getByName("debug")', '')


def load_module(root: pathlib.Path):
    spec = importlib.util.spec_from_file_location(
        "apply_overlays", ROOT / "scripts" / "apply_overlays.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    mod.ROOT = root
    return mod


class SigningPatchTests(unittest.TestCase):
    def run_patch(self, gradle_text: str) -> str:
        with tempfile.TemporaryDirectory() as td:
            root = pathlib.Path(td)
            app = root / "android" / "app"
            app.mkdir(parents=True)
            (app / "build.gradle.kts").write_text(gradle_text)
            mod = load_module(root)
            mod.patch_android_gradle()
            return (app / "build.gradle.kts").read_text()

    def test_kts_getbyname_form_is_patched(self):
        out = self.run_patch(KTS_3357)
        self.assertIn('signingConfigs.findByName("release")', out)
        self.assertIn("ANDROID_KEYSTORE_PATH", out)
        self.assertIn("minSdk = 24", out)
        self.assertIn('applicationId = "pm.dnschanger.nimbus"', out)

    def test_missing_signing_line_fails_loudly(self):
        with self.assertRaises(SystemExit):
            self.run_patch(KTS_NO_SIGNING)


if __name__ == "__main__":
    unittest.main()


class XrayPinConsistencyTests(unittest.TestCase):
    def test_xray_pin_agrees_everywhere(self):
        import json
        import re
        pins = json.loads((ROOT / "scripts/pins.json").read_text())
        fetch = (ROOT / "scripts/fetch_cores.sh").read_text()
        m = re.search(r'XRAY_TAG="\$\{XRAY_TAG:-([^}]+)\}"', fetch)
        self.assertIsNotNone(m)
        self.assertEqual(m.group(1), pins["xray"])
