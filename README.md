# BigTime Font

Standalone RootHide/rootless lock-screen typography tweak derived as a clean implementation from the supplied BigTime package and reconstruction notes. It keeps the live system clock label and the font selected by iOS; there is no bundled font, import UI, replacement text layer, wallpaper/glass capture, Metal renderer, or backboardd component.

## Current behavior

- Adjusts only `UILabel` / `_UIAnimatingLabel` clock instances in SpringBoard. The observed modern hierarchy is scanned from `CSProminentTimeView` on its window/layout lifecycle callbacks; `_UIAnimatingLabel` is explicitly recognized even if it does not inherit from `UILabel`. The legacy `SBFLockScreenDateView` path additionally requires its `_timeLabel` subtree, so unrelated date labels are not selected.
- Starts at **1.00×** so the system's current font is unchanged until the user adjusts it. The size control scales the existing `UIFontDescriptor`, rather than choosing an unrelated face.
- Queries the active clock font's CoreText variation axes. Settings rows are generated only for axes the active font reports; labels use the axis names and their actual bounds/default values. Fonts with no axes still have the size control.
- Tracks each label's unmodified system font, avoiding cumulative scaling when UIKit updates the label. A settings notification reapplies values without replacing the label or drawing an overlay.
- Packages independent arm64/rootless and arm64e/RootHide debs. GitHub Actions is `workflow_dispatch` only; pushing source does not start a build.

## Build

Run `python3 Tools/check.py` for source/metadata assertions and `python3 Tools/test-verifier.py` for pure-Python verifier regression tests. All three package-registration plists are strictly parsed. The tweak and preference sources have passed `-Wall -Wextra -Werror -fsyntax-only` for arm64 and arm64e against the iPhoneOS 16.5 SDK; this is not a link, package, or device test. A real device package build uses the pinned Theos and SDK in the manual GitHub workflow. Both architectures must be built and verified before installation. The 0.1.0-3 package was built and structurally verified, but package verification is not proof that its runtime hook works. This revision's device behavior remains unverified.

## Scope and validation notes

The runtime font-axis list depends on the actual font descriptor supplied by the installed iOS version. Axis sliders are not shown until SpringBoard has observed the lock-screen time font. The implementation does not yet alter label frames or lock-screen layout; very large sizes may therefore be constrained by the system label's existing layout. Confirm visual fit and whether the host class ancestry matches the target iOS release on-device before calling the feature production-ready.
