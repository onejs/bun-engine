#!/bin/bash
# clones bun at the pinned commit into $BUN_ENGINE_WORK/bun-src and applies the patches
set -euo pipefail
HERE=$(cd "$(dirname "$0")/.." && pwd)
WORK=${BUN_ENGINE_WORK:-$HOME/.cache/bun-engine}
mkdir -p "$WORK"
[ -d "$WORK/bun-src" ] || git clone --filter=blob:none https://github.com/oven-sh/bun.git "$WORK/bun-src"
cd "$WORK/bun-src"
bun_commit=$(cat "$HERE/BUN_COMMIT")
if [[ $(git rev-parse HEAD) != "$bun_commit" ]]; then
  git checkout -q "$bun_commit"
fi
# later patches change lines earlier ones touch, so a reverse check of one patch cannot tell an applied series
series=$(cat "$HERE"/patches/*.patch | shasum -a 256 | cut -d' ' -f1)
if [[ $(cat .git/bun-engine-patches 2>/dev/null) != "$series" ]]; then
  for p in "$HERE"/patches/*.patch; do git apply "$p"; done
  echo "$series" > .git/bun-engine-patches
fi

if [[ ${BUN_ENGINE_ARCH:-arm64} == arm64 ]]; then
  webkit=$(sed -nE 's/^export const WEBKIT_VERSION = "autobuild-([0-9a-f]{40})";$/\1/p' scripts/build/deps/webkit.ts)
  test -n "$webkit"
  if [[ ! -d "$WORK/webkit/.git" ]]; then
    git init "$WORK/webkit"
    git -C "$WORK/webkit" remote add origin https://github.com/oven-sh/WebKit.git
    git -C "$WORK/webkit" sparse-checkout set \
      Source/JavaScriptCore Source/WTF Source/bmalloc Tools/Scripts Tools/BuildSlaveSupport
  fi
  cd "$WORK/webkit"
  if [[ $(git rev-parse --verify HEAD 2>/dev/null) != "$webkit" ]]; then
    git fetch --depth=1 --filter=blob:none origin "$webkit"
    git checkout --detach FETCH_HEAD
  fi
  for p in "$HERE"/webkit-patches/*.patch; do
    git apply --check -R "$p" 2>/dev/null || git apply "$p"
  done
fi
