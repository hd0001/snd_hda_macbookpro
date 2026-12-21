#!/usr/bin/env bash
# Build this driver (Cirrus CS8409 Apple audio) for the RUNNING kernel, from this checkout.
# Builds only: installs nothing, needs no root, writes only to ./build (git-ignored)
# and a tarball cache in ~/.cache/cs8409. The jack-table change for kernel 7.3+ is
# already committed on this branch.
#
# Env overrides: UNAME (kernel to build for), KERNELBUILD, TARBALL_URL, MAKE_EXTRA, CACHE
set -euo pipefail

UNAME=${UNAME:-$(uname -r)}
KVER=${UNAME%%-*}                       # e.g. 7.3.9
KMAJOR=${KVER%%.*}
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
KERNELBUILD=${KERNELBUILD:-/lib/modules/$UNAME/build}
TARBALL_URL=${TARBALL_URL:-https://cdn.kernel.org/pub/linux/kernel/v${KMAJOR}.x/linux-${KVER}.tar.xz}
CACHE=${CACHE:-${XDG_CACHE_HOME:-$HOME/.cache}/cs8409}

die() { echo "ERROR: $*" >&2; exit 1; }

[ -f "$ROOT/patch_cs8409.c.diff" ] || die "this script must live in imac19-1-bazzite/ inside a checkout of the driver"
[ -e "$KERNELBUILD/Makefile" ] || die "no kernel build tree at $KERNELBUILD (is kernel-devel for $UNAME installed?)"
PATCH=$(command -v patch || command -v gpatch || true)
[ -n "$PATCH" ] || die "need 'patch'. On Bazzite: brew install gpatch"
for t in make gcc curl tar xz; do command -v $t >/dev/null || die "missing $t"; done

echo "Kernel:       $UNAME  (source version $KVER)"
echo "Build tree:   $KERNELBUILD"
echo "Driver tree:  $ROOT ($(git -C "$ROOT" log -1 --format='%h %ad' --date=short 2>/dev/null || echo 'not a git checkout'))"
cd "$ROOT"

# 1. mainline kernel sound/hda source for this exact version (cached)
mkdir -p "$CACHE"
TARBALL=$CACHE/linux-$KVER.tar.xz
if [ ! -f "$TARBALL" ]; then
  curl -fL -o "$TARBALL.part" "$TARBALL_URL" || die "could not download $TARBALL_URL"
  mv "$TARBALL.part" "$TARBALL"
fi
B=build; rm -rf "$B"; mkdir -p "$B"
tar -xf "$TARBALL" --strip-components=2 -C "$B" "linux-$KVER/sound/hda"
H=$B/hda

# 2. same steps as the project's install script (minus install and package setup)
for d in "" common/ codecs/ codecs/cirrus/; do mv "$H/${d}Makefile" "$H/${d}Makefile.orig"; done
cp makefiles/Makefile        "$H/Makefile"
cp makefiles/Makefile_common "$H/common/Makefile"
cp makefiles/Makefile_codecs "$H/codecs/Makefile"
cp makefiles/Makefile_cirrus "$H/codecs/cirrus/Makefile"
for f in cirrus_apple.h patch_cirrus_boot84.h patch_cirrus_new84.h patch_cirrus_real84.h \
         patch_cirrus_hda_generic_copy.h patch_cirrus_real84_i2c.h; do
  cp "patch_cirrus/$f" "$H/codecs/cirrus/"
done
( cd "$H" && "$PATCH" -b -p1 < ../../patch_cs8409.c.diff && "$PATCH" -b -p1 < ../../patch_cs8409.h.diff )

# 3. build only (no 'make install')
make -C "$ROOT" KERNELRELEASE="$UNAME" KERNELBUILD="$KERNELBUILD" ${MAKE_EXTRA:-}

KO=$ROOT/build/hda/codecs/cirrus/snd-hda-codec-cs8409.ko
[ -f "$KO" ] || die "build finished but module not found"
echo
echo "Built:    $KO"
echo "vermagic: $(modinfo -F vermagic "$KO" 2>/dev/null || echo '(modinfo unavailable)')"
echo "Running:  $UNAME"
