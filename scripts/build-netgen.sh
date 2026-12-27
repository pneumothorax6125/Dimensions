#!/usr/bin/env bash
# Builds Netgen's mesher (nglib, no GUI, no Python, no OpenCascade) into ThirdParty/netgen, for the Stress Test: it fills a
# body with tetrahedra. Netgen is LGPL-2.1, so the app links it as dylibs the user can replace (as OCCT, see PLAN.md);
# bundle-app.sh copies them into Dimensions.app/Contents/Frameworks. Each dylib's install name is @rpath/<name>.
#
# Usage: scripts/build-netgen.sh   (macOS arm64)
# Env:   NETGEN_TAG (default v6.2.2608), JOBS (default: CPU count)
# Copyright © 2026 pneumothorax6125
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
NETGEN_TAG="${NETGEN_TAG:-v6.2.2608}"
SRC="$ROOT/.build-netgen/src-$NETGEN_TAG"
BUILD="$ROOT/.build-netgen/build-$NETGEN_TAG"
PREFIX="$ROOT/ThirdParty/netgen"
JOBS="${JOBS:-$(getconf _NPROCESSORS_ONLN)}"

if [ ! -d "$SRC" ]; then
  git clone --depth 1 --branch "$NETGEN_TAG" --recurse-submodules --shallow-submodules \
    https://github.com/NGSolve/netgen.git "$SRC"
fi

# Dimensions' changes to nglib (scripts/netgen-patches): edges added to an STL geometry belong to it alone (nglib kept them
# for every later geometry), a geometry can be freed, and a lost triangle fails the mesh instead of ending the app. Applied once; a source that has them already is left alone.
for patch in "$ROOT"/scripts/netgen-patches/*.patch; do
  if git -C "$SRC" apply --check "$patch" 2>/dev/null; then git -C "$SRC" apply "$patch"; fi
done

cmake -S "$SRC" -B "$BUILD" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_INSTALL_PREFIX="$PREFIX" \
  -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0 \
  -DCMAKE_INSTALL_NAME_DIR=@rpath \
  -DUSE_GUI=OFF -DUSE_PYTHON=OFF -DUSE_OCC=OFF -DUSE_SUPERBUILD=OFF -DUSE_MPI=OFF \
  -DUSE_NATIVE_ARCH=OFF -DUSE_JPEG=OFF -DUSE_MPEG=OFF -DUSE_CGNS=OFF -DUSE_SPDLOG=OFF \
  -DENABLE_UNIT_TESTS=OFF -DBUILD_STUB_FILES=OFF \
  -DNGLIB_LIBRARY_TYPE=SHARED \
  -DNG_INSTALL_DIR_LIB=lib -DNG_INSTALL_DIR_INCLUDE=include -DNG_INSTALL_DIR_BIN=bin \
  -DNG_INSTALL_DIR_CMAKE=lib/cmake/netgen -DNG_INSTALL_DIR_RES=share -DNG_INSTALL_DIR_PYTHON=python

cmake --build "$BUILD" --parallel "$JOBS"
cmake --install "$BUILD"

# Every dylib answers to @rpath/<its name>, and finds the others the same way.
for lib in "$PREFIX"/lib/*.dylib; do
  [ -L "$lib" ] && continue
  name="$(basename "$lib")"
  install_name_tool -id "@rpath/$name" "$lib"
  for dep in $(otool -L "$lib" | awk 'NR>1 {print $1}' | grep -E "$PREFIX|$BUILD" || true); do
    install_name_tool -change "$dep" "@rpath/$(basename "$dep")" "$lib"
  done
done
echo "Netgen installed to $PREFIX: $(ls "$PREFIX/lib" | tr '\n' ' ')"
