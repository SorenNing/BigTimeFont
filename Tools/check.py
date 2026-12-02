#!/usr/bin/env python3
from pathlib import Path
import plistlib
import re

ROOT = Path(__file__).resolve().parents[1]

def require(condition, message):
    if not condition:
        raise SystemExit("FAIL: " + message)

source = (ROOT / "Tweak.xm").read_text()
controller = (ROOT / "prefs/BTFRootListController.m").read_text()
makefile = (ROOT / "Makefile").read_text()
package = (ROOT / "control").read_text()
workflow = (ROOT / ".github/workflows/build.yml").read_text()

for token in ("CTFontCopyVariationAxes", "CTFontCopyVariation", "kCTFontVariationAttribute",
              "CSProminentTimeView", "SBFLockScreenDateView", "SizeScale",
              "com.ning.bigtimefont/reload"):
    require(token in source, f"missing runtime font feature: {token}")
require("AxsAdjustedFont" in source and "fontWithDescriptor" in source,
        "font adjustment must keep UIKit's original font descriptor")
require("AxsApplyBaseFont" in source and "kBaseFontKey" in source,
        "base-font tracking must prevent cumulative scaling")
require("AxsInstallTimeHostHooks" in source and "AxsInstallTimeHostHooks();" in source,
        "lock-screen host lifecycle hooks must be installed during SpringBoard initialization")
require('"CSProminentTimeView"' in source and '"SBFLockScreenDateView"' in source and
        "AxsApplyLabelsInTimeHost" in source,
        "host scans must cover the observed modern and legacy lock-screen time containers")
require('objc_getClass("_UIAnimatingLabel")' in source and
        "AxsIsSupportedClockLabel" in source and "clock-label-match" in source,
        "private animated clock labels must be explicitly recognized and diagnosable")
require("gOrigViewDidMoveToWindow" not in source and 'objc_getClass("UIView")' not in source,
        "do not hook didMoveToWindow globally across all SpringBoard views")
require("BigTimeFont.DiscoveredAxes" in controller,
        "settings must read runtime-discovered axes")
require("AxsClockGlassView" not in source and "AxsClockBackdropView" not in source,
        "standalone tweak must not use the original overlay renderer")
require(not re.search(r"Metal|MetalKit|backboardd|AxsLiveBackdrop|GlassView", makefile, re.I),
        "build must not link glass or backboardd rendering")
require("com.ning.bigtimefont" in package and "BigTimeFont-debs" in workflow,
        "package and manual workflow must identify the standalone tweak")
require("workflow_dispatch:" in workflow and "push:" not in workflow,
        "CI must remain manual-dispatch only")

for rel in ("prefs/Resources/Info.plist",):
    with (ROOT / rel).open("rb") as stream:
        plist = plistlib.load(stream)
    require(plist.get("NSPrincipalClass") == "BTFRootListController", f"bad principal class in {rel}")

for rel in ("layout/Library/MobileSubstrate/DynamicLibraries/BigTimeFont.plist",
            "layout/Library/PreferenceLoader/Preferences/BigTimeFontPrefs.plist"):
    text = (ROOT / rel).read_text()
    require("com.apple.springboard" in text or "BTFRootListController" in text,
            f"unexpected/missing package registration in {rel}")

slider = (ROOT / "prefs/BTFSliderCell.m").read_text()
verify = (ROOT / "Tools/verify-packages.py").read_text()
require("$(THEOS_MAKE_PATH)/tweak.mk" in makefile, "missing tweak build rules")
require("specifier.target" in slider and "self.handler =" in slider,
        "custom slider must connect to its preference handler")
require("scanDouble:&value" in controller and "isfinite(value)" in controller,
        "numeric entry must reject invalid or non-finite values")
require('forKey:@"_specifiers"' in controller and "cachedSpecifiers" not in controller,
        "settings must use the framework specifier cache without direct ivar linking")
require("gFontMutationDepth" in source and "AxsClearAttributedState" in source,
        "font updates must guard reentry and stale attributed text")
require("AxsLabelSetText" in source and "AxsAnimatingLabelSetText" in source,
        "plain clock text updates must invalidate cached attributed text")
axis_loop = source.split("for (NSDictionary *axis in (__bridge NSArray *)axes)", 1)[1].split("CFRelease(axes)", 1)[0]
for key in ("Identifier", "MinimumValue", "MaximumValue"):
    require("kCTFontVariationAxis" + key + "Key" in axis_loop,
            "raw CoreText axis dictionaries must use CoreText keys: " + key)
require('axis[@"id"]' not in axis_loop, "raw CoreText axis must not use serialized UI keys")
require('dylibs = sorted(dynamic.glob("*.dylib"))' in verify,
        "package verification must initialize its dylib collection")
require("Author: Ning&Axs" in package, "preserve the original author attribution")
root_filter = ROOT / "BigTimeFont.plist"
layout_filter = ROOT / "layout/Library/MobileSubstrate/DynamicLibraries/BigTimeFont.plist"
require(root_filter.is_file(), "Theos requires BigTimeFont.plist at project root for tweak staging")
require(root_filter.read_bytes() == layout_filter.read_bytes(),
        "root tweak filter must match the installed layout filter")
with root_filter.open("rb") as stream:
    root_filter_data = plistlib.load(stream)
require(root_filter_data.get("Filter", {}).get("Bundles") == ["com.apple.springboard"],
        "root tweak filter must target only SpringBoard")

for rel in ("layout/Library/MobileSubstrate/DynamicLibraries/BigTimeFont.plist",
            "layout/Library/PreferenceLoader/Preferences/BigTimeFontPrefs.plist"):
    with (ROOT / rel).open("rb") as stream:
        data = plistlib.load(stream)
    if "MobileSubstrate" in rel:
        require(data.get("Filter", {}).get("Bundles") == ["com.apple.springboard"],
                "filter must target only SpringBoard")
    else:
        entry = data.get("entry", {})
        require(entry.get("bundle") == "BigTimeFontPrefs" and
                entry.get("detail") == "BTFRootListController" and
                entry.get("isController") is True, "incorrect settings registration")
print("PASS: native-font source and regression assertions, strict plist parsing, manual CI, build rules, slider wiring, and standalone metadata")
