#!/usr/bin/env python3
"""Pure-Python verifier regressions; synthetic fixtures are NOT device packages."""
import importlib.util
import struct
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("verifier", ROOT / "Tools/verify-packages.py")
v = importlib.util.module_from_spec(spec)
spec.loader.exec_module(v)


def thin(subtype=0, signed=True):
    signature = b"test-fixture-only"
    header = struct.pack("<8I", 0xFEEDFACF, v.CPU_TYPE_ARM64, subtype, 6, 1, 16, 0, 0)
    command = struct.pack("<4I", v.LC_CODE_SIGNATURE, 16, 48, len(signature) if signed else 0)
    return header + command + signature


class VerifierTests(unittest.TestCase):
    def test_architecture_and_signature_bounds(self):
        with tempfile.TemporaryDirectory() as tmp:
            p = Path(tmp) / "fixture"
            for subtype in (v.ARM64_ALL, v.ARM64E_ABI):
                p.write_bytes(thin(subtype))
                self.assertEqual(v.slice_headers(p)[0][:2], (v.CPU_TYPE_ARM64, subtype))
                self.assertEqual(v.load_commands(p), (True, None))
            p.write_bytes(thin(signed=False))
            self.assertEqual(v.load_commands(p), (False, None))

    def test_truncated_header_fails_closed(self):
        with self.assertRaises(SystemExit):
            v.macho_header(b"\xcf\xfa\xed\xfe")

    def test_malformed_load_command_fails_closed(self):
        with tempfile.TemporaryDirectory() as tmp:
            p = Path(tmp) / "fixture"
            data = bytearray(thin())
            struct.pack_into("<I", data, 36, 4)
            p.write_bytes(data)
            with self.assertRaises(SystemExit):
                v.load_commands(p)

    def test_rejects_other_project_identity(self):
        class Result:
            stdout = "com.axs.bigtime"
        with patch.object(v, "command", return_value=Result()):
            with self.assertRaisesRegex(SystemExit, "unexpected Package identity"):
                v.verify_package(Path("fixture_iphoneos-arm64.deb"),
                                 "iphoneos-arm64", 0, "rootless", Path("var/jb"))

    def test_package_dylib_discovery_and_metadata(self):
        # Fake only extraction/signing boundaries. Exercise the real verifier's
        # path discovery, metadata checks and required-file checks.
        with tempfile.TemporaryDirectory() as tmp:
            deb = Path(tmp) / "com.ning.bigtimefont_0.1.0-2_iphoneos-arm64.deb"
            def fake_command(args, **kwargs):
                class Result:
                    stdout = ""
                result = Result()
                if args[:2] == ["dpkg-deb", "-f"]:
                    result.stdout = {"Architecture": "iphoneos-arm64", "Package": "com.ning.bigtimefont", "Version": "0.1.0-2"}[args[-1]]
                elif args[:2] == ["dpkg-deb", "-x"]:
                    root = Path(args[-1]) / "var/jb/Library"
                    dynamic = root / "MobileSubstrate/DynamicLibraries"
                    dynamic.mkdir(parents=True)
                    (dynamic / "BigTimeFont.dylib").write_bytes(b"fixture")
                    bundle = root / "PreferenceBundles/BigTimeFontPrefs.bundle"
                    bundle.mkdir(parents=True)
                    (bundle / "Info.plist").write_bytes((ROOT / "prefs/Resources/Info.plist").read_bytes())
                    (bundle / "BigTimeFontPrefs").write_bytes(b"fixture")
                elif args[0] == "strings":
                    result.stdout = "BTFRootListController\n"
                else:
                    self.fail("unexpected command: " + repr(args))
                return result
            import plistlib
            with patch.object(v, "command", side_effect=fake_command), \
                 patch.object(v, "plist", side_effect=lambda p: plistlib.loads(p.read_bytes())), \
                 patch.object(v, "verify_macho") as macho, \
                 patch.object(v, "verify_filters") as filters:
                self.assertEqual(v.verify_package(deb, "iphoneos-arm64", 0, "rootless", Path("var/jb")),
                                 ("com.ning.bigtimefont", "0.1.0-2"))
                self.assertEqual(macho.call_count, 2)
                filters.assert_called_once()


if __name__ == "__main__":
    unittest.main(verbosity=2)
