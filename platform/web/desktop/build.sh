#!/bin/sh
# Builds dist/CV-Scout-<version>-<chip>.dmg on a Mac. Needs Python 3.13 and Node.js 22.
# Usage: ./build.sh 0.1.0
set -eu
export VERSION="$1"
cd "$(dirname "$0")"

(cd ../website && npm ci --no-audit --no-fund && npm run build)
pip install ../core ../finder ../resume-maker '.[build]'
python fetch_postgres.py

rm -rf dist
pyinstaller --noconfirm cv-scout.spec
app="dist/CV Scout.app"
# Added after PyInstaller, because it would change the libraries' paths. Then the app has to be signed again.
cp -R build/postgres "$app/Contents/Resources/postgres"
codesign --force --sign - "$app"
codesign --verify --strict "$app"

mkdir dist/dmg
cp -R "$app" dist/dmg/
ln -s /Applications dist/dmg/Applications
# Versions up to 0.2.5 were called Career Blops, and look for that name in the disk image when they update themselves.
ln -s "CV Scout.app" "dist/dmg/Career Blops.app"
chflags -h hidden "dist/dmg/Career Blops.app"
dmg="dist/CV-Scout-$VERSION-$(uname -m).dmg"
# hdiutil sometimes finds the new disk busy.
for try in 1 2 3; do
  hdiutil create -volname "CV Scout" -srcfolder dist/dmg -format UDZO -ov "$dmg" && break
  [ "$try" -lt 3 ] && sleep 5
done
[ -f "$dmg" ]
