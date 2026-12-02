#!/usr/bin/env bash
set -euo pipefail
[[ "$(uname -s)" == Darwin ]] || { echo "ERROR: production packaging requires macOS/Xcode" >&2; exit 1; }

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
: "${THEOS:?THEOS must point to the cloned roothide/theos checkout}"
[[ -x "$THEOS/bin/make" || -d "$THEOS/makefiles" ]] || { echo "ERROR: invalid THEOS directory: $THEOS" >&2; exit 1; }
command -v make >/dev/null
command -v dpkg-deb >/dev/null

cd "$ROOT"
rm -rf packages dist
mkdir -p dist

# Theos' bundled ldid can emit a CodeDirectory that Apple's codesign verifier
# classifies as unsigned. Re-sign the final package payload
# with Apple's ad-hoc signer, then rebuild the .deb before strict verification.
# This replaces only Mach-O signatures; package control metadata and payload
# paths/modes remain unchanged.
resign_package() {
  local deb="$1"
  local tmp root rebuilt expected_package expected_version expected_arch
  tmp="$(mktemp -d "${TMPDIR:-/tmp}/bigtime-resign.XXXXXX")"
  root="$tmp/root"
  rebuilt="$tmp/repacked.deb"
  expected_package="$(dpkg-deb -f "$deb" Package)"
  expected_version="$(dpkg-deb -f "$deb" Version)"
  expected_arch="$(dpkg-deb -f "$deb" Architecture)"
  dpkg-deb --raw-extract "$deb" "$root"

  local -a binaries=()
  local binary
  while IFS= read -r -d '' binary; do
    binaries+=("$binary")
  done < <(find "$root" -type f \
    \( -name '*.dylib' -o -path '*/BigTimeFontPrefs.bundle/BigTimeFontPrefs' \) -print0)
  if (( ${#binaries[@]} != 2 )); then
    echo "ERROR: expected one tweak dylib and the prefs executable; found ${#binaries[@]}" >&2
    printf '  %s\n' "${binaries[@]}" >&2
    rm -rf "$tmp"
    exit 1
  fi
  for binary in "${binaries[@]}"; do
    codesign --force --sign - --timestamp=none "$binary"
    codesign --verify --strict --verbose=2 "$binary"
  done

  dpkg-deb --build --root-owner-group "$root" "$rebuilt"
  [[ "$(dpkg-deb -f "$rebuilt" Package)" == "$expected_package" ]]
  [[ "$(dpkg-deb -f "$rebuilt" Version)" == "$expected_version" ]]
  [[ "$(dpkg-deb -f "$rebuilt" Architecture)" == "$expected_arch" ]]
  mv "$rebuilt" "$deb"
  rm -rf "$tmp"
  echo "Apple ad-hoc signatures verified and preserved in $(basename "$deb")"
}

build_one() {
  local scheme="$1" arch="$2" deb_arch="$3"
  local -a debs
  rm -rf packages
  make clean THEOS_PACKAGE_SCHEME="$scheme" ARCHS="$arch" SDKVERSION=16.5
  make package THEOS_PACKAGE_SCHEME="$scheme" ARCHS="$arch" SDKVERSION=16.5 FINALPACKAGE=1
  shopt -s nullglob
  debs=(packages/*.deb)
  shopt -u nullglob
  if (( ${#debs[@]} != 1 )); then
    echo "ERROR: $scheme/$arch must produce exactly one .deb; found ${#debs[@]}" >&2
    printf '  %s\n' "${debs[@]}" >&2
    exit 1
  fi
  local actual_arch
  actual_arch="$(dpkg-deb -f "${debs[0]}" Architecture)"
  if [[ "$actual_arch" != "$deb_arch" ]]; then
    echo "ERROR: $scheme package Architecture=$actual_arch; expected $deb_arch" >&2
    exit 1
  fi
  local output="$ROOT/dist/$(basename "${debs[0]}")"
  cp "${debs[0]}" "$output"
  resign_package "$output"
  echo "Built separate $scheme package: $(basename "$output")"
}

# Build each scheme from a clean tree: scheme-specific object files, install
# prefixes, package architecture, and dylib install_names must never mix.
build_one rootless arm64 iphoneos-arm64
build_one roothide arm64e iphoneos-arm64e
[[ "$(find dist -maxdepth 1 -type f -name '*.deb' | wc -l | tr -d ' ')" == 2 ]]
python3 Tools/verify-packages.py --packages dist
