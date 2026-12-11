#!/bin/bash
# Copyright 2026 Herndon Dryhurst Studio. SPDX-License-Identifier: Apache-2.0
set -euo pipefail
cd "$(dirname "$0")"
fail() { echo "$*" >&2; exit 1; }
[[ "$(uname -s)" == Darwin && "$(uname -m)" == arm64 ]] || fail "Use an Apple Silicon Mac and a native arm64 Terminal."
os=$(sw_vers -productVersion)
IFS=. read -r major minor _ <<< "$os"
(( major > 26 || (major == 26 && minor >= 2) )) || fail "macOS 26.2 or newer is required."
xcrun --find clang++ >/dev/null || fail "Install Apple's Command Line Tools with xcode-select --install."
for tool in git python3.12 node npm; do
  command -v "$tool" >/dev/null || fail "Missing $tool. See the installation instructions in README.md."
done
node -e 'process.exit(Number(process.versions.node.split(".")[0]) >= 22 ? 0 : 1)' || fail "Install Node.js 24."
python3.12 -m venv .build/venv
export PATH="$PWD/.build/venv/bin:$PATH"
python -m pip install --disable-pip-version-check 'cmake==3.31.6' 'ninja==1.13.2' 'mlx==0.32.1' 'mlx-metal==0.32.1'
mlx=$(python -c 'import sysconfig; print(sysconfig.get_path("purelib") + "/mlx")')
cmake -S . -B .build/native -G Ninja -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_PREFIX_PATH="$mlx" -DCMAKE_MAKE_PROGRAM="$PWD/.build/venv/bin/ninja"
cmake --build .build/native --target deploy_warp --parallel "${T3RM1NAT0R_JOBS:-6}"
echo "Installed ${T3RM1NAT0R_INSTALL_DIR:-$HOME/Applications}/T3RM1NAT0R.app"
