#!/bin/sh
# Opens the built app on a Mac with 15,000 jobs and 300 applications, and measures how long the window is held up.
# Usage: ./speed_test.sh [<longest a click may take> <longest a step of scrolling may take>], in milliseconds
# It's for the build server: it clicks around, and stops the app without asking.
set -eu
cd "$(dirname "$0")"
id=com.austinbaccus.cv-scout-mac
app="$PWD/dist/CV Scout.app"
data="$(mktemp -d)/data"
log="$data/logs/app.log"
click_limit="${1:-0}"
scroll_limit="${2:-0}"
slow=no

if [ -d "${READY:-}" ]; then mkdir -p "$data"; cp -R "$READY/" "$data/"; else "$(swift build --show-bin-path)/ScoutTool" many "$data"; fi
ask() { osascript -e "tell application \"System Events\" to tell (first process whose bundle identifier is \"$id\") to $1"; }
go() { ask "click menu item \"$1\" of menu 1 of menu bar item \"Go\" of menu bar 1" >/dev/null; sleep 3; }
# The screen takes its largest size, so that many rows show.
swift -e 'import CoreGraphics
let modes = CGDisplayCopyAllDisplayModes(CGMainDisplayID(), nil) as! [CGDisplayMode]
let largest = modes.max { $0.width * $0.height < $1.width * $1.height }!
var change: CGDisplayConfigRef?
CGBeginDisplayConfiguration(&change)
CGConfigureDisplayWithDisplayMode(change, CGMainDisplayID(), largest, nil)
CGCompleteDisplayConfiguration(change, .forSession)'
open --env "CV_SCOUT_DATA=$data" --env CV_SCOUT_FINDER=off --env CV_SCOUT_RELEASES=off --env CV_SCOUT_STALLS=on --env "CV_SCOUT_WITHOUT=${EXPERIMENT:-}" "$app"
tries=0
until [ "$(ask "count windows" 2>/dev/null)" = 1 ]; do
  tries=$((tries + 1)); [ $tries -lt 30 ] || { echo "The window didn't open"; exit 1; }
  sleep 1
done
sleep 3
ask "set position of window 1 to {0, 30}" >/dev/null
ask "set size of window 1 to {1600, 1000}" >/dev/null
sleep 1

place_of() { # <what a button's name starts with> the middle of it, such as "300 95"
  osascript <<END
tell application "System Events" to tell window 1 of (first process whose bundle identifier is "$id")
  repeat with part in (get entire contents)
    set names to {}
    try
      set end of names to (name of part as text)
    end try
    try
      set end of names to (description of part as text)
    end try
    try
      set end of names to (value of part as text)
    end try
    repeat with one in names
      if one starts with "$1" then
        set {placeX, placeY} to position of part
        set {sizeX, sizeY} to size of part
        return ((placeX + sizeX div 2) as integer as text) & " " & ((placeY + sizeY div 2) as integer as text)
      end if
    end repeat
  end repeat
end tell
END
}
click() { # <x> <y>
  osascript -l JavaScript >/dev/null <<END
ObjC.import("CoreGraphics")
for (const kind of [5, 1, 2]) $.CGEventPost(0, $.CGEventCreateMouseEvent(null, kind, {x: $1, y: $2}, 0))
END
}
scroll() { # <lines> scrolls down and up again, as a person's wheel would
  osascript -l JavaScript >/dev/null <<END
ObjC.import("CoreGraphics"); ObjC.import("Foundation")
$.CGEventPost(0, $.CGEventCreateMouseEvent(null, 5, {x: 700, y: 600}, 0))
for (let step = 0; step < 120; step++) {
  $.CGEventPost(0, $.CGEventCreateScrollWheelEvent2(null, 1, 1, step < 60 ? -$1 : $1, 0, 0))
  $.NSThread.sleepForTimeInterval(0.016)
}
END
}
resize() { # <right> <down> drags the window's corner that far and back, a few times
  osascript -l JavaScript >/dev/null <<END
ObjC.import("CoreGraphics"); ObjC.import("Foundation")
const mouse = (kind, x, y) => $.CGEventPost(0, $.CGEventCreateMouseEvent(null, kind, {x, y}, 0))
const [x, y] = [1100 - 3, 30 + 750 - 3]
mouse(5, x, y); $.NSThread.sleepForTimeInterval(0.3); mouse(1, x, y)
for (let step = 0; step <= 240; step++) {
  const far = (1 - Math.cos(step / 240 * 4 * Math.PI)) / 2
  mouse(6, x + $1 * far, y + $2 * far)
  $.NSThread.sleepForTimeInterval(0.016)
}
mouse(2, x, y)
END
}
held() { # <what was done> <limit> <command> the times that the window was held up while the command ran, longest first
  what="$1"; limit="$2"; shift 2
  before="$(wc -l < "$log")"
  "$@"
  sleep 0.5
  # The app can only answer this once it's done.
  ask "count windows" >/dev/null
  sleep 1
  times="$(tail -n "+$((before + 1))" "$log" | sed -n 's/.*held up for \([0-9]*\) ms/\1/p' | sort -rn)"
  longest="$(echo "$times" | head -1)"
  echo "$what: longest ${longest:-0} ms, $(echo "$times" | awk '{ sum += $1 } END { print sum + 0 }') ms in all ($(echo "$times" | head -8 | tr '\n' ' '))"
  [ "$limit" = 0 ] || [ "${longest:-0}" -le "$limit" ] || slow=yes
}

press_circle() { # <a stage, as in JobStage>
  osascript >/dev/null <<END
tell application "System Events" to tell window 1 of (first process whose bundle identifier is "$id")
  repeat with part in (get entire contents)
    try
      if value of attribute "AXIdentifier" of part is "stage-$1" then
        perform action "AXPress" of part
        return
      end if
    end try
  end repeat
end tell
END
}
resizing() { # <what is dragged> <right> <down>
  resize "$2" "$3"
  sleep 1
  ask "count windows" >/dev/null
  grep -o 'resized in .*' "$log" | tail -1 | sed "s/^/$1: /"
}
go Jobs
press_circle approved
# Some of the edge has to be on the screen, or it can't be dragged there.
ask "set position of window 1 to {0, 30}" >/dev/null
ask "set size of window 1 to {1100, 750}" >/dev/null
sleep 2
mkdir -p dist/pictures
screencapture -x dist/pictures/resizing.png
resizing "Wider" 600 0
resizing "Both" 600 150
[ -z "${EXPERIMENT:-}" ] || {
  if [ -n "${LOOP:-}" ]; then
    for n in $(seq 24); do
      resize 600 150
      pgrep -f "CV Scout.app/Contents/MacOS" >/dev/null || { echo "The app is gone after $n more drags"; tail -5 "$log"; log show --last 1m --style compact --predicate 'process == "CVScout"' 2>/dev/null | grep -iE "exception|fatal|fault|terminat|crash|abort" | tail -40; exit 1; }
    done
    echo "Still open after 24 more drags"
  fi
  [ -z "${PROFILE:-}" ] || {
    resize 600 150 &
    sleep 1; sample "$(pgrep -f "CV Scout.app/Contents/MacOS" | head -1)" 3 -mayDie -file dist/resizing.txt >/dev/null 2>&1; wait
    python3 profile_summary.py dist/resizing.txt 260
  }
  osascript -e "tell application id \"$id\" to quit"
  exit 0
}
go Applications
# Looking for a part of the window takes long with many rows, and this list is short.
for tab in "To Send" Active Decided All; do
  place="$(place_of "$tab")"
  [ -n "$place" ] || { echo "There's no tab $tab"; exit 1; }
  case "$tab" in "To Send") to_send="$place" ;; Active) active="$place" ;; Decided) decided="$place" ;; All) all="$place" ;; esac
done
# Each place is two numbers, so these have no quotes.
for round in 1 2; do
  held "Active" "$click_limit" click $active
  held "Decided" "$click_limit" click $decided
  held "All" "$click_limit" click $all
  held "To Send" "$click_limit" click $to_send
done
click $all
sleep 2
held "Scrolling all applications" "$scroll_limit" scroll 3
held "Scrolling them fast" "$scroll_limit" scroll 12

# Where the time goes. The profiler slows the app down, so nothing is measured meanwhile.
profile() { # <name> <command>
  name="$1"; shift
  sample "$(pgrep -f "CV Scout.app/Contents/MacOS")" 12 -mayDie -file "dist/$name.txt" >/dev/null 2>&1 &
  profiler=$!
  while kill -0 $profiler 2>/dev/null; do "$@"; done
  echo "== $name"
  python3 profile_summary.py "dist/$name.txt" 60
}
switch_tabs() { click $active; sleep 1; click $all; sleep 1; click $to_send; sleep 1; }
profile switching switch_tabs
click $all
sleep 2
profile scrolling scroll 3
mkdir -p dist/pictures
screencapture -x dist/pictures/many-applications.png
for page in Sources Stats Jobs Applications; do held "Opening $page" "$click_limit" go "$page"; done
osascript -e "tell application id \"$id\" to quit"
sleep 2
[ $slow = no ] || { echo "The window is held up for too long"; exit 1; }
