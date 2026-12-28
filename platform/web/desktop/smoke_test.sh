#!/bin/sh
# Opens the built app on a Mac as a person would, and checks that all of it works. Leaves screenshot.png in dist/.
# It uses the app's normal data folder, so it's for the build server, not for your own Mac.
set -eu
# Set by the workflow: the version of the app in dist/.
: "$VERSION"
cd "$(dirname "$0")/dist"
data="$HOME/Library/Application Support/CV Scout"
site="http://127.0.0.1:8080"
old_data="$HOME/Library/Application Support/Career Blops"
if [ -e "$data" ] || [ -e "$old_data" ]; then echo "Stopped: there is already data in $data or $old_data"; exit 1; fi
trap 'status=$?; [ $status = 0 ] || tail -n 50 "$data"/logs/*.log "$old_data"/logs/*.log; exit $status' EXIT

wait_for_app() {
  tries=0
  until curl -fs "$site/api/health"; do
    tries=$((tries + 1)); [ $tries -lt 60 ] || { screencapture -x screenshot.png; echo "The app didn't start"; exit 1; }
    sleep 1
  done
}
wait_for_acme() {
  tries=0
  until curl -fs "$site/api/jobs?status=all" | grep -q '"company":"Acme"'; do
    tries=$((tries + 1)); [ $tries -lt 90 ] || { screencapture -x update.png; echo "The new app didn't open with the old data"; exit 1; }
    sleep 1
  done
}
stopped() {
  tries=0
  while pgrep -f "(CV Scout Portable|CV Scout|Career Blops).app/" >/dev/null; do
    tries=$((tries + 1)); [ $tries -lt 30 ] || { pgrep -fl "(CV Scout Portable|CV Scout|Career Blops).app/"; exit 1; }
    sleep 1
  done
}

# What GitHub would say about a release: serve_release <version> <disk image>
mkdir -p release
serve_release() {
  name="CV-Scout-Portable-$1-$(uname -m).dmg"
  [ "$2" = "release/$name" ] || cp "$2" "release/$name"
  cat > release/latest <<END
{"tag_name": "v$1", "html_url": "https://example.com", "assets": [{"name": "$name",
 "browser_download_url": "http://127.0.0.1:8090/$name", "digest": "sha256:$(shasum -a 256 "release/$name" | cut -d' ' -f1)"}]}
END
}
press_update() {
  osascript <<END
tell application "System Events" to tell (first process whose bundle identifier is "$1")
  set frontmost to true
  click (first menu item of menu 1 of menu bar item 2 of menu bar 1 whose name starts with "Check for Updates")
  delay 3
  key code 36
end tell
END
}
python -m http.server 8090 --bind 127.0.0.1 --directory release 2>release/server.log &
server=$!

serve_release "$VERSION" "CV-Scout-Portable-$VERSION-$(uname -m).dmg"
# On a Mac this server first looks up its own name, which can take half a minute.
tries=0
until curl -fs http://127.0.0.1:8090/latest >/dev/null; do
  tries=$((tries + 1)); [ $tries -lt 90 ] || { echo "The stand-in for GitHub didn't start"; exit 1; }
  sleep 1
done
# update_from <old name> <its version> <its identifier> <its setting for where releases are>
update_from() {
  echo "$1 $2 updates to this version, takes the new name and keeps its data"
  curl -fsL "https://github.com/austinbaccus/cv-scout/releases/download/v$2/$(echo "$1" | tr ' ' -)-$2-arm64.dmg" -o old.dmg
  hdiutil attach old.dmg -nobrowse -readonly -mountpoint old
  ditto "old/$1.app" "/Applications/$1.app"
  hdiutil detach old -force
  open --env "$4=http://127.0.0.1:8090/latest" "/Applications/$1.app"
  wait_for_app
  curl -fs "$site/api/jobs" -H 'Content-Type: application/json' -d '{"url": "https://example.com/jobs/1", "title": "Nurse", "company": "Acme"}'
  sleep 3
  press_update "$3"
  tries=0
  until [ -e "/Applications/CV Scout Portable.app" ]; do
    tries=$((tries + 1)); [ $tries -lt 90 ] || { cat release/server.log; screencapture -x update.png; echo "The app wasn't replaced"; exit 1; }
    sleep 1
  done
  wait_for_acme
  if [ -e "/Applications/$1.app" ] || [ -e "$old_data" ]; then echo "Something is left under the old name"; exit 1; fi
  osascript -e 'tell application id "com.austinbaccus.cv-scout" to quit'
  stopped
  rm -rf "$data" "/Applications/CV Scout Portable.app"
}
update_from "Career Blops" 0.2.5 com.austinbaccus.career-blops CAREER_BLOPS_RELEASES
update_from "CV Scout" 0.2.24 com.austinbaccus.cv-scout CV_SCOUT_RELEASES

echo "The app starts for the first time"
open "dmg/CV Scout Portable.app"
wait_for_app

echo "The website, the instructions and the MCP server answer"
curl -fs "$site/" | grep -q '<div id='
curl -fs "$site/api/commands" | grep -q find-jobs
curl -fs "$site/api/mcp/tools" | grep -q get_instructions
curl -fs "$site/mcp" -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' \
  -d '{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{}}' | grep -q get_profile

echo "Claude Code gets the slash commands when it connects"
mkdir -p ~/.claude
curl -fsS -A "claude-code/2.1.358 (cli)" -H "Accept: application/json, text/event-stream" -H "Content-Type: application/json" "$site/mcp" \
  -d '{"jsonrpc":"2.0","id":1,"method":"prompts/list","params":{}}' >/dev/null
grep -q 'get_instructions("find-jobs")' ~/.claude/skills/cv-find-jobs/SKILL.md

echo "The finder and the resume maker reach the core"
tries=0
until grep -q "GET /api/sources/due.* 200" "$data/logs/core.log" && grep -q "GET /api/resume-requests.* 200" "$data/logs/core.log"; do
  tries=$((tries + 1)); [ $tries -lt 30 ] || { echo "They didn't connect"; exit 1; }
  sleep 1
done
python ../smoke_resume.py "$site"

echo "Everything can be exported and imported again"
curl -fs "$site/api/data-file" -o everything.cvscout
curl -fs "$site/api/data-file" --data-binary @everything.cvscout -H 'Content-Type: application/octet-stream'
curl -fs "$site/api/jobs?status=all" | grep -q '"company":"Acme"'

sleep 3
screencapture -x screenshot.png || true

echo "The sidebar button works, and the window moves by its top edge"
python ../smoke_window.py

echo "Closing the window keeps the app running, and opening the app again shows it"
windows() { osascript -e 'tell application "System Events" to count windows of (first process whose bundle identifier is "com.austinbaccus.cv-scout")'; }
wait_for_windows() {
  tries=0
  until [ "$(windows)" = "$1" ]; do
    tries=$((tries + 1)); [ $tries -lt 15 ] || { echo "Expected $1 windows, found $(windows)"; exit 1; }
    sleep 1
  done
}
wait_for_windows 1
osascript -e 'tell application "System Events" to click button 1 of window 1 of (first process whose bundle identifier is "com.austinbaccus.cv-scout")'
wait_for_windows 0
curl -fs "$site/api/health"
open "dmg/CV Scout Portable.app"
wait_for_windows 1

echo "Quitting stops everything"
osascript -e 'tell application id "com.austinbaccus.cv-scout" to quit'
stopped

echo "The app replaces itself with a newer release"
mkdir -p release/image
cp -R "dmg/CV Scout Portable.app" /Applications/
cp -R "dmg/CV Scout Portable.app" release/image/
plutil -replace CFBundleShortVersionString -string 99.0.0 "release/image/CV Scout Portable.app/Contents/Info.plist"
codesign --force --sign - "release/image/CV Scout Portable.app"
for try in 1 2 3; do
  hdiutil create -volname "CV Scout Portable" -srcfolder release/image -format UDZO -ov "release/CV-Scout-Portable-99.0.0-$(uname -m).dmg" && break
  [ "$try" -lt 3 ] && sleep 5
done
serve_release 99.0.0 "release/CV-Scout-Portable-99.0.0-$(uname -m).dmg"
: > release/server.log
open --env CV_SCOUT_RELEASES=http://127.0.0.1:8090/latest "/Applications/CV Scout Portable.app"
wait_for_app
sleep 5
# From the website in the window, for its banner.
grep -q "GET /latest" release/server.log || { echo "The window didn't look for an update"; exit 1; }
screencapture -x update.png || true
press_update com.austinbaccus.cv-scout
tries=0
until [ "$(plutil -extract CFBundleShortVersionString raw "/Applications/CV Scout Portable.app/Contents/Info.plist" 2>/dev/null)" = 99.0.0 ]; do
  tries=$((tries + 1)); [ $tries -lt 90 ] || { cat release/server.log; screencapture -x update.png; echo "The app wasn't replaced"; exit 1; }
  sleep 1
done
wait_for_acme
kill $server
osascript -e 'tell application id "com.austinbaccus.cv-scout" to quit'
stopped
echo "All good"
