#!/bin/sh
# Builds dist/Career-Blops-<version>-<chip>.dmg on a Mac. Needs Python 3.13 and Node.js 22.
# Usage: ./build.sh 0.1.0
set -eu
export VERSION="$1"
cd "$(dirname "$0")"

(cd ../web && npm ci --no-audit --no-fund && npm run build)
pip install ../core ../finder ../resume-maker '.[build]'
python fetch_postgres.py

rm -rf dist
pyinstaller --noconfirm career-blops.spec
app="dist/Career Blops.app"
# Added after PyInstaller, because it would change the libraries' paths. Then the app has to be signed again.
cp -R build/postgres "$app/Contents/Resources/postgres"
codesign --force --sign - "$app"
codesign --verify --strict "$app"

mkdir dist/dmg
cp -R "$app" dist/dmg/
ln -s /Applications dist/dmg/Applications
dmg="dist/Career-Blops-$VERSION-$(uname -m).dmg"
# hdiutil sometimes finds the new disk busy.
for try in 1 2 3; do
  hdiutil create -volname "Career Blops" -srcfolder dist/dmg -format UDZO -ov "$dmg" && break
  [ "$try" -lt 3 ] && sleep 5
done
[ -f "$dmg" ]
