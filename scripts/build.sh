#!/bin/bash
# Build OpenMount without SwiftPM.
#
# Why: this repo's canonical build is `swift build` (Package.swift), but some
# Command Line Tools versions ship a broken SwiftPM manifest compiler
# (libPackageDescription.dylib missing the Package init symbols). Direct
# swiftc invocation with the macOS SDK works everywhere and is what the
# Makefile uses.
set -euo pipefail
cd "$(dirname "$0")/.."

ARCH="$(uname -m)"
SDK="$(xcrun --show-sdk-path 2>/dev/null || echo /Library/Developer/CommandLineTools/SDKs/MacOSX.sdk)"
CONFIG="${1:-release}"
OUT="build/$CONFIG"
mkdir -p "$OUT"

SOURCES=(
    Sources/OpenMountCore/Utilities.swift
    Sources/OpenMountCore/Models/MountBackend.swift
    Sources/OpenMountCore/Models/VFSSettings.swift
    Sources/OpenMountCore/Models/CloudDrive.swift
    Sources/OpenMountCore/Models/MountConfig.swift
    Sources/OpenMountCore/Models/ProviderCatalog.swift
    Sources/OpenMountCore/Models/MountState.swift
    Sources/OpenMountCore/Models/TransferEvent.swift
    Sources/OpenMountCore/Persistence/ConfigStore.swift
    Sources/OpenMountCore/Services/Shell.swift
    Sources/OpenMountCore/Services/SystemBinaries.swift
    Sources/OpenMountCore/Services/RCCredentialStore.swift
    Sources/OpenMountCore/Services/RcloneService.swift
    Sources/OpenMountCore/Services/DependencyManager.swift
    Sources/OpenMountCore/Services/OAuthService.swift
    Sources/OpenMountCore/Services/ServiceProtocols.swift
    Sources/OpenMountCore/Services/Brand.swift
    Sources/OpenMountCore/Services/MountManager.swift
    Sources/OpenMountCore/Services/FinderSyncBridge.swift
    Sources/OpenMountCore/Services/NetworkMonitor.swift
    Sources/OpenMountCore/Services/LoginItemManager.swift
    Sources/OpenMountCore/Services/AppUpdateMonitor.swift
    Sources/OpenMountCore/MenuBarController.swift
    Sources/OpenMountCore/Views/Components.swift
    Sources/OpenMountCore/Views/UIStrings.swift
    Sources/OpenMountCore/Views/MenuBarView.swift
    Sources/OpenMountCore/Views/AddConnectionView.swift
    Sources/OpenMountCore/Views/OnboardingView.swift
    Sources/OpenMountCore/Views/SettingsView.swift
    Sources/OpenMount/App.swift
)

OPT=(-Onone -DDEBUG)
if [ "$CONFIG" = "release" ]; then
    OPT=(-O)
fi

swiftc \
    -swift-version 5 \
    -target "${ARCH}-apple-macos13.0" \
    -sdk "$SDK" \
    -module-name OpenMount \
    "${OPT[@]}" \
    -emit-executable \
    -o "$OUT/OpenMount-$ARCH" \
    "${SOURCES[@]}"

# OM_UNIVERSAL=1: cross-compile the second slice and merge into a
# universal binary at the same output path (Apple Silicon runners
# cross-compile x86_64 through the target triple; no Intel host
# needed). Used by the release pipeline so the shipped zip runs on
# Apple Silicon and Intel Macs.
if [ "${OM_UNIVERSAL:-0}" = "1" ]; then
    OTHER="x86_64"
    if [ "$ARCH" = "x86_64" ]; then OTHER="arm64"; fi
    swiftc \
        -swift-version 5 \
        -target "${OTHER}-apple-macos13.0" \
        -sdk "$SDK" \
        -module-name OpenMount \
        "${OPT[@]}" \
        -emit-executable \
        -o "$OUT/OpenMount-$OTHER" \
        "${SOURCES[@]}"
    lipo -create -output "$OUT/OpenMount" \
        "$OUT/OpenMount-$ARCH" "$OUT/OpenMount-$OTHER"
    rm -f "$OUT/OpenMount-$ARCH" "$OUT/OpenMount-$OTHER"
    echo "Built $OUT/OpenMount ($CONFIG, universal: $ARCH + $OTHER)"
else
    mv "$OUT/OpenMount-$ARCH" "$OUT/OpenMount"
    echo "Built $OUT/OpenMount ($CONFIG, $ARCH)"
fi
