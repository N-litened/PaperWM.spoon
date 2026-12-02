#!/bin/bash
# Runs the checks in this folder inside Hammerspoon, against this checkout.
# Hammerspoon must be running with its command line client enabled:
# require("hs.ipc") in ~/.hammerspoon/init.lua.
#
#   tools/run.sh          the unit tests in spec/ and the swipe checks
#   tools/run.sh specs    only the unit tests in spec/
#
# Exits with 1 when a check fails or cannot run.
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
HS="${HS:-/Applications/Hammerspoon.app/Contents/Frameworks/hs/hs}"

# stdin is closed because the client can otherwise wait for input forever
run() {
    "$HS" -t 120 -c "local ok, err = pcall(function() $1 end); if not ok then print('ERROR: ' .. tostring(err)) end" \
        </dev/null 2>&1 | grep -v "Loading extension"
}

out="$(
    run "assert(loadfile([[$ROOT/tools/run_all_specs.lua]]))([[$ROOT]])"
    if [ "$1" != "specs" ]; then
        run "assert(loadfile([[$ROOT/tools/glide_test.lua]]))([[$ROOT]])"
        run "assert(loadfile([[$ROOT/tools/slide_test.lua]]))([[$ROOT]])"
        run "assert(loadfile([[$ROOT/tools/blocker_test.lua]]))([[$ROOT]], [[$ROOT/tools/recordings/scroll_events.log]])"
        run "assert(loadfile([[$ROOT/tools/touch_replay.lua]]))([[$ROOT/swipe.lua]], [[$ROOT/tools/recordings/touch_frames.log]], 0.25, false)"
    fi
)"
echo "$out" | cut -c1-200

if [ -z "$out" ]; then
    echo "no output: is Hammerspoon running with hs.ipc loaded?"
    exit 1
fi
if echo "$out" | grep -qE "FAIL|ERROR|raised outside|could not load|, [1-9][0-9]* (failed|failures)|fingers up: [1-9]|at the end: true|message port"; then
    exit 1
fi
