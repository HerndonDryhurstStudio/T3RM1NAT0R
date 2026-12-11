#!/bin/bash
# Copyright 2026 Herndon Dryhurst Studio. SPDX-License-Identifier: Apache-2.0
set -euo pipefail
app=$1
mlx=$2
src="$(cd "$(dirname "$0")" && pwd)"
target="${T3RM1NAT0R_INSTALL_DIR:-$HOME/Applications}"
dest="$target/T3RM1NAT0R.app"
out="$app/Contents"
mkdir -p "$out/Frameworks" "$target"
ditto "$src/ui/dist" "$out/Resources/ui"
ditto "$src/presets" "$out/Resources/presets"
ditto "$src/demo" "$out/Resources/demo"
for f in libmlx.dylib libjaccl.dylib; do
  cp "$mlx/$f" "$out/Frameworks/$f"
  codesign --force --sign - "$out/Frameworks/$f"
done
cp "$mlx/mlx.metallib" "$out/Frameworks/mlx.metallib"
codesign --force --sign - "$out/Frameworks/mlx.metallib"
cp "$src/../../NOTICE" "$out/Resources/NOTICE"
cp "$src/../../LICENSE" "$out/Resources/LICENSE"
cp "$src/../../MODEL-MRT3.md" "$out/Resources/MODEL-MRT3.md"
codesign --force --sign - --entitlements "$src/HelloA2aEntitlements.plist" --generate-entitlement-der "$app"
codesign --verify --deep --strict "$app"
# Only replace a matching bundle. Keep a backup in the build directory.
stamp=$(date +%Y%m%d%H%M%S)-$$
bundle_id() { /usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$1/Contents/Info.plist"; }
test "$(bundle_id "$app")" = studio.herndondryhurst.mrt3warp
if [ -e "$dest" ]; then
  test "$(bundle_id "$dest")" = studio.herndondryhurst.mrt3warp
fi
stage=$(mktemp -d "$target/.t3-install.XXXXXX")
ditto "$app" "$stage/T3RM1NAT0R.app"
codesign --verify --deep --strict "$stage/T3RM1NAT0R.app"
if [ -e "$dest" ]; then
  mv "$dest" "$app.previous-$stamp"
fi
mv "$stage/T3RM1NAT0R.app" "$dest"
rmdir "$stage"
codesign --verify --deep --strict "$dest"
