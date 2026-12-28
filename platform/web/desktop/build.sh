#!/bin/sh
# Builds dist/CV-Scout-Portable-<version>-<chip>.dmg on a Mac. Needs Python 3.13 and Node.js 22.
# Usage: ./build.sh 0.1.0
set -eu
export VERSION="$1"
cd "$(dirname "$0")"

(cd ../website && npm ci --no-audit --no-fund && npm run build)
pip install ../core ../finder ../resume-maker '.[build]'
python fetch_postgres.py

rm -rf dist
pyinstaller --noconfirm cv-scout.spec
app="dist/CV Scout Portable.app"
# Added after PyInstaller, because it would change the libraries' paths. Then the app has to be signed again.
cp -R build/postgres "$app/Contents/Resources/postgres"
codesign --force --sign - "$app"
codesign --verify --strict "$app"

mkdir dist/dmg
cp -R "$app" dist/dmg/
ln -s /Applications dist/dmg/Applications
# Older versions had other names, and look for those in the disk image when they update themselves.
for old in "CV Scout" "Career Blops"; do
  ln -s "CV Scout Portable.app" "dist/dmg/$old.app"
  chflags -h hidden "dist/dmg/$old.app"
done
dmg="dist/CV-Scout-Portable-$VERSION-$(uname -m).dmg"
# hdiutil sometimes finds the new disk busy.
for try in 1 2 3; do
  hdiutil create -volname "CV Scout Portable" -srcfolder dist/dmg -format UDZO -ov "$dmg" && break
  [ "$try" -lt 3 ] && sleep 5
done
[ -f "$dmg" ]
