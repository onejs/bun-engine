#!/bin/bash
# build static ICU 74.2 combining:
# - icu-filter.json (from icu4c-74_2-data.zip source) + UCONFIG_NO_COLLATION=1
# - CoreFoundation shims for collation and locale display names (icu-foundation/)
# - Darwin system timezone detection (icu-system-timezone.patch)
# - WebKit per-item zstd level 15 compression (compress-data.ts + bun-icu-hook.o)
set -euo pipefail
work=${BUN_ENGINE_WORK:-$HOME/.cache/bun-engine}
here=$(cd "$(dirname "$0")" && pwd)
icu="$work/icu"
arch=${BUN_ENGINE_ARCH:-arm64}
case "$arch" in
  arm64)
    source "$here/darwin-arm64-cpu.sh"
    arch_flags=(-arch arm64 "-mcpu=$BUN_ENGINE_DARWIN_ARM64_CPU")
    ;;
  x86_64) arch_flags=(-arch arm64 -arch x86_64) ;;
  *) exit 2 ;;
esac
mkdir -p "$icu/dl" "$icu/build"
fetch() {
  local url=$1 path=$2 sha=$3
  if [[ ! -f "$path" ]]; then
    curl -fsSL -o "$path.partial" "$url"
    printf '%s  %s\n' "$sha" "$path.partial" | shasum -a 256 -c -
    mv "$path.partial" "$path"
  fi
  printf '%s  %s\n' "$sha" "$path" | shasum -a 256 -c -
}
webkit=https://raw.githubusercontent.com/oven-sh/WebKit/de043228c294c72404a687634e1943f549f39048/icu
fetch https://github.com/unicode-org/icu/releases/download/release-74-2/icu4c-74_2-src.tgz \
  "$icu/dl/icu4c-74_2-src.tgz" 68db082212a96d6f53e35d60f47d38b962e9f9d207a74cfac78029ae8ff5e08c
fetch https://github.com/unicode-org/icu/releases/download/release-74-2/icu4c-74_2-data.zip \
  "$icu/dl/icu4c-74_2-data.zip" c28c3ca5f4ba3384781797138a294ca360988d4322674ad4d51e52f5d9b0a2b6
fetch "$webkit/compress-data.ts" "$icu/dl/compress-data.ts" d01fe5b67691d5d6d96a9f66631bafec2049471318f71ac78ed49af9bdbfa93d
fetch "$webkit/keep-raw.txt" "$icu/dl/keep-raw.txt" 5bc256dcef00b6d62e41e3311f02b73108f52b6c715823c887deb4834876b2ce

scratch=$(mktemp -d)
restore() {
  if [[ -f "$scratch/udata.ao" ]]; then cp -p "$scratch/udata.ao" "$icu/build/common/udata.ao"; fi
  rm -rf "$scratch"
}
trap restore EXIT
cp "$icu/dl/compress-data.ts" "$scratch/"
patch -d "$scratch" -p1 < "$here/icu-compress-macho.patch"
sed -i '' 's/"-l", dat/"--ignore-deps", "-l", dat/g; s/"-x", "\*"/"--ignore-deps", "-x", "*"/g' "$scratch/compress-data.ts"
src="$icu/dl/icu/source"
if [[ ! -d "$src" ]]; then
  tar -xzf "$icu/dl/icu4c-74_2-src.tgz" -C "$icu/dl"
  # source tarball carries prebuilt data; filter needs data sources
  rm -rf "$src/data"
  (cd "$src" && unzip -q "$icu/dl/icu4c-74_2-data.zip")
  patch -d "$icu/dl/icu" -p1 < "$here/icu-udata.patch"
fi
if ! git -C "$icu/dl/icu" apply --check --reverse "$here/icu-system-timezone.patch" 2>/dev/null; then
  git -C "$icu/dl/icu" apply "$here/icu-system-timezone.patch"
fi

rename=""
for f in close getContext getDialectHandling getLocale keyDisplayName keyValueDisplayName languageDisplayName localeDisplayName \
  open openForContext regionDisplayName scriptCodeDisplayName scriptDisplayName variantDisplayName; do
  rename="$rename -Duldn_$f=icu_uldn_$f"
done

cd "$icu/build"
flags="${arch_flags[*]} -mmacosx-version-min=13.0 -DU_DISABLE_RENAMING=1 -DU_STATIC_IMPLEMENTATION -DUCONFIG_NO_COLLATION=1$rename -Oz"
ICU_DATA_FILTER_FILE="$here/icu-filter.json" CFLAGS="$flags" CXXFLAGS="$flags -std=c++17" LDFLAGS="-framework CoreFoundation" "$src/runConfigureICU" MacOSX \
  --enable-static --disable-shared --with-data-packaging=archive --disable-tests --disable-samples \
  --disable-extras --disable-icuio --disable-layoutex --prefix="$icu/out" > configure.log
make -j"${BUN_ENGINE_JOBS:-8}" > make.log
make install > install.log

# the build tools read ordinary ICU data. only the shipped archive needs the hook.
cp -p common/udata.ao "$scratch/udata.ao"
rm common/udata.ao
make -C common CXXFLAGS="$flags -std=c++17 -DBUN_ICU_COMPRESSED_DATA" udata.ao > patched-udata.log
lib="$icu/out/lib"
ar rcs "$lib/libicuuc.a" common/udata.ao

# remove character names & converter aliases needed only at build time
export DYLD_LIBRARY_PATH="$icu/build/lib"
icupkg="$icu/build/bin/icupkg"
printf 'unames.icu\ncnvalias.icu\n' > "$scratch/remove.txt"
"$icupkg" --ignore-deps -r "$scratch/remove.txt" "$icu/build/data/out/icudt74l.dat" "$scratch/icudt74l.dat"
ls -la "$icu/build/data/out/icudt74l.dat" "$scratch/icudt74l.dat"

bun "$scratch/compress-data.ts" "$scratch/icudt74l.dat" "$lib/libicudata.a" \
  --icupkg "$icupkg" --skip "$icu/dl/keep-raw.txt" --level 15 \
  --cc "clang ${arch_flags[*]} -mmacosx-version-min=13.0" --obj-format macho

zstd_include=$(pkg-config --variable=includedir libzstd)
clang++ "${arch_flags[@]}" -mmacosx-version-min=13.0 -std=c++17 -Oz -c "$here/icu-decompress.cpp" \
  -I"$zstd_include" -o "$lib/bun-icu-hook.o"

mkdir -p "$icu/foundation"
for c in "$here"/icu-foundation/*.c; do
  clang -c -Oz "${arch_flags[@]}" -mmacosx-version-min=13.0 -DU_DISABLE_RENAMING=1 -DU_STATIC_IMPLEMENTATION -I"$icu/out/include" \
    "$c" -o "$icu/foundation/$(basename "${c%.c}").o"
done
rm -f "$lib/libicu-foundation.a"
ar rcs "$lib/libicu-foundation.a" "$icu"/foundation/*.o

mkdir -p "$work/icu-macos"
cp -f "$lib"/libicu{-foundation,i18n,uc,data}.a "$lib/bun-icu-hook.o" "$work/icu-macos/"
ls -la "$work/icu-macos/"
