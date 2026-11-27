#!/bin/sh
# ShortLook Reborn — workspace build script (apelin-external-build).
# Compiles the SpringBoard tweak and its preference bundle with the
# prepared toolchain, lays the package out and writes one .deb.
set -eu

: "${APELIN_PACKAGE_DIR:?run this through apelin_project_build}"
: "${APELIN_PROJECT_ROOT:?}" "${APELIN_BOOTSTRAP:?}" "${APELIN_ARCHITECTURE:?}"
: "${APELIN_BUILD_ID:?}" "${TMPDIR:?}"
: "${APELIN_PREFIX?}"
: "${APELIN_CONFIGURATION:?}"

PKG_ID="com.moveon.shortlookreborn"
VERSION="0.1.0"
PKG_NAME="ShortLook Reborn"
PKG_AUTHOR="shortlookReborn-Ai"
TWEAK_NAME="ShortLook"
PREFS_NAME="ShortLookPrefs"
PREFS_ID="${PKG_ID}.prefs"

stage="$(mktemp -d "${TMPDIR:?}/stage.XXXXXX")"
obj="$(mktemp -d "${TMPDIR:?}/obj.XXXXXX")"
trap 'rm -rf -- "${stage:?}" "${obj:?}"' EXIT

cd "${APELIN_PROJECT_ROOT:?}"

case "$APELIN_BOOTSTRAP" in
  roothide) BOOT_DEF="-DAPELIN_BOOTSTRAP_ROOTHIDE=1" ;;
  rootless) BOOT_DEF="-DAPELIN_BOOTSTRAP_ROOTLESS=1" ;;
  *) echo "unsupported bootstrap: $APELIN_BOOTSTRAP" >&2; exit 1 ;;
esac

case "$APELIN_ARCHITECTURE" in
  iphoneos-arm64e|iphoneos-arm64) : ;;
  *) echo "unsupported architecture: $APELIN_ARCHITECTURE" >&2; exit 1 ;;
esac

if [ "$APELIN_BOOTSTRAP" = "rootless" ]; then
  ARCHS="arm64 arm64e"
else
  ARCHS="arm64e"
fi

if [ "$APELIN_CONFIGURATION" = "release" ]; then
  OPT="-O2"
  OPTD=""
else
  OPT="-O0 -g"
  OPTD="-DSL_DEBUG_TRIGGER=1"
fi

DEFS="-DAPELIN_PACKAGE_ID=\"$PKG_ID\" -DAPELIN_VERSION=\"$VERSION\" -DAPELIN_BUILD_ID=\"$APELIN_BUILD_ID\" $OPTD"
COMMON="-fobjc-arc -fvisibility=hidden -Werror=unguarded-availability-new $BOOT_DEF $DEFS"

echo "ShortLook Reborn: building for $APELIN_BOOTSTRAP ($APELIN_ARCHITECTURE), $APELIN_CONFIGURATION"

# --- tweak dylib -----------------------------------------------------------
set --
for arch in $ARCHS; do
  echo "  compile $arch"
  clang -arch "$arch" $OPT $COMMON -c Sources/Tweak.m -o "$obj/Tweak-$arch.o"
  clang -arch "$arch" $OPT $COMMON -c Sources/ShortLookCard.m -o "$obj/Card-$arch.o"
  clang -arch "$arch" $OPT -dynamiclib -o "$obj/$TWEAK_NAME-$arch.dylib" \
    "$obj/Tweak-$arch.o" "$obj/Card-$arch.o" \
    -Wl,-install_name,@rpath/$TWEAK_NAME.dylib \
    -Wl,-undefined,dynamic_lookup \
    -framework Foundation -framework UIKit \
    -framework QuartzCore -framework AVFoundation
  set -- "$@" "$obj/$TWEAK_NAME-$arch.dylib"
done
if [ $# -eq 1 ]; then
  cp "$1" "$obj/$TWEAK_NAME.dylib"
else
  lipo -create "$@" -output "$obj/$TWEAK_NAME.dylib"
fi
ldid -S "$obj/$TWEAK_NAME.dylib"

# --- preference bundle -----------------------------------------------------
set --
for arch in $ARCHS; do
  echo "  compile preferences $arch"
  clang -arch "$arch" $OPT $COMMON -bundle -o "$obj/$PREFS_NAME-$arch" \
    Sources/ShortLookRootListController.m \
    -Wl,-undefined,dynamic_lookup \
    -framework Foundation -framework UIKit
  set -- "$@" "$obj/$PREFS_NAME-$arch"
done
if [ $# -eq 1 ]; then
  cp "$1" "$obj/$PREFS_NAME"
else
  lipo -create "$@" -output "$obj/$PREFS_NAME"
fi
ldid -S "$obj/$PREFS_NAME"

# --- package layout --------------------------------------------------------
libdir="$stage${APELIN_PREFIX}/Library/MobileSubstrate/DynamicLibraries"
mkdir -p "$libdir"
cp "$obj/$TWEAK_NAME.dylib" "$libdir/$TWEAK_NAME.dylib"
cp Packaging/ShortLook.plist "$libdir/$TWEAK_NAME.plist"

bundle="$stage${APELIN_PREFIX}/Library/PreferenceBundles/$PREFS_NAME.bundle"
mkdir -p "$bundle"
cp "$obj/$PREFS_NAME" "$bundle/$PREFS_NAME"
cp Resources/Info.plist "$bundle/Info.plist"
cp Resources/Root.plist "$bundle/Root.plist"
for icon in icon.png icon@2x.png icon@3x.png; do
  if [ -f "Resources/$icon" ]; then
    cp "Resources/$icon" "$bundle/$icon"
  fi
done

entrydir="$stage${APELIN_PREFIX}/Library/PreferenceLoader/Preferences"
mkdir -p "$entrydir"
cp Packaging/entry.plist "$entrydir/$PREFS_NAME.plist"

mkdir -p "$stage/DEBIAN"
cat > "$stage/DEBIAN/control" <<EOF
Package: $PKG_ID
Name: $PKG_NAME
Version: $VERSION
Architecture: $APELIN_ARCHITECTURE
Description: ShortLook 风格通知横幅：熄屏/锁屏收到通知时，以纯黑背景上的大卡片显示应用图标、应用名、标题与正文，替代系统小横幅。
Author: $PKG_AUTHOR
Maintainer: $PKG_AUTHOR <shortlook@apelin.local>
Section: Tweaks
Depends: mobilesubstrate, preferenceloader
EOF
chmod 0644 "$stage/DEBIAN/control"

echo "  packaging"
dpkg-deb -b --root-owner-group "$stage" "$APELIN_PACKAGE_DIR/ShortLookReborn.deb"
echo "done: $APELIN_PACKAGE_DIR/ShortLookReborn.deb"
