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

echo "Quitting stops everything"
osascript -e 'tell application id "com.austinbaccus.career-blops" to quit'
tries=0
while pgrep -f "Career Blops.app" >/dev/null; do
  tries=$((tries + 1)); [ $tries -lt 30 ] || { pgrep -fl "Career Blops.app"; exit 1; }
  sleep 1
done
echo "All good"
