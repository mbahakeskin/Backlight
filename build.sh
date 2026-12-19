#!/bin/bash
# Wraps the SwiftPM binary in a double-clickable, ad-hoc signed Backlight.app.
#
#   ./build.sh            release build into build/Backlight.app
#   ./build.sh debug      same, from a debug build
#   OUT=<folder> ./build.sh   into <folder>/Backlight.app
#   ./build.sh notarize   release build, signed with Developer ID, sent to Apple's notary service and stapled, then
#                         build/Backlight-<version>.zip and .dmg (both notarized): what a release is made from. Needs the "Developer ID Application" identity in the keychain and the
#                         notarytool profile "backlight" (or $NOTARY_PROFILE), made once with
#                         `xcrun notarytool store-credentials backlight --apple-id … --team-id SAHKB3XB2W`.
#
# There is one build: the agent tools (Sources/Backlight/Agent*.swift) are
# always in it, off until Settings › Agents turns them on. "agent" is still
# taken, and changes nothing, for scripts written before 0.9.11.
set -euo pipefail

cd "$(dirname "$0")"
CONFIG="release"
SCRATCH=".build"
NOTARIZE=""
for arg in "$@"; do
  case "$arg" in
    debug|release) CONFIG="$arg" ;;
    notarize) NOTARIZE=1 ;;
    # Its own build folder, so going between the two doesn't build
    # everything again.
    agent|claude) ;;
    *) echo "usage: ./build.sh [debug] [notarize]" >&2; exit 2 ;;
  esac
done
NAME="Backlight"
# Where the app is put; OUT=<folder> builds somewhere else, leaving a copy running from build/ alone.
OUT="${OUT:-build}"
APP="$OUT/$NAME.app"
# The bundle identifier BasicShell had was com.mbahakeskin.basicshell; what it kept under that is brought
# over at the first launch of this one (Sources/Backlight/Legacy.swift).
ID="com.mbahakeskin.backlight"
VERSION="1.2.0"
BUILD="${BUILD:-$(date +%Y%m%d%H%M)}"

# The app is two pieces (Sources/Kit says why). The shell: the program itself, small, which never changes while it
# runs. The core: everything else, a library under a module name of its own for each build, so that an update can load
# the new one beside the one running and hand the windows over (Sources/Backlight/Handover.swift).
CORE="BacklightCore_$BUILD"
TARGET="arm64-apple-macos27.0"
PARTS="$SCRATCH/split/$CONFIG"
rm -rf "$PARTS"
mkdir -p "$PARTS"
OPT="-O -wmo"
[ "$CONFIG" = "debug" ] && OPT="-Onone -g -j8"
for source in Sources/Kit/*.m; do
  clang -c -fobjc-arc -fobjc-exceptions -O2 -target "$TARGET" -I Sources/Kit/include "$source" -o "$PARTS/$(basename "$source" .m).o"
done
swiftc $OPT -swift-version 6 -target "$TARGET" -I Sources/Kit/include Sources/Shell/main.swift "$PARTS"/*.o \
  -framework AppKit -framework WebKit -Xlinker -export_dynamic -o "$PARTS/$NAME"
# The kit's classes are found in the running program when the core is loaded.
swiftc $OPT -swift-version 6 -default-isolation MainActor -enable-upcoming-feature InferIsolatedConformances -enable-upcoming-feature ImmutableWeakCaptures -enable-upcoming-feature ExistentialAny -enable-upcoming-feature MemberImportVisibility -target "$TARGET" -I Sources/Kit/include -emit-library \
  -module-name "$CORE" Sources/Backlight/*.swift -Xlinker -undefined -Xlinker dynamic_lookup \
  -Xlinker -install_name -Xlinker "@rpath/$CORE.dylib" -o "$PARTS/$CORE.dylib"
BINARY="$PARTS/$NAME"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BINARY" "$APP/Contents/MacOS/$NAME"
cp "$PARTS/$CORE.dylib" "$APP/Contents/Frameworks/"
if [ "$CONFIG" = "release" ]; then
  strip -x "$APP/Contents/MacOS/$NAME" "$APP/Contents/Frameworks/$CORE.dylib"
fi

# The icon: made from icon/Backlight.png by icon/make-icns.py and kept as icon/Backlight.icns.
if [ -f "icon/$NAME.icns" ]; then
  cp "icon/$NAME.icns" "$APP/Contents/Resources/$NAME.icns"
fi
# AppleScript, read-only: the tabs' addresses and titles (Scripting.swift).
cp Backlight.sdef "$APP/Contents/Resources/Backlight.sdef"

# Pages are told one language in Accept-Language: the first of the Mac's
# preferred languages that the app is localized in (measured: an app whose
# first language is Turkish sends "tr-TR,tr;q=0.9"). Declaring Turkish lets a
# Turkish-first Mac say so; everything else falls back to English.
for lang in en tr; do
  mkdir -p "$APP/Contents/Resources/$lang.lproj"
done

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundleDisplayName</key><string>$NAME</string>
  <key>CFBundleExecutable</key><string>$NAME</string>
  <key>CFBundleIdentifier</key><string>$ID</string>
  <key>CFBundleIconFile</key><string>$NAME</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>BacklightCore</key><string>$CORE.dylib</string>
  <key>BacklightHandover</key><integer>$(awk '/static let format = /{print $5}' Sources/Backlight/Handover.swift)</integer>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array><string>en</string><string>tr</string></array>
  <key>CFBundleAllowMixedLocalizations</key><true/>
  <key>LSMinimumSystemVersion</key><string>27.0</string>
  <!-- malloc told to keep the app's own heap small: uBlock's rules are compiled in this process (a peak of 280 MB), and with the
       default policy 40 MB of what was freed stays dirty for good. Measured: 71 MB → 32 MB for the app's process, same pages. -->
  <key>LSEnvironment</key><dict><key>MallocSpaceEfficient</key><string>1</string></dict>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSAppleScriptEnabled</key><true/><key>OSAScriptingDefinition</key><string>Backlight.sdef</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSupportsAutomaticTermination</key><false/>
  <key>NSCameraUsageDescription</key><string>A web page you are visiting wants to use the camera.</string>
  <key>NSMicrophoneUsageDescription</key><string>A web page you are visiting wants to use the microphone.</string>
  <key>NSLocationUsageDescription</key><string>A web page you allowed wants to know where you are.</string>
  <key>NSLocationWhenInUseUsageDescription</key><string>A web page you allowed wants to know where you are.</string>
  <key>NSLocalNetworkUsageDescription</key><string>A web page you opened wants to reach a device or server on your local network.</string>
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsArbitraryLoadsInWebContent</key><true/></dict>
  <key>CFBundleURLTypes</key>
  <array>
    <dict>
      <key>CFBundleURLName</key><string>Web address</string>
      <key>CFBundleURLSchemes</key><array><string>http</string><string>https</string></array>
    </dict>
  </array>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key><string>Web page</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSItemContentTypes</key><array><string>public.html</string><string>public.xhtml</string></array>
    </dict>
  </array>
</dict>
</plist>
PLIST
# What a running app can't take in without a restart: the shell's own sources, what it is signed with, its scripting
# definition and the rest of its Info.plist. An update whose `BacklightShell` is the running one's goes in by handing
# the windows to its core (Update.swift); any other restarts.
SHELL_ID="$( { cat Sources/Kit/*.m Sources/Kit/include/* Sources/Shell/*.swift "$NAME.entitlements" "$NAME.sdef"
  grep -v -e CFBundleShortVersionString -e CFBundleVersion -e BacklightCore "$APP/Contents/Info.plist"; } | shasum -a 256 | cut -c1-16)"
/usr/libexec/PlistBuddy -c "Add :BacklightShell string $SHELL_ID" "$APP/Contents/Info.plist"


# Signed with Developer ID ("Developer ID Application: …", Apple's certificate for apps given outside the App Store)
# when it is in the keychain: macOS opens such an app, once notarized, with no warning, and knows it from build to
# build by its team, so what it was told about the app (location, camera, microphone) is kept.
# Without it, "Backlight Local Signing" (or "BasicShell Local Signing", the one the app had under its old name): a
# self-signed certificate that also stays the same from build to build, but that no other Mac trusts. Otherwise
# ad-hoc, which runs just as well but is a new app to macOS each time.
IDENTITY="$( (security find-identity -v -p codesigning 2>/dev/null || true) | awk -F'"' '/"Developer ID Application: / {print $2; exit}')"
if [ -z "$IDENTITY" ]; then
  [ -n "$NOTARIZE" ] && { echo "notarize: no valid Developer ID Application identity in the keychain" >&2; exit 1; }
  for certificate in "Backlight Local Signing" "BasicShell Local Signing"; do
    IDENTITY="$( (security find-certificate -c "$certificate" -Z 2>/dev/null || true) | awk '/SHA-1/ {print $3; exit}')"
    [ -n "$IDENTITY" ] && break
  done
fi
# A notarized app must carry a secure timestamp, which asks Apple's server; an everyday build goes without, so it
# needs no network.
STAMP="--timestamp=none"
[ -n "$NOTARIZE" ] && STAMP="--timestamp"
# The hardened runtime only with Developer ID: it lets a program load only libraries of its own team, and the other
# signatures have none, so the core would be refused.
HARDENED=""
case "$IDENTITY" in "Developer ID Application: "*) HARDENED="--options runtime" ;; esac
codesign --force $HARDENED $STAMP --sign "${IDENTITY:--}" "$APP/Contents/Frameworks/$CORE.dylib"
codesign --force $HARDENED $STAMP --entitlements "$NAME.entitlements" --sign "${IDENTITY:--}" "$APP"
echo "Signed with ${IDENTITY:-ad-hoc}"

if [ -n "$NOTARIZE" ]; then
  PROFILE="${NOTARY_PROFILE:-backlight}"
  # Sends a file to Apple's notary service and waits for its answer; on anything but Accepted, prints Apple's log.
  notarize() {
    local file="$1" result="$OUT/$NAME-notarize.plist" status submission
    echo "Sending $(basename "$file") to Apple's notary service (a few minutes)…"
    xcrun notarytool submit "$file" --keychain-profile "$PROFILE" --wait --output-format plist > "$result"
    status="$(/usr/libexec/PlistBuddy -c 'Print :status' "$result" 2>/dev/null || true)"
    submission="$(/usr/libexec/PlistBuddy -c 'Print :id' "$result" 2>/dev/null || true)"
    rm -f "$result"
    if [ "$status" != "Accepted" ]; then
      echo "notarize: ${status:-no answer}. Apple's log:" >&2
      [ -n "$submission" ] && xcrun notarytool log "$submission" --keychain-profile "$PROFILE" >&2 || true
      exit 1
    fi
  }

  SUBMIT="$OUT/$NAME-notarize.zip"
  rm -f "$SUBMIT"
  ditto -c -k --keepParent "$APP" "$SUBMIT"
  notarize "$SUBMIT"
  rm -f "$SUBMIT"
  # The ticket goes into the app, so it opens without asking Apple first (offline too).
  xcrun stapler staple "$APP"
  spctl --assess --type execute --verbose=2 "$APP"

  # What a release carries: the zip, which the updater takes, and a disk image for a first download, with the app
  # and a link to Applications to drag it onto; the image signed, notarized and stapled too.
  ZIP="$OUT/$NAME-$VERSION.zip"
  DMG="$OUT/$NAME-$VERSION.dmg"
  rm -f "$ZIP" "$DMG"
  ditto -c -k --keepParent "$APP" "$ZIP"
  STAGE="$(mktemp -d)"
  ditto "$APP" "$STAGE/$NAME.app"
  ln -s /Applications "$STAGE/Applications"
  hdiutil create -quiet -volname "$NAME" -srcfolder "$STAGE" -fs HFS+ -format UDZO -imagekey zlib-level=9 "$DMG"
  rm -rf "$STAGE"
  codesign --force --timestamp --sign "$IDENTITY" "$DMG"
  notarize "$DMG"
  xcrun stapler staple "$DMG"
  spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG"
  echo "Release files: $ZIP $DMG"
fi
echo "Built $APP"
