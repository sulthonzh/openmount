#!/bin/bash
# Builds the OpenMount FinderSync extension (the "Refresh with
# OpenMount" Finder context menu) without Xcode: cross-compiles both
# architectures and lipo-merges them into one universal binary (the
# app itself ships universal since v0.5.0), assembles the .appex
# bundle, and ad-hoc signs with the sandbox entitlement (FinderSync
# extensions require App Sandbox ON; the main app stays unsandboxed).
#
# The extension communicates with the main app via
# DistributedNotificationCenter: no XPC, no App Groups, no shared files.
# The main app embeds the .appex inside its PlugIns directory.
#
# Minimum system version 13.0 matches the main app
# (LSMinimumSystemVersion in Packaging/Info.plist). The extension links
# as a plain MH_EXECUTE executable, exactly like every shipping
# FinderSync appex: codesign embeds the sandbox entitlement only into
# executables, and macOS only loads app-extension binaries that are
# true executables. (An earlier revision linked with
# -Xlinker -bundle -Xlinker -dylib to dodge a CLT SDK linking quirk;
# that produced an MH_BUNDLE that signed and verified cleanly while
# silently losing the entitlement - the appex then never loaded, which
# is how v0.6.0 shipped the Finder menu broken. The post-sign checks
# below now hard-fail on both regressions.)
set -euo pipefail
cd "$(dirname "$0")/.."

SDK="$(xcrun --show-sdk-path)"
# OM_BUNDLE_ID / OM_OUT_DIR (optional overrides, for downstream builds
# that invoke this script directly instead of through `make app`):
# OM_BUNDLE_ID replaces the bundle id that Brand.swift would supply
# (the appex id gains the .FinderSync suffix from the plist template),
# OM_OUT_DIR replaces the output directory. Unset, both keep the
# upstream defaults. Documented in FORKING.md.
OUT="${OM_OUT_DIR:-build/findersync}"
# An empty override already falls back to the default via the :- form;
# only a catastrophic value reaches the build as-is.
if [ "$OUT" = "/" ]; then
    echo "FATAL: OM_OUT_DIR must be a real output directory, not '/'" >&2
    exit 1
fi
APP="$OUT/OpenMountFinderSync.appex"
EXT_ID="${OM_BUNDLE_ID:-$(python3 scripts/brand.py value bundleIdentifier)}"
MIN_TARGET=13.0

rm -rf "$OUT"
mkdir -p "$APP/Contents/MacOS"

echo "==> Compiling the FinderSync extension (arm64 + x86_64)"
for ARCH in arm64 x86_64; do
    # -parse-as-library: the entry point is _NSExtensionMain, so this
    # file's top-level code never runs. Without the flag the compiler
    # takes the single file as that code, a file-level constant (the
    # log handle is one) is initialized by code that is never reached,
    # and the extension logs nothing. The test harness compiles the
    # file as a library and cannot see the difference, so
    # FinderSyncExtensionTests pins the flag on the line below.
    swiftc \
        -swift-version 5 \
        -parse-as-library \
        -target "${ARCH}-apple-macos${MIN_TARGET}" \
        -sdk "$SDK" \
        -framework FinderSync \
        -framework Foundation \
        -Xlinker -e -Xlinker _NSExtensionMain \
        -emit-executable \
        -o "$OUT/OpenMountFinderSync.${ARCH}" \
        Sources/OpenMountFinderSync/FinderSyncExtension.swift
done

echo "==> Lipo-merging into one universal binary"
lipo -create \
    -output "$APP/Contents/MacOS/OpenMountFinderSync" \
    "$OUT/OpenMountFinderSync.arm64" \
    "$OUT/OpenMountFinderSync.x86_64"
rm -f "$OUT/OpenMountFinderSync.arm64" "$OUT/OpenMountFinderSync.x86_64"

echo "==> Assembling the .appex bundle"
cp Packaging/findersync/Info.plist "$APP/Contents/Info.plist"
PLIST="$APP/Contents/Info.plist"
python3 -c "import re; t=open('$PLIST').read(); t=re.sub(r'\\\$\\(PRODUCT_BUNDLE_IDENTIFIER\\)', '$EXT_ID', t); open('$PLIST','w').write(t)"

echo "==> Ad-hoc signing with the sandbox entitlement"
codesign --force --sign - \
    --entitlements Packaging/findersync/entitlements.plist \
    "$APP"

echo "==> Verifying the appex can actually load"
# codesign silently drops --entitlements when signing an MH_BUNDLE binary:
# the call succeeds, codesign --verify passes, and the appex ships looking
# perfect while macOS never loads it (no process, no logs, no error).
# That is exactly how v0.6.0 shipped the Finder menu broken on every
# macOS version. A loadable FinderSync appex must, per architecture
# slice: be a true MH_EXECUTE executable, carry the App Sandbox
# entitlement, enter through LC_MAIN into _NSExtensionMain, and expose
# the exact principal class its plist names. All are asserted here.
ENTITLEMENTS="$(codesign -d --entitlements - "$APP" 2>/dev/null || true)"
if ! grep -q "com.apple.security.app-sandbox" <<<"$ENTITLEMENTS"; then
    echo "FATAL: the sandbox entitlement is missing from the appex signature" >&2
    echo "  codesign embeds entitlements only into MH_EXECUTE binaries." >&2
    echo "  Do not link the extension with -Xlinker -bundle -Xlinker -dylib." >&2
    exit 1
fi

BIN="$APP/Contents/MacOS/OpenMountFinderSync"

# `file` prints one line per architecture slice of a universal binary;
# grepping the whole output once would pass while a single slice is a
# bundle. Every shipped slice must be a true executable with a real
# LC_MAIN entry point (a missing LC_MAIN means the process exits 0
# before reaching _NSExtensionMain and pkd kills it with error 45).
FILE_OUT="$(file "$BIN")"
for ARCH in arm64 x86_64; do
    ARCH_LINE="$(grep "for architecture ${ARCH})" <<<"$FILE_OUT" || true)"
    if [ -z "$ARCH_LINE" ]; then
        echo "FATAL: the appex binary has no ${ARCH} slice" >&2
        exit 1
    fi
    if ! grep -q "executable" <<<"$ARCH_LINE"; then
        echo "FATAL: the appex ${ARCH} slice is not an executable (MH_EXECUTE)" >&2
        echo "  macOS only loads app extension slices that are true executables." >&2
        exit 1
    fi
    # Capture the tool output before matching: under pipefail, a pipe
    # into grep -q races SIGPIPE (grep exits at the first match while
    # the tool is still writing; the 141 propagates as a false FATAL).
    # The || true keeps a failing tool fail-closed: empty output never
    # matches. Same shape as the entitlements gate above.
    LOAD_COMMANDS="$(otool -arch "$ARCH" -l "$BIN" 2>/dev/null || true)"
    if ! grep -q "LC_MAIN" <<<"$LOAD_COMMANDS"; then
        echo "FATAL: the appex ${ARCH} slice has no LC_MAIN entry point" >&2
        echo "  The binary never enters _NSExtensionMain: it launches, exits" >&2
        echo "  0 immediately without registering its XPC service, and pkd" >&2
        echo "  kills it with 'Connection init failed at lookup' (error 45)." >&2
        exit 1
    fi
    UNDEFINED_SYMBOLS="$(nm -arch "$ARCH" -u "$BIN" 2>/dev/null || true)"
    if ! grep -q "_NSExtensionMain" <<<"$UNDEFINED_SYMBOLS"; then
        echo "FATAL: the appex ${ARCH} slice never boots the extension runtime" >&2
        echo "  Without _NSExtensionMain as the entry point the binary launches," >&2
        echo "  exits immediately without registering its XPC service, and pkd" >&2
        echo "  kills it with 'Connection init failed at lookup' (error 45)." >&2
        exit 1
    fi
done

# Cross-check the plist against the binary instead of hardcoding the
# principal class in two places: FinderSync resolves
# NSExtensionPrincipalClass with NSClassFromString before instantiating
# the class, so the plist name must match a real ObjC class symbol in
# the binary (a Swift class registers only under its @objc(...) name).
# CFBundleExecutable must match the binary actually shipped in MacOS/.
PLIST_EXECUTABLE="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$PLIST" 2>/dev/null || true)"
if [[ "$PLIST_EXECUTABLE" != "OpenMountFinderSync" ]]; then
    echo "FATAL: CFBundleExecutable in the appex plist is '${PLIST_EXECUTABLE}'" >&2
    echo "  but the bundle ships MacOS/OpenMountFinderSync." >&2
    exit 1
fi
PRINCIPAL="$(/usr/libexec/PlistBuddy -c 'Print :NSExtension:NSExtensionPrincipalClass' "$PLIST" 2>/dev/null || true)"
if [ -z "$PRINCIPAL" ]; then
    echo "FATAL: NSExtensionPrincipalClass is missing from the appex plist" >&2
    exit 1
fi
for ARCH in arm64 x86_64; do
    # Same pipefail SIGPIPE guard as the LC_MAIN gate above.
    ALL_SYMBOLS="$(nm -arch "$ARCH" "$BIN" 2>/dev/null || true)"
    if ! grep -q "OBJC_CLASS_\$_${PRINCIPAL}" <<<"$ALL_SYMBOLS"; then
        echo "FATAL: the appex ${ARCH} slice's principal class is not visible to the ObjC runtime" >&2
        echo "  NSExtensionPrincipalClass names ${PRINCIPAL}, but no ObjC class" >&2
        echo "  symbol matches it in the ${ARCH} slice: NSClassFromString finds" >&2
        echo "  nothing and the extension aborts during -begin()." >&2
        exit 1
    fi
done

echo "==> Verifying the universal binary"
lipo -info "$APP/Contents/MacOS/OpenMountFinderSync"
codesign --verify --strict "$APP"

echo "==> Built $APP (universal)"
