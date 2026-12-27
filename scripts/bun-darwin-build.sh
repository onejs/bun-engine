#!/bin/bash
# builds the macOS compiler and runtime inputs for packaging
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
WORK=${BUN_ENGINE_WORK:-$HOME/.cache/bun-engine}
: "${BUN_TOOLCHAIN_LLVM:?set BUN_TOOLCHAIN_LLVM to the LLVM release bun pins, which includes ld64.lld}"
export PATH=$BUN_TOOLCHAIN_LLVM/bin:$PATH
ARCH=${BUN_ENGINE_ARCH:-arm64}
case "$ARCH" in
  arm64)
    source "$HERE/darwin-arm64-cpu.sh"
    export BUN_ENGINE_DARWIN_ARM64_CPU
    export BUN_WEBKIT_PATH="$WORK/webkit"
    export SDKROOT=$(xcrun --sdk macosx --show-sdk-path)
    TARGET=aarch64
    BUILD=darwin-release
    WEBKIT=local
    # -Os measured launch-neutral on the simulator; BUN_ENGINE_HOST=1 builds One's host (README)
    SIZE=(--build-type=MinSizeRel)
    if [ -n "${BUN_ENGINE_HOST:-}" ]; then SIZE=(); fi
    ;;
  x86_64) TARGET=x64; BUILD=darwin-x64-release; WEBKIT=prebuilt; SIZE=() ;;
  *) exit 2 ;;
esac
cd "$WORK/bun-src"
# the bun that runs code generation writes the text of the built-in modules, and a program compiled by
# one's host only loads in a runtime with the same text. bun's build takes ~/.bun/bin/bun before the one
# on PATH, so the build gets a home that holds the pinned one
pinned=$(awk '/^  bun: \{/ { found = 1 } found && /version:/ { gsub(/[",]/, "", $2); print $2; exit }' scripts/build/ci-images/spec.ts)
[ "$(bun --version)" = "$pinned" ] || { echo "code generation needs bun $pinned on PATH, this is $(bun --version)" >&2; exit 1; }
export CARGO_HOME=${CARGO_HOME:-$HOME/.cargo} RUSTUP_HOME=${RUSTUP_HOME:-$HOME/.rustup}
mkdir -p "$HOME/.bun/build-cache" "$WORK/home/.bun/bin"
ln -sfn "$HOME/.bun/build-cache" "$WORK/home/.bun/build-cache"
ln -sf "$(command -v bun)" "$WORK/home/.bun/bin/bun"
HOME=$WORK/home bun scripts/build.ts --profile=release --os=darwin --arch="$TARGET" --build-dir="${BUN_ENGINE_BUILD_DIR:-build/$BUILD}" \
  --webkit="$WEBKIT" ${SIZE[@]+"${SIZE[@]}"} --osx-deployment-target=13.0 -j"${BUN_ENGINE_JOBS:-4}"
