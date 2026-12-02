#!/usr/bin/env python3
"""Validate the two independently built BigTime Debian packages on macOS CI."""
from __future__ import annotations

import argparse
import plistlib
import struct
import subprocess
import tempfile
from pathlib import Path

CPU_TYPE_ARM64 = 0x0100000C
ARM64_ALL = 0x00000000
ARM64E_ABI = 0x80000002
LC_CODE_SIGNATURE = 0x1D
LC_ID_DYLIB = 0x0D


def fail(message: str) -> None:
    raise SystemExit(f"ERROR: {message}")


def command(args: list[str], *, capture: bool = True) -> subprocess.CompletedProcess:
    try:
        return subprocess.run(args, check=True, text=True, capture_output=capture)
    except FileNotFoundError:
        fail(f"required command not found: {args[0]}")
    except subprocess.CalledProcessError as exc:
        detail = (exc.stderr or exc.stdout or "").strip()
        fail(f"command failed ({' '.join(args)}): {detail}")


def plist(path: Path) -> dict:
    # plutil handles both XML and Theos' OpenStep-style tweak filters.
    xml = command(["plutil", "-convert", "xml1", "-o", "-", str(path)]).stdout
    try:
        value = plistlib.loads(xml.encode())
    except Exception as exc:
        fail(f"invalid plist {path}: {exc}")
    if not isinstance(value, dict):
        fail(f"plist root is not a dictionary: {path}")
    return value


def macho_header(data: bytes, offset: int = 0) -> tuple[int, int, int, int, int, int]:
    if len(data) < offset + 32:
        fail("truncated Mach-O header")
    magic = data[offset:offset + 4]
    if magic == b"\xcf\xfa\xed\xfe":
        endian = "<"
    elif magic == b"\xfe\xed\xfa\xcf":
        endian = ">"
    else:
        fail("binary is not a 64-bit Mach-O slice")
    _, cputype, subtype, filetype, ncmds, sizeofcmds, _ = struct.unpack_from(endian + "IiiIIII", data, offset)
    return cputype & 0xFFFFFFFF, subtype & 0xFFFFFFFF, filetype, ncmds, sizeofcmds, 32


def slice_headers(path: Path) -> list[tuple[int, int, int, int, int, int]]:
    data = path.read_bytes()
    if len(data) < 4:
        fail(f"empty or truncated binary: {path}")
    magic = struct.unpack_from(">I", data)[0]
    if magic in (0xCAFEBABE, 0xCAFEBABF):
        if len(data) < 8:
            fail(f"truncated fat header: {path}")
        count = struct.unpack_from(">I", data, 4)[0]
        if count != 1:
            fail(f"expected exactly one architecture slice in {path}, got {count}")
        if magic == 0xCAFEBABE:
            _, _, offset, size, _ = struct.unpack_from(">iiIII", data, 8)
        else:
            _, _, offset, size, _ = struct.unpack_from(">iiQQI", data, 8)
        if offset + size > len(data):
            fail(f"fat slice exceeds file bounds: {path}")
        return [macho_header(data, offset)]
    return [macho_header(data)]


def load_commands(path: Path) -> tuple[bool, str | None]:
    data = path.read_bytes()
    _, _, _, ncmds, sizeofcmds, header_size = macho_header(data)
    cursor = header_size
    end = cursor + sizeofcmds
    has_signature = False
    install_name = None
    for _ in range(ncmds):
        if cursor + 8 > end:
            fail(f"malformed load commands in {path}")
        cmd, cmdsize = struct.unpack_from("<II", data, cursor)
        if cmdsize < 8 or cursor + cmdsize > end:
            fail(f"invalid load command size in {path}")
        if cmd == LC_CODE_SIGNATURE:
            _, _, dataoff, datasize = struct.unpack_from("<IIII", data, cursor)
            has_signature = datasize > 0 and dataoff + datasize <= len(data)
        elif cmd == LC_ID_DYLIB:
            name_offset = struct.unpack_from("<I", data, cursor + 8)[0]
            start = cursor + name_offset
            install_name = data[start:data.index(b"\0", start)].decode("utf-8", "replace")
        cursor += cmdsize
    return has_signature, install_name


def verify_signature(path: Path) -> None:
    signed, _ = load_commands(path)
    if not signed:
        fail(f"missing or out-of-bounds LC_CODE_SIGNATURE: {path}")
    # Xcode's codesign performs CodeDirectory/page-hash verification for the
    # ad-hoc ldid signatures Theos emits for device (non-simulator) targets.
    command(["codesign", "--verify", "--strict", "--verbose=2", str(path)], capture=False)


def verify_macho(path: Path, expected_subtype: int, is_dylib: bool, scheme: str) -> None:
    headers = slice_headers(path)
    if len(headers) != 1:
        fail(f"expected one Mach-O slice in {path}")
    cputype, subtype, _filetype, _ncmds, _sizeofcmds, _header_size = headers[0]
    if cputype != CPU_TYPE_ARM64 or subtype != expected_subtype:
        fail(f"wrong Mach-O CPU/subtype in {path}: cpu=0x{cputype:08x}, subtype=0x{subtype:08x}")
    verify_signature(path)
    if is_dylib:
        _, install_name = load_commands(path)
        if not install_name:
            fail(f"dylib has no LC_ID_DYLIB install_name: {path}")
        if scheme == "rootless" and not install_name.startswith("@rpath/"):
            fail(f"rootless dylib has unexpected install_name {install_name!r}: {path}")
        if scheme == "roothide" and not install_name.startswith(
            "@loader_path/.jbroot/Library/MobileSubstrate/DynamicLibraries/"
        ):
            fail(f"RootHide dylib lacks the RootHide .jbroot install_name: {install_name!r}")


def verify_filters(root: Path, payload_prefix: Path) -> None:
    dynamic = root / payload_prefix / "Library/MobileSubstrate/DynamicLibraries"
    checks = {
        "BigTimeFont.plist": "com.apple.springboard",
    }
    for filename, target in checks.items():
        path = dynamic / filename
        if not path.is_file():
            fail(f"missing tweak filter: {path}")
        data = plist(path)
        filter_dict = data.get("Filter")
        bundles = filter_dict.get("Bundles") if isinstance(filter_dict, dict) else None
        if not isinstance(bundles, (list, tuple)) or target not in bundles:
            fail(f"filter {path} does not target {target}")

    loader = root / payload_prefix / "Library/PreferenceLoader/Preferences/BigTimeFontPrefs.plist"
    if not loader.is_file():
        fail(f"missing PreferenceLoader registration: {loader}")
    entry = plist(loader).get("entry", {})
    if not isinstance(entry, dict) or entry.get("bundle") != "BigTimeFontPrefs" or entry.get("detail") != "BTFRootListController" or entry.get("isController") is not True:
        fail(f"PreferenceLoader registration does not resolve BigTimeFontPrefs/BTFRootListController: {loader}")


def verify_package(deb: Path, expected_arch: str, subtype: int, scheme: str, payload_prefix: Path) -> tuple[str, str]:
    arch = command(["dpkg-deb", "-f", str(deb), "Architecture"]).stdout.strip()
    package = command(["dpkg-deb", "-f", str(deb), "Package"]).stdout.strip()
    version = command(["dpkg-deb", "-f", str(deb), "Version"]).stdout.strip()
    if package != "com.ning.bigtimefont":
        fail(f"unexpected Package identity {package!r} in {deb.name}")
    if arch != expected_arch:
        fail(f"{deb.name} metadata Architecture={arch}, expected {expected_arch}")
    if not deb.name.endswith(f"_{expected_arch}.deb"):
        fail(f"package filename does not match Architecture {expected_arch}: {deb.name}")

    with tempfile.TemporaryDirectory(prefix="bigtime-deb-") as temp:
        root = Path(temp)
        command(["dpkg-deb", "-x", str(deb), str(root)], capture=False)
        if payload_prefix.parts and not (root / payload_prefix).is_dir():
            fail(f"missing expected {scheme} payload prefix {payload_prefix} in {deb.name}")
        if scheme == "roothide" and (root / "var/jb").exists():
            fail(f"RootHide package was incorrectly staged under /var/jb: {deb.name}")

        dynamic = root / payload_prefix / "Library/MobileSubstrate/DynamicLibraries"
        dylibs = sorted(dynamic.glob("*.dylib"))
        expected_dylibs = {"BigTimeFont.dylib"}
        if {p.name for p in dylibs} != expected_dylibs:
            fail(f"unexpected/incomplete tweak dylibs in {deb.name}: {[p.name for p in dylibs]}")
        for path in dylibs:
            verify_macho(path, subtype, True, scheme)

        prefs_bundle = root / payload_prefix / "Library/PreferenceBundles/BigTimeFontPrefs.bundle"
        info_path = prefs_bundle / "Info.plist"
        if not info_path.is_file():
            fail(f"missing preference bundle Info.plist: {info_path}")
        info = plist(info_path)
        if info.get("CFBundlePackageType") != "BNDL":
            fail("BigTimeFontPrefs Info.plist must declare CFBundlePackageType=BNDL")
        if info.get("CFBundleExecutable") != "BigTimeFontPrefs":
            fail("BigTimeFontPrefs Info.plist has the wrong CFBundleExecutable")
        if info.get("CFBundleIdentifier") != "com.ning.bigtimefont.prefs":
            fail("BigTimeFontPrefs Info.plist has the wrong CFBundleIdentifier")
        if info.get("NSPrincipalClass") != "BTFRootListController":
            fail("BigTimeFontPrefs Info.plist NSPrincipalClass must be BTFRootListController")
        prefs_binary = prefs_bundle / info["CFBundleExecutable"]
        if not prefs_binary.is_file():
            fail(f"missing preference bundle executable: {prefs_binary}")
        verify_macho(prefs_binary, subtype, False, scheme)
        strings = command(["strings", "-a", str(prefs_binary)]).stdout.splitlines()
        if "BTFRootListController" not in strings:
            fail("preference bundle executable does not contain BTFRootListController")
        verify_filters(root, payload_prefix)

    print(f"PASS {deb.name}: {arch}, subtype 0x{subtype:08x}, {scheme}, signed tweak+prefs, filters+Info")
    return package, version


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--packages", type=Path, default=Path("dist"))
    args = parser.parse_args()
    package_dir = args.packages.resolve()
    if not package_dir.is_dir():
        fail(f"package directory not found: {package_dir}")
    debs = sorted(package_dir.glob("*.deb"))
    if len(debs) != 2:
        fail(f"expected exactly two separate .deb packages, found {len(debs)}")

    expected = {
        "iphoneos-arm64": (ARM64_ALL, "rootless", Path("var/jb")),
        "iphoneos-arm64e": (ARM64E_ABI, "roothide", Path(".")),
    }
    seen: set[str] = set()
    identities = []
    for deb in debs:
        arch = command(["dpkg-deb", "-f", str(deb), "Architecture"]).stdout.strip()
        if arch not in expected or arch in seen:
            fail(f"unexpected or duplicate package architecture {arch!r} in {deb.name}")
        seen.add(arch)
        subtype, scheme, prefix = expected[arch]
        identities.append(verify_package(deb, arch, subtype, scheme, prefix))
    if seen != set(expected):
        fail(f"missing required package architectures: {set(expected) - seen}")
    if identities[0] != identities[1]:
        fail("the two architecture packages have mismatched Package/Version metadata")
    print("PASS: separate arm64 rootless and arm64e RootHide packages verified")


if __name__ == "__main__":
    main()
