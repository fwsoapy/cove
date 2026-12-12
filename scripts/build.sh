#!/bin/bash
# Builds dist/Cove.app and dist/Cove.dmg on macOS. The logo comes from logo.txt.
set -euo pipefail
cd "$(dirname "$0")/.."
LOGO="logos/$(tr -d '[:space:]' < logo.txt).png"
APP=dist/Cove.app
rm -rf dist && mkdir -p "$APP/Contents/"{MacOS,Helpers,Resources}

swift build -c release --arch x86_64
BIN=$(swift build -c release --arch x86_64 --show-bin-path)
cp "$BIN/Cove" "$APP/Contents/MacOS/Cove"
cp "$BIN/cove-host" "$BIN/engine-stub" "$BIN/libCoveShell.dylib" "$APP/Contents/Helpers/"
clang -O2 -dynamiclib -arch x86_64 -mmacosx-version-min=13.0 -o "$APP/Contents/Helpers/libCoveLoader.dylib" Sources/shell-loader/loader.c
strip -x "$APP/Contents/MacOS/Cove" "$APP/Contents/Helpers/cove-host" "$APP/Contents/Helpers/engine-stub"
strip -x "$APP/Contents/Helpers/"*.dylib
cp packaging/Info.plist "$APP/Contents/Info.plist"

SET=dist/AppIcon.iconset && mkdir "$SET"
for s in 16 32 128 256 512; do
  sips -z $s $s "$LOGO" --out "$SET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s * 2)) $((s * 2)) "$LOGO" --out "$SET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$SET" -o "$APP/Contents/Resources/AppIcon.icns" && rm -r "$SET"
cp "$LOGO" "$APP/Contents/Resources/logo.png"
cp -R extension "$APP/Contents/Resources/extension" && rm "$APP/Contents/Resources/extension/ids.json"
sips -z 224 224 "$LOGO" --out "$APP/Contents/Resources/extension/core/logo.png" >/dev/null

# The browser engine ships inside the app, so the first launch needs no internet. Cove unpacks and rebrands it at setup,
# with the same code it uses for engine updates, and checks it against Google's MD5 again there.
ENG="$APP/Contents/Resources/engine" && mkdir -p "$ENG"
read -r EV EURL < <(curl -fsSL --retry 3 https://googlechromelabs.github.io/chrome-for-testing/last-known-good-versions-with-downloads.json |
  python3 -c 'import json,sys; c=json.load(sys.stdin)["channels"]["Stable"]; print(c["version"], next(d["url"] for d in c["downloads"]["chrome"] if d["platform"] == "mac-x64"))')
[[ "$EV" =~ ^[0-9]+(\.[0-9]+){3}$ && "$EURL" == https://storage.googleapis.com/* ]]
curl -fsSL --retry 3 -D dist/engine-headers.txt -o "$ENG/engine.zip" "$EURL"
EMD5=$(grep -io 'md5=[^,[:space:]]*' dist/engine-headers.txt | head -1 | cut -d= -f2-)
[ -n "$EMD5" ] && [ "$EMD5" = "$(openssl md5 -binary "$ENG/engine.zip" | base64)" ]
echo "$EV $EMD5" > "$ENG/version.txt" && rm dist/engine-headers.txt
echo "engine $EV bundled"

codesign --force --sign - "$APP/Contents/Helpers/"*
codesign --force --sign - "$APP"
codesign --verify --deep --strict "$APP"
lipo -archs "$APP/Contents/MacOS/Cove"

set -x
# Finder lays out the window itself: it ignored the background that dmgbuild wrote for it.
ROOT=dist/dmg && mkdir -p "$ROOT/.background"
ditto "$APP" "$ROOT/Cove.app"
cp packaging/README.txt "$ROOT/"
cp packaging/background.png "$ROOT/.background/"
ln -s /Applications "$ROOT/Applications"
# hdiutil sometimes fails on a busy runner ("Resource busy"); try again.
for i in 1 2 3; do rm -f dist/rw.dmg; hdiutil create -quiet -volname Cove -fs HFS+ -format UDRW -size $(( $(du -sm "$ROOT" | cut -f1) + 60 ))m -srcfolder "$ROOT" dist/rw.dmg && break; [ $i -lt 3 ]; sleep 5; done
# A stale /Volumes/Cove would push the image to "Cove 1"; the device is what gets detached.
mount | grep -i cove || true
DEV=$(hdiutil attach -noautoopen dist/rw.dmg | awk '/Apple_HFS/ {print $1}')
mount | grep "$DEV"
cp "$APP/Contents/Resources/AppIcon.icns" /Volumes/Cove/.VolumeIcon.icns
SetFile -a C /Volumes/Cove
osascript packaging/dmg.applescript
test -f /Volumes/Cove/.DS_Store
osascript -e 'tell application "Finder" to close every window' || true
# Finder can hold the image after laying it out; the last try forces it (everything is synced by then).
for i in 1 2 3 4 5 6; do sync; hdiutil detach $([ $i -eq 6 ] && echo -force) "$DEV" && break; [ $i -lt 6 ]; sleep 3; done
hdiutil convert -quiet dist/rw.dmg -format UDZO -imagekey zlib-level=9 -o dist/Cove.dmg
rm -r "$ROOT" dist/rw.dmg
ls -lh dist
