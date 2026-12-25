#!/bin/sh
# Opens the built app on a Mac as a person would, and checks that all of it works. Leaves screenshot.png in dist/.
# It uses the app's normal data folder, so it's for the build server, not for your own Mac.
set -eu
cd "$(dirname "$0")/dist"
data="$HOME/Library/Application Support/Career Blops"
site="http://127.0.0.1:8080"
[ -e "$data" ] && { echo "Stopped: there is already data in $data"; exit 1; }
trap 'status=$?; [ $status = 0 ] || tail -n 50 "$data"/logs/*.log; exit $status' EXIT

open "dmg/Career Blops.app"
tries=0
until curl -fs "$site/api/health"; do
  tries=$((tries + 1)); [ $tries -lt 60 ] || { echo "The app didn't start"; exit 1; }
  sleep 1
done

echo "The website, the instructions and the MCP server answer"
curl -fs "$site/" | grep -q '<div id='
curl -fs "$site/api/commands" | grep -q find-jobs
curl -fs "$site/api/mcp/tools" | grep -q get_instructions
curl -fs "$site/mcp" -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' \
  -d '{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{}}' | grep -q get_profile

echo "The finder and the resume maker reach the core"
tries=0
until grep -q "GET /api/sources/due.* 200" "$data/logs/core.log" && grep -q "GET /api/resume-requests.* 200" "$data/logs/core.log"; do
  tries=$((tries + 1)); [ $tries -lt 30 ] || { echo "They didn't connect"; exit 1; }
  sleep 1
done
python ../smoke_resume.py "$site"

echo "Everything can be exported and imported again"
curl -fs "$site/api/data-file" -o everything.blops
curl -fs "$site/api/data-file" --data-binary @everything.blops -H 'Content-Type: application/octet-stream'
curl -fs "$site/api/jobs?status=all" | grep -q '"company":"Acme"'

sleep 3
screencapture -x screenshot.png || true

echo "Closing the window keeps the app running, and opening the app again shows it"
windows() { osascript -e 'tell application "System Events" to count windows of (first process whose bundle identifier is "com.austinbaccus.career-blops")'; }
wait_for_windows() {
  tries=0
  until [ "$(windows)" = "$1" ]; do
    tries=$((tries + 1)); [ $tries -lt 15 ] || { echo "Expected $1 windows, found $(windows)"; exit 1; }
    sleep 1
  done
}
wait_for_windows 1
osascript -e 'tell application "System Events" to click button 1 of window 1 of (first process whose bundle identifier is "com.austinbaccus.career-blops")'
wait_for_windows 0
curl -fs "$site/api/health"
open "dmg/Career Blops.app"
wait_for_windows 1

stopped() {
  tries=0
  while pgrep -f "Career Blops.app" >/dev/null; do
    tries=$((tries + 1)); [ $tries -lt 30 ] || { pgrep -fl "Career Blops.app"; exit 1; }
    sleep 1
  done
}
echo "Quitting stops everything"
osascript -e 'tell application id "com.austinbaccus.career-blops" to quit'
stopped

echo "The app replaces itself with a newer release"
mkdir -p release/image
cp -R "dmg/Career Blops.app" /Applications/
cp -R "dmg/Career Blops.app" release/image/
plutil -replace CFBundleShortVersionString -string 99.0.0 "release/image/Career Blops.app/Contents/Info.plist"
codesign --force --sign - "release/image/Career Blops.app"
name="Career-Blops-99.0.0-$(uname -m).dmg"
for try in 1 2 3; do
  hdiutil create -volname "Career Blops" -srcfolder release/image -format UDZO -ov "release/$name" && break
  [ "$try" -lt 3 ] && sleep 5
done
cat > release/latest <<END
{"tag_name": "v99.0.0", "html_url": "https://example.com", "assets": [{"name": "$name",
 "browser_download_url": "http://127.0.0.1:8090/$name", "digest": "sha256:$(shasum -a 256 "release/$name" | cut -d' ' -f1)"}]}
END
python -m http.server 8090 --bind 127.0.0.1 --directory release 2>release/server.log &
server=$!
# On a Mac this server first looks up its own name, which can take half a minute.
tries=0
until curl -fs http://127.0.0.1:8090/latest >/dev/null; do
  tries=$((tries + 1)); [ $tries -lt 90 ] || { echo "The stand-in for GitHub didn't start"; exit 1; }
  sleep 1
done
open --env CAREER_BLOPS_RELEASES=http://127.0.0.1:8090/latest "/Applications/Career Blops.app"
tries=0
until curl -fs "$site/api/health"; do
  tries=$((tries + 1)); [ $tries -lt 60 ] || { echo "The app didn't start"; exit 1; }
  sleep 1
done
sleep 5
# Once from the check above, and once from the website in the window, for its banner.
[ "$(grep -c "GET /latest" release/server.log)" -ge 2 ] || { echo "The window didn't look for an update"; exit 1; }
screencapture -x update.png || true
osascript <<'END'
tell application "System Events" to tell (first process whose bundle identifier is "com.austinbaccus.career-blops")
  set frontmost to true
  click (first menu item of menu 1 of menu bar item 2 of menu bar 1 whose name starts with "Check for Updates")
  delay 3
  key code 36
end tell
END
tries=0
until [ "$(plutil -extract CFBundleShortVersionString raw "/Applications/Career Blops.app/Contents/Info.plist" 2>/dev/null)" = 99.0.0 ]; do
  tries=$((tries + 1)); [ $tries -lt 90 ] || { cat release/server.log; screencapture -x update.png; echo "The app wasn't replaced"; exit 1; }
  sleep 1
done
tries=0
until curl -fs "$site/api/jobs?status=all" | grep -q '"company":"Acme"'; do
  tries=$((tries + 1)); [ $tries -lt 60 ] || { echo "The new app didn't open with the old data"; exit 1; }
  sleep 1
done
kill $server
osascript -e 'tell application id "com.austinbaccus.career-blops" to quit'
stopped
echo "All good"
