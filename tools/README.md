# Checks that run inside Hammerspoon

These scripts check PaperWM using the Lua inside a running Hammerspoon, so they
work on a Mac that has no Lua or busted installed. CI does not run them: it
runs the unit tests in `spec/` with busted. Nothing in this folder is part of
the spoon, and the release zip does not include it.

## Running

Hammerspoon needs its command line client. Add `require("hs.ipc")` to
`~/.hammerspoon/init.lua`, reload, and then from the checkout:

```sh
tools/run.sh          # the unit tests in spec/ and the swipe checks
tools/run.sh specs    # only the unit tests in spec/
```

It prints a summary for each suite and exits with 1 if a check failed or could
not run. Everything `run.sh` runs uses a fake `hs` in a private environment, so
no window moves and the running PaperWM is not touched. The code under test is
the checkout's, not the installed spoon's.

| Script | What it does |
|---|---|
| `run_spec.lua` | A small stand-in for busted: runs one spec file. |
| `run_all_specs.lua` | Runs every `spec/*_spec.lua` through `run_spec.lua`. |
| `glide_test.lua` | Scripted swipes against `swipe.lua` with a manual clock: inertia, lift detection, hard and springy ends. |
| `slide_test.lua` | Scripted swipes against `events.lua` and `swipe.lua` together, with fake windows that take time to move: the windows keep up with the fingers, neighbours never come apart, and no glide starts under fingers that are down. |
| `blocker_test.lua` | Scripted and recorded scroll events against the scroll blocker in `swipe.lua`. |
| `touch_replay.lua` | Replays recorded touch frames through `swipe.lua` and counts swipes left without an END. |

## Live checks

`run.sh` does not run these. They use Hammerspoon's real timers, and two of
them use the running PaperWM, which is the installed spoon.

| Script | What it does |
|---|---|
| `lift_realtime.lua` | Feeds synthetic touch frames to a second copy of the checkout's `swipe.lua` at 60 Hz. No window moves. Takes about 9 seconds. |
| `glide_live.lua` | Feeds a synthetic swipe to the running PaperWM's swipe handler. **Moves the windows** of the focused window's space for a few seconds. Do not touch the trackpad meanwhile. |
| `holds.lua` | Lists the tiled windows whose move watcher is held stopped. At rest none should be. |

Each file starts with a comment that gives its arguments. For example:

```sh
HS=/Applications/Hammerspoon.app/Contents/Frameworks/hs/hs
ROOT="$PWD"

"$HS" -c "assert(loadfile('$ROOT/tools/lift_realtime.lua'))('$ROOT')" </dev/null
sleep 10
"$HS" -c "print(__lt.done, table.concat(__lt.results, '\n'))" </dev/null

"$HS" -c "print(assert(loadfile('$ROOT/tools/holds.lua'))())" </dev/null
```

Always close the client's standard input (`</dev/null`). Without that it can
wait for input forever after it has run the code.

## Recordings

Both were recorded on a MacBook trackpad with four-finger swipes. They hold
times and numbers only.

`recordings/scroll_events.log` is for `blocker_test.lua`. Each line starts
with the time in seconds, followed by one of:

- `touches A -> B`: the number of fingers on the trackpad changed from A to B.
- `scroll phase=P momentum=M dx=X dy=Y (touches=N)`: a scroll wheel event with
  its scroll phase, momentum phase and deltas.
- `other gesture subtype=S`: another gesture event, which the replay ignores.

`recordings/touch_frames.log` is for `touch_replay.lua`. Each line is one
touch frame: the time in seconds, then one word per finger on the trackpad,
made of the finger's identity, its phase (`b` began, `m` moved, `s` stationary,
`e` ended, `c` cancelled) and its horizontal position from 0 to 1. A finger
that has lifted is simply missing from the next frame.
