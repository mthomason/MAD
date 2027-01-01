# GNUstepCompat

Shared GNUstep compatibility shims for MAD's two headless builds (Linux and
Windows). **Apple targets never compile anything in this directory.**

## Layout

| Directory | Compiled by | Contents |
|---|---|---|
| `Common/` | both headless builds | C header shims (`CoreGraphics/`, `CoreFoundation/`, `UIKit/`, `objc/`, `TargetConditionals.h`), the shared Objective-C compatibility categories, and the shared prelude `MADCompatCommon.h` |
| `Linux/` | Linux only | small overlay: `MADCompat.h` (includes `MADCompatCommon.h`, adds the NSData options/error reader and byte-order helpers) and `NSData+ReadingOptions.{h,m}` for gnustep-base 1.31.1 |
| `Windows/` | Windows only | small overlay: `MADCompat.h`, the C/POSIX header shims, and `MADCompatPath.h` (UTF-8 to wide path conversion) |

`sources.txt` is the single implementation inventory read by both
`Linux/CMakeLists.txt` and `Windows/Engine/build.ps1`. The Windows build
fingerprints the inventory and compat files so a moved or edited shim cannot
reuse a stale cached object.

## Checking

```sh
python3 -I scripts/dev/check_gnustep_compat.py
python3 -I scripts/dev/check_gnustep_compat_test.py
```

The checker verifies that every `.m` file is registered exactly once in the
matching section, that no category or method is registered twice, that each
import resolves for the platforms compiling it, that the prelude imports every
common category, that the retired shims and legacy `Linux/Compat` /
`Windows/Engine/Compat` directories stay gone, and that Apple project files
never reference this tree.
