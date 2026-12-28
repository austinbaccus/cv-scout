#!/bin/sh
# Builds dist/CV Scout.app, and a disk image with it, on a Mac with Xcode 26.2 or newer.
# Usage: ./build.sh 0.4.0
set -eu
version="$1"
cd "$(dirname "$0")"

swift build -c release --arch arm64 --product CVScout
rm -rf dist
app="dist/CV Scout.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/docs"
cp "$(swift build -c release --arch arm64 --show-bin-path)/CVScout" "$app/Contents/MacOS/CVScout"
cp -R ../../instructions "$app/Contents/Resources/"
cp -R ../../shared/fonts "$app/Contents/Resources/Fonts"
cp ../../shared/companies.csv ../../shared/mcp.json "$app/Contents/Resources/"
cp ../../docs/*.md "$app/Contents/Resources/docs/"

# Makes Assets.car with the layers for macOS 26 and newer, and icon.icns for older ones.
xcrun actool ../../shared/icon.icon --compile "$app/Contents/Resources" --app-icon icon --platform macosx --target-device mac \
  --minimum-deployment-target 15.0 --output-partial-info-plist dist/icon.plist --output-format human-readable-text --warnings --errors
rm dist/icon.plist
for made in Assets.car icon.icns; do
  [ -f "$app/Contents/Resources/$made" ] || { echo "actool didn't make $made"; exit 1; }
done

# Its identifier is not the portable version's, so both can be installed. The settings are kept under it, so it stays.
cat > "$app/Contents/Info.plist" <<END
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleExecutable</key><string>CVScout</string>
  <key>CFBundleIconFile</key><string>icon</string>
  <key>CFBundleIconName</key><string>icon</string>
  <key>CFBundleIdentifier</key><string>com.austinbaccus.cv-scout-mac</string>
  <key>CFBundleName</key><string>CV Scout</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$version</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.business</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
END
plutil -lint "$app/Contents/Info.plist"
codesign --force --sign - "$app"
codesign --verify --strict "$app"

mkdir dist/dmg
cp -R "$app" dist/dmg/
ln -s /Applications dist/dmg/Applications
# Up to version 0.3 it was called CV Scout Preview, and looks for that name in the disk image when it updates itself.
ln -s "CV Scout.app" "dist/dmg/CV Scout Preview.app"
chflags -h hidden "dist/dmg/CV Scout Preview.app"
# hdiutil sometimes finds the new disk busy.
dmg="dist/CV-Scout-$version.dmg"
for try in 1 2 3; do
  hdiutil create -volname "CV Scout" -srcfolder dist/dmg -format UDZO -ov "$dmg" && break
  [ "$try" -lt 3 ] && sleep 5
done
[ -f "$dmg" ]
rm -r dist/dmg
