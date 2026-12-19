#!/usr/bin/env bash
# Builds CalculiX's solver (ccx 2.24) into .build-ccx/ccx, for the Stress Test's referee tests only: they give CalculiX the
# very mesh and loads Dimensions solves and compare the answers. CalculiX (GPL-2.0) is never linked into, nor shipped with,
# Dimensions; without .build-ccx/ccx those tests are skipped.
#
# Usage: scripts/build-calculix.sh   (macOS arm64; installs Homebrew's gcc, for gfortran, and arpack if missing)
# Copyright © 2026 pneumothorax6125
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/.build-ccx"
JOBS="${JOBS:-$(getconf _NPROCESSORS_ONLN)}"
mkdir -p "$OUT"
cd "$OUT"

for formula in gcc arpack; do
  brew list --versions "$formula" >/dev/null || brew install "$formula"
done
FC="$(ls "$(brew --prefix gcc)"/bin/gfortran-* | head -1)"
CC_GNU="$(ls "$(brew --prefix gcc)"/bin/gcc-[0-9]* | head -1)"
ARPACK="$(brew --prefix arpack)"

# SPOOLES 2.2, the sparse solver ccx uses by default.
if [ ! -f spooles/spooles.a ]; then
  mkdir -p spooles
  [ -f spooles.2.2.tgz ] || curl -fsSL -o spooles.2.2.tgz https://www.netlib.org/linalg/spooles/spooles.2.2.tgz
  tar -xzf spooles.2.2.tgz -C spooles
  # Its makefiles name the compiler in Make.inc; old K&R-style code needs the warnings and C standard relaxed.
  sed -i '' -e "s|^  CC = .*|  CC = $CC_GNU|" -e "s|^# CC = /usr/lang-4.0/bin/cc||" spooles/Make.inc
  sed -i '' -e "s|^  CFLAGS = \$(OPTLEVEL)|  CFLAGS = \$(OPTLEVEL) -std=gnu89 -w|" spooles/Make.inc
  (cd spooles && make CC="$CC_GNU" lib -j1)
fi

# ccx itself.
if [ ! -d CalculiX/ccx_2.24 ]; then
  [ -f ccx_2.24.src.tar.bz2 ] || curl -fsSL -o ccx_2.24.src.tar.bz2 http://www.dhondt.de/ccx_2.24.src.tar.bz2
  tar -xjf ccx_2.24.src.tar.bz2
fi
SRC="$OUT/CalculiX/ccx_2.24/src"
cd "$SRC"
make -f Makefile -j"$JOBS" \
  CC="$CC_GNU" FC="$FC" \
  CFLAGS="-Wall -O2 -I$OUT/spooles -DARCH=\"Linux\" -DSPOOLES -DARPACK -DMATRIXSTORAGE -DNETWORKOUT -w -fcommon" \
  FFLAGS="-Wall -O2 -w -cpp -fallow-argument-mismatch" \
  DIR="$OUT/spooles" \
  LIBS="$OUT/spooles/spooles.a $ARPACK/lib/libarpack.dylib $(brew --prefix openblas)/lib/libopenblas.dylib"  # files only: the Makefile makes them prerequisites
cp ccx_2.24 "$OUT/ccx"
echo "CalculiX built: $OUT/ccx"
