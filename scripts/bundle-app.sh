#!/usr/bin/env bash
# Builds Dimensions.app into dist/ (ad-hoc signed, for local use / self-distribution).
#   scripts/bundle-app.sh           release build
#   scripts/bundle-app.sh --debug   debug build (faster to build)
#   scripts/bundle-app.sh --release release build signed with a Developer ID (see below), ready to notarize
#   add --official for the build the project publishes: it alone checks the project's update feed and sends anonymous
#   usage statistics (see Updates below). scripts/release.sh passes it; a build you make yourself should not.
#   add --open to launch it afterwards
#   add --without-ai to leave the AI mode out. Every build has it by default (the AI interface: a local MCP server, Settings > AI,
#   the stdio relay in Contents/Helpers); it is off until the user turns it on. The Info.plist key SCAIEnabled, which this script
#   writes, says which. Without the mode, a build neither contains the relay nor can be made to start the server
#   (see Sources/Dimensions/AI/AIFeature.swift).
# The bundle's Info.plist declares the .dimensions document type, which the document features
# (Open Recent, autosave, versions) rely on; prefer this (or Xcode) over `swift run`.
#
# Version: Marketing version from VERSION, build number (CFBundleVersion, which Sparkle compares) from the
# number of commits; override with BUILD_NUMBER.
#
# Updates (Sparkle): the app only turns its updater on when the bundle names a feed and a public key.
#   Packaging/sparkle-public-key.txt   the public EdDSA key (from Sparkle's generate_keys), committed
#   SPARKLE_FEED_URL                   the feed. There is no default: SimplMaker's own would replace Dimensions with SimplMaker.
# The updater is on only when SPARKLE_FEED_URL names a feed (sign the archives with your own key and put its public half in the
# key file). Otherwise the bundle has no updater (no "Check for Updates…").
# Anonymous usage statistics (TelemetryDeck) are sent only by an --official build given an account of its own (STATISTICS_APP_ID,
# and STATISTICS_NAMESPACE if it has one), and the user can turn them off.
#
# --release signs with a Developer ID Application certificate: SIGN_IDENTITY, or the only one in the keychain.
# Then notarize and staple (scripts/release.sh):
#   xcrun notarytool submit … && xcrun stapler staple dist/Dimensions.app
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
CONFIG=release
OPEN=0
RELEASE=0
WITHOUT_AI="${WITHOUT_AI:-0}"
OFFICIAL=0
for arg in "$@"; do
  case "$arg" in
    --debug) CONFIG=debug ;;
    --release) RELEASE=1 ;;
    --official) OFFICIAL=1 ;;
    --open) OPEN=1 ;;
    --without-ai) WITHOUT_AI=1 ;;
    *) echo "unknown option $arg" >&2; exit 2 ;;
  esac
done
# The AI mode: in every build unless left out.
AI_ENABLED=1
[ "$WITHOUT_AI" != 1 ] || AI_ENABLED=0
# SwiftPM writes the deployment target into the binary as its SDK version too, and macOS draws an app that says it
# was built with the macOS 15 SDK the old way on every system: the short pre-26 toolbar, the old window greys.
# Record the SDK actually used, so macOS 26 and later draw it as a current app; the deployment target stays as it is.
MIN_MACOS="$(/usr/libexec/PlistBuddy -c "Print :LSMinimumSystemVersion" "$ROOT/Packaging/Info.plist")"
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
LINK_SDK=(-Xlinker -platform_version -Xlinker macos -Xlinker "$MIN_MACOS" -Xlinker "$SDK_VERSION")
swift build -c "$CONFIG" --product Dimensions "${LINK_SDK[@]}"
[ "$AI_ENABLED" != 1 ] || swift build -c "$CONFIG" --product dimensions-mcp "${LINK_SDK[@]}"
swift build -c "$CONFIG" --product DimensionsThumbnail "${LINK_SDK[@]}"
swift build -c "$CONFIG" --product DimensionsPreview "${LINK_SDK[@]}"
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"
BIN="$BIN_DIR/Dimensions"
APP="${APP_OUT:-$ROOT/dist/Dimensions.app}"  # APP_OUT: build somewhere else (the tests do, while the app in dist/ runs)
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Dimensions"
if [ "$AI_ENABLED" = 1 ]; then
  # The stdio relay for AI clients that start servers as programs (Claude Desktop); Settings > AI points them at it.
  mkdir -p "$APP/Contents/Helpers"
  cp "$BIN_DIR/dimensions-mcp" "$APP/Contents/Helpers/dimensions-mcp"
fi
cp "$ROOT/Packaging/Info.plist" "$APP/Contents/Info.plist"
# The app target's resources (the Render view's HDRIs), in SwiftPM's resource bundle; the app looks for it in Contents/Resources.
ditto "$BIN_DIR/Dimensions_Dimensions.bundle" "$APP/Contents/Resources/Dimensions_Dimensions.bundle"

# Version numbers.
PLIST="$APP/Contents/Info.plist"
plist_set() { /usr/libexec/PlistBuddy -c "Set :$1 $2" "$PLIST" 2>/dev/null || /usr/libexec/PlistBuddy -c "Add :$1 string $2" "$PLIST"; }
plist_set CFBundleShortVersionString "$(tr -d '[:space:]' < "$ROOT/VERSION")"
plist_set CFBundleVersion "${BUILD_NUMBER:-$(git rev-list --count HEAD)}"
# The AI mode (a real boolean, which the app reads as such).
/usr/libexec/PlistBuddy -c "Delete :SCAIEnabled" "$PLIST" 2>/dev/null || true
if [ "$AI_ENABLED" = 1 ]; then
  /usr/libexec/PlistBuddy -c "Add :SCAIEnabled bool true" "$PLIST"
else
  /usr/libexec/PlistBuddy -c "Add :SCAIEnabled bool false" "$PLIST"
  echo "note: this build has no AI mode (--without-ai)"
fi

# (The Mold workspace is in every build; an Info.plist key from an older build of this script is not carried over.)
/usr/libexec/PlistBuddy -c "Delete :SCMoldEnabled" "$PLIST" 2>/dev/null || true

# Official builds (see the header): the updater and the statistics. A real boolean, which the app reads as such.
/usr/libexec/PlistBuddy -c "Delete :SCOfficialBuild" "$PLIST" 2>/dev/null || true
if [ "$OFFICIAL" = 1 ]; then
  /usr/libexec/PlistBuddy -c "Add :SCOfficialBuild bool true" "$PLIST"
  if [ -n "${STATISTICS_APP_ID:-}" ]; then
    plist_set SCStatisticsAppID "$STATISTICS_APP_ID"
    [ -z "${STATISTICS_NAMESPACE:-}" ] || plist_set SCStatisticsNamespace "$STATISTICS_NAMESPACE"
  else
    echo "note: no STATISTICS_APP_ID, so this build sends no usage statistics"
  fi
else
  echo "note: not an --official build, so no update feed and no usage statistics"
fi

# Updater: Sparkle, embedded in Contents/Frameworks (the binary's rpath points there).
SPARKLE="$(find "$ROOT/.build/artifacts/sparkle" -type d -name Sparkle.framework -path '*macos*' | head -n 1)"
[ -n "$SPARKLE" ] || { echo "Sparkle.framework not found; run swift package resolve" >&2; exit 1; }
mkdir -p "$APP/Contents/Frameworks"
ditto "$SPARKLE" "$APP/Contents/Frameworks/Sparkle.framework"
# Not sandboxed, so Sparkle's XPC services go unused.
rm -rf "$APP/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices" "$APP/Contents/Frameworks/Sparkle.framework/XPCServices"
# OpenCASCADE (LGPL-2.1) ships as a dylib the user can replace, not linked into the binary (see PLAN.md).
# The binary also carries the development rpath to ThirdParty/occt/lib; drop it, since the dylib is bundled.
OCCT_LIB="${OCCT_ROOT:-$ROOT/ThirdParty/occt}/lib"
[ -f "$OCCT_LIB/libDimensionsOCCT.dylib" ] || { echo "$OCCT_LIB/libDimensionsOCCT.dylib missing; run scripts/build-occt.sh" >&2; exit 1; }
cp "$OCCT_LIB/libDimensionsOCCT.dylib" "$APP/Contents/Frameworks/libDimensionsOCCT.dylib"
install_name_tool -delete_rpath "$OCCT_LIB" "$APP/Contents/MacOS/Dimensions" 2>/dev/null  # (invalidates the signature; signed below)
# Netgen (LGPL-2.1), the stress test's mesher, likewise: two replaceable dylibs (libnglib needs libngcore), and the
# development rpath to ThirdParty/netgen/lib dropped.
NETGEN_LIB="${NETGEN_ROOT:-$ROOT/ThirdParty/netgen}/lib"
for lib in libnglib.dylib libngcore.dylib; do
  [ -f "$NETGEN_LIB/$lib" ] || { echo "$NETGEN_LIB/$lib missing; run scripts/build-netgen.sh" >&2; exit 1; }
  cp "$NETGEN_LIB/$lib" "$APP/Contents/Frameworks/$lib"
done
install_name_tool -delete_rpath "$NETGEN_LIB" "$APP/Contents/MacOS/Dimensions" 2>/dev/null
KEY_FILE="$ROOT/Packaging/sparkle-public-key.txt"
if [ -z "${SPARKLE_FEED_URL:-}" ]; then
  [ "$OFFICIAL" != 1 ] || echo "note: no SPARKLE_FEED_URL, so this build has no updater"
elif [ -s "$KEY_FILE" ]; then
  plist_set SUFeedURL "$SPARKLE_FEED_URL"
  plist_set SUPublicEDKey "$(tr -d '[:space:]' < "$KEY_FILE")"
else
  echo "note: no Packaging/sparkle-public-key.txt, so this build has no updater"
fi
# The icon: compile the Icon Composer file (Liquid Glass layers + a flat .icns fallback) with actool;
# without Xcode's actool, fall back to the prebuilt .icns.
if xcrun --find actool >/dev/null 2>&1; then
  PARTIAL="$(mktemp -t dimensions-icon).plist"
  xcrun actool "$ROOT/Packaging/AppIcon.icon" --compile "$APP/Contents/Resources" --app-icon AppIcon \
    --platform macosx --target-device mac --minimum-deployment-target 15.0 \
    --output-partial-info-plist "$PARTIAL" --output-format human-readable-text --errors >/dev/null
  /usr/libexec/PlistBuddy -c "Add :CFBundleIconName string AppIcon" "$APP/Contents/Info.plist" 2>/dev/null || true
  rm -f "$PARTIAL"
else
  cp "$ROOT/Packaging/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
fi
# The Quick Look extensions: Finder's thumbnail and space-bar preview of a .dimensions file (the picture stored in it).
QL_ENTITLEMENTS="$ROOT/Packaging/QuickLook/QuickLook.entitlements"
for EXT in Thumbnail Preview; do
  APPEX="$APP/Contents/PlugIns/Dimensions$EXT.appex"
  mkdir -p "$APPEX/Contents/MacOS"
  cp "$BIN_DIR/Dimensions$EXT" "$APPEX/Contents/MacOS/Dimensions$EXT"
  cp "$ROOT/Packaging/QuickLook/$EXT-Info.plist" "$APPEX/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $(tr -d '[:space:]' < "$ROOT/VERSION")" "$APPEX/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${BUILD_NUMBER:-$(git rev-list --count HEAD)}" "$APPEX/Contents/Info.plist"
done
# The .dimensions document icon: a flat page-shaped .icns (Icon Composer would force the app-icon squircle).
cp "$ROOT/Packaging/DocIcon.icns" "$APP/Contents/Resources/DocIcon.icns"
if [ "$RELEASE" = 1 ]; then
  IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application:[^"]*\)".*/\1/p' | head -n 1)}"
  [ -n "$IDENTITY" ] || { echo "no Developer ID Application certificate; set SIGN_IDENTITY" >&2; exit 1; }
  # Inside out: Sparkle's helpers, the frameworks and dylib, then the app. The hardened runtime and a timestamp are
  # what notarization requires.
  SPK="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
  SIGN_ITEMS=("$SPK/Autoupdate" "$SPK/Updater.app" "$APP/Contents/Frameworks/Sparkle.framework" "$APP/Contents/Frameworks/libDimensionsOCCT.dylib"
              "$APP/Contents/Frameworks/libngcore.dylib" "$APP/Contents/Frameworks/libnglib.dylib")
  [ ! -f "$APP/Contents/Helpers/dimensions-mcp" ] || SIGN_ITEMS+=("$APP/Contents/Helpers/dimensions-mcp")
  for item in "${SIGN_ITEMS[@]}"; do
    codesign --force --options runtime --timestamp --sign "$IDENTITY" "$item"
  done
  # The extensions are sandboxed (Quick Look requires it); signed before the app that contains them.
  for appex in "$APP"/Contents/PlugIns/*.appex; do
    codesign --force --options runtime --timestamp --entitlements "$QL_ENTITLEMENTS" --sign "$IDENTITY" "$appex"
  done
  codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP"
  codesign --verify --deep --strict "$APP"
else
  codesign --force --deep --sign - "$APP"
  # --deep signs the extensions without their entitlements; sign them again, then the app (not deep) to seal them in.
  for appex in "$APP"/Contents/PlugIns/*.appex; do
    codesign --force --entitlements "$QL_ENTITLEMENTS" --sign - "$appex"
  done
  codesign --force --sign - "$APP"
fi
echo "Built $APP"
[ "$OPEN" = 1 ] && open "$APP"
exit 0
