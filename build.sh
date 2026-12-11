#!/bin/bash
# Wraps the SwiftPM binary in a double-clickable, ad-hoc signed Backlight.app.
#
#   ./build.sh            release build into build/Backlight.app
#   ./build.sh debug      same, from a debug build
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
APP="build/$NAME.app"
# The bundle identifier BasicShell had was com.mbahakeskin.basicshell; what it kept under that is brought
# over at the first launch of this one (Sources/Backlight/Legacy.swift).
ID="com.mbahakeskin.backlight"
VERSION="1.0.5"
BUILD="$(date +%Y%m%d%H%M)"

swift build -c "$CONFIG" --scratch-path "$SCRATCH"
BINARY="$SCRATCH/$CONFIG/$NAME"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BINARY" "$APP/Contents/MacOS/$NAME"
if [ "$CONFIG" = "release" ]; then
  strip -x "$APP/Contents/MacOS/$NAME"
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
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array><string>en</string><string>tr</string></array>
  <key>CFBundleAllowMixedLocalizations</key><true/>
  <key>LSMinimumSystemVersion</key><string>27.0</string>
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
codesign --force --options runtime $STAMP --entitlements "$NAME.entitlements" --sign "${IDENTITY:--}" "$APP"
echo "Signed with ${IDENTITY:-ad-hoc}"

if [ -n "$NOTARIZE" ]; then
  PROFILE="${NOTARY_PROFILE:-backlight}"
  # Sends a file to Apple's notary service and waits for its answer; on anything but Accepted, prints Apple's log.
  notarize() {
    local file="$1" result="build/$NAME-notarize.plist" status submission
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

  SUBMIT="build/$NAME-notarize.zip"
  rm -f "$SUBMIT"
  ditto -c -k --keepParent "$APP" "$SUBMIT"
  notarize "$SUBMIT"
  rm -f "$SUBMIT"
  # The ticket goes into the app, so it opens without asking Apple first (offline too).
  xcrun stapler staple "$APP"
  spctl --assess --type execute --verbose=2 "$APP"

  # What a release carries: the zip, which the updater takes, and a disk image for a first download, with the app
  # and a link to Applications to drag it onto; the image signed, notarized and stapled too.
  ZIP="build/$NAME-$VERSION.zip"
  DMG="build/$NAME-$VERSION.dmg"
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
