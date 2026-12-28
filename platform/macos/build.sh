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

icons=dist/icon.iconset
mkdir "$icons"
for size in 16 32 128 256 512; do
  sips -z $size $size ../../shared/icon.png --out "$icons/icon_${size}x${size}.png" >/dev/null
  sips -z $((size * 2)) $((size * 2)) ../../shared/icon.png --out "$icons/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$icons" -o "$app/Contents/Resources/icon.icns"
rm -r "$icons"

# Its identifier is not the portable version's, so both can be installed. The settings are kept under it, so it stays.
cat > "$app/Contents/Info.plist" <<END
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleExecutable</key><string>CVScout</string>
  <key>CFBundleIconFile</key><string>icon</string>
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
