#!/bin/bash
# the relinks share the lto compilation and native archives. only eager objects
# (including the repacked builtins) and the removal list vary by platform.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
W=${BUN_ENGINE_WORK:-$HOME/.cache/bun-engine}
L=${BUN_TOOLCHAIN_LLVM:?set BUN_TOOLCHAIN_LLVM}/bin
S=$W/stage
T=$W/embed-trim
rm -rf "$S" && mkdir -p "$S/lazy" "$S/x"
# ld -r would keep llvm's address-significance tables as plain data
strip_obj() { "$L/llvm-objcopy" --strip-debug --remove-section=__DATA,__llvm_addrsig "$1" "$2"; }
stage() {
  local target=$S/$1 removed=$2 i=0 f
  shift 2
  bun "$HERE/relink-macos-embed.ts" "$@" --remove "$removed"
  mkdir -p "$target"
  cp "$T/removed-features.txt" "$target/"
  while read -r f; do
    case "$f" in
      *.o) i=$((i+1)); strip_obj "$f" "$target/$(printf '%05d' "$i")-${f##*/}" ;;
    esac
  done < "$T/native.rsp"
}
if [[ ${BUN_ENGINE_ARCH:-arm64} == arm64 ]]; then
  stage ios "$HERE/removed-features.txt" "$@"
  set -- --reuse-trim
fi
grep -Fvx -f "$HERE/macos-keep.txt" "$HERE/removed-features.txt" > "$S/x/macos.txt"
stage macos "$S/x/macos.txt" "$@"

i=0
lazy() {
  i=$((i+1))
  strip_obj "$1" "$S/lazy/$(printf '%05d' "$i")-${1##*/}"
}
while read -r f; do
  case "$f" in
    --*|*.o) continue ;;
  esac
  rm -rf "$S/x"/* && (cd "$S/x" && "$L/llvm-ar" x "$f")
  for m in "$S/x"/*; do
    [[ ${m##*/} == lib.rmeta ]] && continue
    if [[ $(head -c 4 "$m") == $'\xcf\xfa\xed\xfe' ]]; then lazy "$m"; fi
  done
done < "$T/native.rsp"
while read -r f; do
  [[ $f == --* ]] || lazy "$f"
done < "$T/native-lazy.rsp"
rm -rf "$S/x"
cp "$W/embed-macos/exports.txt" "$T/features.json" "$S/"
cd "$W" && tar -cf - stage | zstd -T0 -3 -q -o stage.tar.zst -f
