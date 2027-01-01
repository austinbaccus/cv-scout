#!/bin/sh
# Opens the built app on a Mac as a person would, and checks that it works. Leaves pictures in dist/pictures.
# It's for the build server: it clicks around, and stops the app without asking.
set -eu
cd "$(dirname "$0")"
id=com.austinbaccus.cv-scout-mac
app="$PWD/dist/CV Scout.app"
data="$(mktemp -d)/data"
mkdir -p dist/pictures
trap 'status=$?; [ $status = 0 ] || { screencapture -x dist/pictures/problem.png; cat "$data/logs/app.log" "${kept:-$data}/logs/app.log"; }; exit $status' EXIT

start() { open --env "CV_SCOUT_DATA=$data" --env CV_SCOUT_FINDER=off --env CV_SCOUT_RELEASES=off "$app"; }
ask() { osascript -e "tell application \"System Events\" to tell (first process whose bundle identifier is \"$id\") to $1"; }
count_windows() { ask "count windows" 2>/dev/null || echo none; }
wait_until() { # <what it says when it fails> <command>
  what="$1"; shift
  tries=0
  until "$@"; do
    tries=$((tries + 1)); [ $tries -lt 30 ] || { echo "$what"; exit 1; }
    sleep 1
  done
}
has_windows() { [ "$(count_windows)" = "$1" ]; }
is_running() { pgrep -f "/CV Scout( Preview)?.app/Contents/MacOS" >/dev/null; }
is_stopped() { ! is_running; }
go() { ask "click menu item \"$1\" of menu 1 of menu bar item \"Go\" of menu bar 1" >/dev/null; sleep 2; }
# A page that is taller than the window must not push the sidebar out of it.
check_sidebar() { # <when>
  down="$(osascript <<END
tell application "System Events" to tell window 1 of (first process whose bundle identifier is "$id")
  set {windowX, windowY} to position
  repeat with part in (get entire contents)
    try
      if value of attribute "AXIdentifier" of part is "page-jobs" then
        set {partX, partY} to position of part
        return (partY - windowY) as integer
      end if
    end try
  end repeat
end tell
END
)"
  echo "$1: the sidebar starts at ${down:-nowhere}"
  [ "${down:-0}" -ge 30 ] && [ "$down" -le 150 ] || { echo "The sidebar isn't where it should be"; exit 1; }
}
settings() { ask "click menu item \"Settings…\" of menu 1 of menu bar item 2 of menu bar 1" >/dev/null; sleep 2; }
picture() { screencapture -x "dist/pictures/$1.png"; }

echo "It starts for the first time, with no data"
start
wait_until "The window didn't open" has_windows 1
wait_until "The data wasn't opened" grep -q "The data is open" "$data/logs/app.log"
sleep 2
picture first-start
if grep "can't start" "$data/logs/app.log"; then exit 1; fi

echo "Agents can connect"
wait_until "The MCP server didn't start" grep -q "The MCP server listens on port 8080" "$data/logs/app.log"
curl -sSf -H "Accept: application/json" -H "Content-Type: application/json" http://127.0.0.1:8080/mcp \
  -d '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"get_instructions","arguments":{"command":"set-up"}}}' | grep -q "start_finder"

echo "Claude Code gets the slash commands when it connects"
mkdir -p ~/.claude
curl -fsS -A "claude-code/2.1.358 (cli)" -H "Accept: application/json, text/event-stream" -H "Content-Type: application/json" "http://127.0.0.1:8080/mcp" \
  -d '{"jsonrpc":"2.0","id":1,"method":"prompts/list","params":{}}' >/dev/null
grep -q 'get_instructions("find-jobs")' ~/.claude/skills/cv-find-jobs/SKILL.md

echo "Closing the window keeps the app running, and opening the app again shows it"
ask "click button 1 of window 1" >/dev/null
wait_until "The window didn't close" has_windows 0
sleep 2
is_running
start
wait_until "The window didn't come back" has_windows 1
ask "click button 1 of window 1" >/dev/null
wait_until "The window didn't close again" has_windows 0
go Stats
wait_until "The menu didn't bring the window back" has_windows 1
picture stats-empty
for page in Applications Sources "About Me" MCP Accounts; do
  go "$page"
  check_sidebar "$page without data"
done
settings
wait_until "The settings didn't open" has_windows 2
picture settings-empty
ask "keystroke \"w\" using command down" >/dev/null
wait_until "The settings didn't close" has_windows 1

echo "A second copy leaves the data alone"
open -n --env "CV_SCOUT_DATA=$data" --env CV_SCOUT_FINDER=off --env CV_SCOUT_RELEASES=off "$app"
wait_until "The second copy didn't notice the first" grep -q "Another copy uses the data folder" "$data/logs/app.log"
sleep 2
[ "$(pgrep -f "CV Scout.app/Contents/MacOS" | wc -l | tr -d ' ')" = 1 ]

echo "Quitting stops it"
osascript -e "tell application id \"$id\" to quit"
wait_until "It didn't quit" is_stopped
grep -q "CV Scout quits" "$data/logs/app.log"

echo "It shows data that is there, also after a forced quit"
rm -rf "$data"
"$(swift build --show-bin-path)/ScoutTool" "$data"
start
wait_until "The window didn't open with data" has_windows 1
sleep 3
pkill -9 -f "CV Scout.app/Contents/MacOS"
wait_until "It didn't stop" is_stopped
sleep 2
start
wait_until "The window didn't open after a forced quit" has_windows 1
sleep 3
[ "$(sqlite3 "$data/cv-scout.sqlite" 'PRAGMA integrity_check')" = ok ]
picture opened
ask "click menu item \"Hide Sidebar\" of menu 1 of menu bar item \"View\" of menu bar 1" >/dev/null
sleep 1
picture no-sidebar
ask "click menu item \"Show Sidebar\" of menu 1 of menu bar item \"View\" of menu bar 1" >/dev/null
for page in Jobs Stats Applications Sources "About Me" MCP Accounts; do
  go "$page"
  picture "$(echo "$page" | tr 'A-Z ' 'a-z-')"
  check_sidebar "$page"
done
ask "set size of window 1 to {960, 480}" >/dev/null
for page in Jobs Stats Applications Sources "About Me" MCP Accounts; do
  go "$page"
  check_sidebar "$page in a small window"
done
picture mcp-small-window

press() { # <x> <y> <clicks>, from the top left of the screen
  osascript -l JavaScript >/dev/null <<END
ObjC.import("CoreGraphics"); ObjC.import("Foundation")
const at = {x: $1, y: $2}
for (let n = 1; n <= $3; n++) for (const kind of [1, 2]) {
  const e = $.CGEventCreateMouseEvent(null, kind, at, 0)
  $.CGEventSetIntegerValueField(e, 1, n)
  $.CGEventPost(0, e)
  $.NSThread.sleepForTimeInterval(0.05)
}
END
  sleep 1.5
}
escape() { ask "key code 53" >/dev/null; sleep 1; }
echo "Q and E turn the page of the jobs, wherever the last click was"
shown_page() { # Such as "page 2 of 5"
  osascript <<END | tr 'A-Z' 'a-z'
tell application "System Events" to tell window 1 of (first process whose bundle identifier is "$id")
  repeat with part in (get entire contents)
    try
      if role of part is "AXStaticText" and value of part starts with "page " then return value of part
    end try
  end repeat
end tell
END
}
press_part() { # <what is true about a part of the window, in AppleScript> clicks the middle of it
  place="$(osascript <<END
tell application "System Events" to tell window 1 of (first process whose bundle identifier is "$id")
  repeat with part in (get entire contents)
    set isIt to false
    try
      set isIt to ($1)
    end try
    if isIt then
      set {placeX, placeY} to position of part
      set {sizeX, sizeY} to size of part
      return ((placeX + sizeX div 2) as integer as text) & " " & ((placeY + sizeY div 2) as integer as text)
    end if
  end repeat
end tell
END
)"
  [ -n "$place" ] || { echo "The window has nothing where $1"; exit 1; }
  # Without quotes, because these are two numbers.
  press $place 1
}
point_at() { # <x> <y>
  osascript -l JavaScript >/dev/null <<END
ObjC.import("CoreGraphics"); ObjC.import("Foundation")
for (const x of [$1 - 2, $1 - 1, $1]) {
  $.CGEventPost(0, $.CGEventCreateMouseEvent(null, 5, {x: x, y: $2}, 0))
  $.NSThread.sleepForTimeInterval(0.05)
}
END
  sleep 1
}
brightness() { # <x> <y>, of a few points around it
  screencapture -x -R "$(($1 - 2)),$(($2 - 2)),4,4" dist/spot.png
  sips -s format bmp dist/spot.png --out dist/spot.bmp >/dev/null
  python3 -c 'import sys
data = open("dist/spot.bmp", "rb").read()
start, size = int.from_bytes(data[10:14], "little"), int.from_bytes(data[28:30], "little") // 8
dots = [data[i:i + 3] for i in range(start, len(data) - size + 1, size)]
print(round(sum(sum(dot) / 3 for dot in dots) / len(dots)))'
}
check_hover() { # <stage>
  place="$(osascript <<END
tell application "System Events" to tell window 1 of (first process whose bundle identifier is "$id")
  repeat with part in (get entire contents)
    try
      if value of attribute "AXIdentifier" of part is "stage-$1" then
        set {placeX, placeY} to position of part
        set {sizeX, sizeY} to size of part
        return ((placeX + sizeX div 2) as integer as text) & " " & ((placeY + sizeY div 5) as integer as text)
      end if
    end try
  end repeat
end tell
END
)"
  x="${place% *}"; y="${place#* }"
  point_at 5 400
  resting="$(brightness "$x" "$y")"
  point_at "$x" "$y"
  hovered="$(brightness "$x" "$y")"
  picture jobs-hover
  point_at 5 400
  echo "A circle's brightness is $resting, and $hovered under the pointer"
  change=$((hovered - resting))
  [ "${change#-}" -ge 8 ] || { echo "A circle doesn't show that the pointer is over it"; exit 1; }
}
circle() { press_part "value of attribute \"AXIdentifier\" of part is \"stage-$1\""; } # <a stage, as in JobStage>
turns() { # <when> <key> <the page it should show>
  ask "keystroke \"$2\"" >/dev/null
  sleep 1.5
  now="$(shown_page)"
  echo "$1, $2: $now"
  case "$now" in "page $3 of "*) ;; *) stuck=yes ;; esac
}
go Jobs
check_hover screened
stuck=no
go Stats
picture stats
# Little enough room for the list to take a few pages.
ask "set size of window 1 to {1024, 480}" >/dev/null
go Jobs
circle found
turns "As the list opened" e 2
ask "set size of window 1 to {1024, 683}" >/dev/null
sleep 1
picture jobs-small-window
# A click on the open circle closes it.
circle found
[ -z "$(shown_page)" ] || { echo "The list didn't close"; exit 1; }
circle found
turns "After opening the list again" e 2
press_part 'value of part starts with "Software Engineer "'
turns "After a click on a job" e 3
press_part 'value of part starts with "We build things at"'
turns "After a click on the job's description" q 2
# Text that can be selected, as the description is, which is further down.
press_part 'value of part contains " · From "'
turns "After a click on the job's text" q 1
press_part 'description of part is "Next Page"'
turns "After a click on Next Page" e 3
press_part 'subrole of part is "AXSearchField"'
turns "While typing in the search" e 1
ask "key code 53" >/dev/null
picture jobs-keys
[ $stuck = no ] || { echo "The keys don't turn the page"; exit 1; }

# These are only for a person to look at, so they check nothing.
look_closer() {
  # The app's icon as macOS draws it.
  swift -e 'import AppKit
let icon = NSWorkspace.shared.icon(forFile: CommandLine.arguments[1])
for size in [512, 64, 32, 16] {
  let dots = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: dots)
  icon.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
  try dots.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "dist/pictures/icon-\(size).png"))
}' "$app" || echo "The icon has no picture"
  go Applications
  press 500 240 2; picture dialog-questions; escape
  press 500 335 2; picture dialog-approve; escape; picture applications-selected
  press 376 95 1; picture applications-active
  press 320 240 2; picture dialog-application; escape
  go Jobs
  circle to_approve; picture jobs-to-approve
  circle applied; picture jobs-applied
  circle needs_attention; picture jobs-needs-attention
  # A window can't be larger than the screen, so the screen takes its largest size first.
  swift -e 'import CoreGraphics
let modes = CGDisplayCopyAllDisplayModes(CGMainDisplayID(), nil) as! [CGDisplayMode]
let largest = modes.max { $0.width * $0.height < $1.width * $1.height }!
// Only a change for the whole session stays when this program ends.
var change: CGDisplayConfigRef?
CGBeginDisplayConfiguration(&change)
CGConfigureDisplayWithDisplayMode(change, CGMainDisplayID(), largest, nil)
print("The screen becomes", largest.width, "by", largest.height, CGCompleteDisplayConfiguration(change, .forSession).rawValue)'
  sleep 3
  ask "set size of window 1 to {2200, 1250}" >/dev/null
  sleep 2
  for page in Stats Jobs Applications Sources "About Me" MCP Accounts; do
    go "$page"
    window="$(osascript -l JavaScript <<END
ObjC.import("CoreGraphics")
const all = ObjC.deepUnwrap(ObjC.castRefToObject($.CGWindowListCopyWindowInfo(1, 0)))
all.filter(w => w.kCGWindowOwnerName === "CV Scout" && w.kCGWindowLayer === 0)[0].kCGWindowNumber
END
)"
    screencapture -x -o -l "$window" "dist/pictures/wide-$(echo "$page" | tr 'A-Z ' 'a-z-').png"
  done
  go Jobs
  circle rated
  picture wide-jobs-open
  circle resume_needs_work
  press_part 'value of attribute "AXIdentifier" of part is "screening-details"'
  picture wide-jobs-screening
}
# In its own shell, so that a part it can't find doesn't end the test.
(look_closer) || echo "Some pictures are missing"
go Stats
osascript -e 'tell application "System Events" to tell appearance preferences to set dark mode to not dark mode'
sleep 2
picture stats-other-appearance
go Jobs
picture jobs-other-appearance
circle found
picture jobs-open-other-appearance
osascript -e "tell application id \"$id\" to quit"
wait_until "It didn't quit at the end" is_stopped

mkdir -p dist/release/image
installed="/Applications/CV Scout.app"
preview="/Applications/CV Scout Preview.app"
kept="$HOME/Library/Application Support/CV Scout for Mac"
for place in "$installed" "$preview" "$kept"; do [ ! -e "$place" ] || { echo "Stopped: $place is there already"; exit 1; }; done
# What GitHub would say about a release: serve_release <version> <disk image> <what its tag starts with>
serve_release() {
  [ "$2" = dist/release/new.dmg ] || cp "$2" dist/release/new.dmg
  cat > dist/release/list <<END
[{"tag_name": "$3$1", "html_url": "https://example.com", "draft": false, "assets": [{"name": "CV-Scout-$1.dmg",
  "browser_download_url": "http://127.0.0.1:8090/new.dmg", "digest": "sha256:$(shasum -a 256 dist/release/new.dmg | cut -d' ' -f1)"}]}]
END
}
press_update() {
  ask "click menu item \"Check for Updates…\" of menu 1 of menu bar item 2 of menu bar 1" >/dev/null &
  sleep 3
  ask "key code 36" >/dev/null
}
version_of() { plutil -extract CFBundleShortVersionString raw "$1/Contents/Info.plist" 2>/dev/null; }
python3 -m http.server 8090 --bind 127.0.0.1 --directory dist/release 2>dist/server.log &
server=$!

echo "CV Scout Preview, the last version before the new name, updates to this one and keeps its data"
version="$(version_of "$app")"
# Up to 0.4.118 the app only looks at tags like this one.
serve_release "$version" "dist/CV-Scout-$version.dmg" mac-v
wait_until "The stand-in for GitHub didn't start" curl -fs http://127.0.0.1:8090/list -o /dev/null
curl -fsL https://github.com/austinbaccus/cv-scout/releases/download/mac-v0.3.15/CV-Scout-Preview-0.3.15.dmg -o dist/release/old.dmg
hdiutil attach dist/release/old.dmg -nobrowse -readonly -mountpoint dist/release/old
ditto "dist/release/old/CV Scout Preview.app" "$preview"
hdiutil detach dist/release/old -force
# Also for the new app, which opens by itself.
launchctl setenv CV_SCOUT_FINDER off
open --env CV_SCOUT_RELEASES=http://127.0.0.1:8090/list "$preview"
wait_until "The old app didn't start" grep -q "The MCP server listens on port 8080" "$kept/logs/app.log"
curl -sSf -H "Accept: application/json" -H "Content-Type: application/json" http://127.0.0.1:8080/mcp \
  -d '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"add_source","arguments":{"url":"https://example.com/careers","name":"Kept"}}}'
sleep 3
press_update
wait_until "The app didn't get its new name" test -e "$installed"
wait_until "The new app didn't open with its new name" grep -q "CV Scout $version starts" "$kept/logs/app.log"
sleep 3
is_running
[ ! -e "$preview" ] || { echo "The old name is still there"; exit 1; }
[ "$(version_of "$installed")" = "$version" ]
[ "$(sqlite3 "$kept/cv-scout.sqlite" "SELECT count(*) FROM sources WHERE name = 'Kept'")" = 1 ] || { echo "The data wasn't kept"; exit 1; }
osascript -e "tell application id \"$id\" to quit"
wait_until "The renamed app didn't quit" is_stopped
launchctl unsetenv CV_SCOUT_FINDER
rm -r "$installed" "$kept"

echo "It replaces itself with a newer release"
cp -R "$app" "$installed"
cp -R "$app" dist/release/image/
plutil -replace CFBundleShortVersionString -string 99.0.0 "dist/release/image/CV Scout.app/Contents/Info.plist"
codesign --force --sign - "dist/release/image/CV Scout.app"
hdiutil create -volname "CV Scout" -srcfolder dist/release/image -format UDZO -ov dist/release/new.dmg
serve_release 99.0.0 dist/release/new.dmg v
open --env "CV_SCOUT_DATA=$data" --env CV_SCOUT_FINDER=off --env CV_SCOUT_RELEASES=http://127.0.0.1:8090/list "$installed"
wait_until "The window didn't open for the update" has_windows 1
sleep 3
picture update
press_update
has_new() { [ "$(version_of "$installed")" = 99.0.0 ]; }
wait_until "The app wasn't replaced" has_new
wait_until "The new app didn't open" is_running
sleep 3
codesign --verify --strict "$installed"
kill $server
osascript -e "tell application id \"$id\" to quit"
wait_until "The new app didn't quit" is_stopped
rm -r "$installed" dist/release
echo "All good"
