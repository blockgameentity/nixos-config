#!/usr/bin/env bash
# Builds ntdll.so for the GE-Proton release that default.nix names: GE's patched Wine
# plus ntdll-spawn-no-fork.patch, in the container GE builds with. Needs git, perl,
# python3 and podman. It also builds ntdll.so without our patch and compares that with
# the release's own, to be sure that the source and the options are the same.
#
#   ./build-ntdll.sh WORKDIR PATH_TO_RELEASE   (the unpacked GE-Proton)
set -euo pipefail
here=$(dirname "$(realpath "$0")")
work=$(realpath -m "$1")
release=$(realpath "$2")
tag=$(sed -n 's/^  version = "\(.*\)";/\1/p' "$here/default.nix")
src=$work/$tag

if [ ! -d "$src" ]; then
  git clone --quiet --depth 1 --branch "$tag" https://github.com/GloriousEggroll/proton-ge-custom "$src"
  git -C "$src" submodule update --quiet --init --depth 1 wine wine-staging
fi
cd "$src"
# GE's script reverts commits, which a shallow clone does not have.
grep -oE 'git revert --no-commit [0-9a-f]{40}' patches/protonprep-valve-staging.sh |
  while read -r _ _ _ commit; do git -C wine fetch --quiet --depth 2 origin "$commit"; done

# Only the Wine part of GE's script; the container does autoconf.
prep=patches/protonprep-valve-staging.sh
git checkout --quiet wineopenxr
{
  sed -n '/^### (1) PREP/q;p' $prep
  echo 'pushd wineopenxr; apply_all_in_dir ../patches/wineopenxr; popd'
  sed -n '/^### (2) WINE PATCHING/,$p' $prep | sed '/^ *autoreconf -f$/d; /tools\/make_requests$/d'
} > "$work/prep.sh"
bash "$work/prep.sh" > "$work/prep.log" 2>&1
if grep -E '^Hunk .*FAILED|^[0-9]+ out of .* FAILED|No such file' "$work/prep.log"; then exit 1; fi

image=$(sed -n 's/.*STEAMRT_IMAGE ?= \(.*x86_64:.*\)/\1/p' Makefile.in)
cat > "$work/build.sh" <<'B'
set -euo pipefail
cd /src/wine
autoreconf -f
tools/make_requests
XDG_CACHE_HOME=/work dlls/winevulkan/make_vulkan -x vk.xml -X video.xml
tools/make_specfiles
# Flags from GE's Makefile.in; --without-* only leaves out what ntdll.so has no part in.
export CFLAGS="-w -mcmodel=small -march=nocona -mtune=core-avx2 -mfpmath=sse -O2 -fwrapv -fno-strict-aliasing -ggdb -ffunction-sections -fdata-sections -fno-omit-frame-pointer"
mkdir -p /work/obj && cd /work/obj
/src/wine/configure --quiet --prefix=/work/dst --libdir=/work/dst/lib --host=x86_64-linux-gnu \
  --enable-win64 --enable-archs=x86_64,i386 --with-mingw=gcc --disable-tests \
  --without-ffmpeg --without-x --without-wayland --without-freetype
make -j"$(nproc)" dlls/ntdll/ntdll.so > /work/make.log 2>&1
cp dlls/ntdll/ntdll.so /work/ntdll-plain.so
patch --directory=/src/wine --strip=1 --no-backup-if-mismatch < /ntdll.patch
make -j"$(nproc)" dlls/ntdll/ntdll.so > /work/make.log 2>&1
strip --strip-unneeded -o /work/ntdll.so dlls/ntdll/ntdll.so
strip --strip-unneeded /work/ntdll-plain.so
size /work/ntdll-plain.so /release/files/lib/wine/x86_64-unix/ntdll.so /work/ntdll.so
B
rm -rf "$work/obj"
podman run --rm --network=none -v "$src:/src" -v "$work:/work" -v "$release:/release:ro" \
  -v "$here/ntdll-spawn-no-fork.patch:/ntdll.patch:ro" "$image" bash /work/build.sh

echo "The first two lines above: data must be equal, text within a few hundred bytes."
install -m644 "$work/ntdll.so" "$here/ntdll.so"
