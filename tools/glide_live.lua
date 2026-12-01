-- Live check of the glide on real windows: a second copy of swipe.lua with real
-- timers, the running PaperWM's real swipe handler, and touch frames fed in by
-- hand. THIS MOVES THE WINDOWS of the focused window's space for a few seconds.
-- The focused window must be tiled. Results accumulate in the global __gl:
-- wait for __gl.done, then read __gl.samples (window positions over time).
--
-- assert(loadfile(root .. "/tools/glide_live.lua"))(root, speed, seconds, inertia, simultaneous)
--   speed         trackpad widths per second, negative to swipe left
--   seconds       how long the fingers move
--   inertia       PaperWM.swipe_inertia to use
--   simultaneous  true: every finger lifts at once; false: one finger lifts first
local root, speed, seconds, inertia, simultaneous = ...
local p = _G.spoon.PaperWM
local swipe_path = root .. "/swipe.lua"

local taps = {}
local fake_eventtap = setmetatable({
    new = function(_, fn)
        local w = { fn = fn }
        function w:start() return self end
        function w:stop() return self end
        function w:isEnabled() return false end
        taps[#taps + 1] = w
        return w
    end,
}, { __index = hs.eventtap })
local env = setmetatable({ hs = setmetatable({ eventtap = fake_eventtap }, { __index = hs }) }, { __index = _G })
local Swipe2 = assert(loadfile(swipe_path, "t", env))()
local gesture = hs.eventtap.event.types.gesture
local now = hs.timer.secondsSinceEpoch

local fw = assert(hs.window.focusedWindow(), "no window is focused")
local idx = assert(p.state.windowIndex(fw), "the focused window is not tiled")
local wins, names = {}, {}
for _, col in ipairs(p.state.windowList(idx.space)) do
    for _, w in ipairs(col) do wins[#wins + 1] = w; names[#names + 1] = w:application():name():sub(1, 8) end
end

__gl = { samples = {}, names = names, wins = wins, fw = fw, space = idx.space, start_x = fw:frame().x, done = false }
local function xs()
    local t = {}
    for i, w in ipairs(wins) do t[i] = w:frame().x end
    return t
end
__gl.xs = xs
__gl.before = xs()

local handler = p.events.swipeHandler(p)
Swipe2:start(4, function(id, type, dx, dy)
    if type == Swipe2.END then __gl.ended = now() - __gl.lift end
    return handler(id, type, dx, dy)
end, false, inertia)

local function touches(n, x, phase)
    local t = {}
    for i = 1, n do t[i] = { identity = 900 + i, phase = phase or "moved", normalizedPosition = { x = x, y = 0.5 } } end
    taps[1].fn({ getType = function() return gesture end, getTouches = function() return t end })
end

local t0, x0 = now(), 0.5
touches(4, x0, "began")
__gl.driver = hs.timer.doEvery(1 / 60, function()
    local t = now() - t0
    if t < seconds then
        touches(4, x0 + speed * t)
    else
        __gl.driver:stop()
        __gl.at_lift = xs()
        __gl.lift = now()
        if not simultaneous then touches(3, x0 + speed * t) end -- a finger lifts, or every finger at once: no more frames
        __gl.sampler = hs.timer.doEvery(1 / 60, function()
            local dt = now() - __gl.lift
            __gl.samples[#__gl.samples + 1] = { t = dt, x = xs(), ended = __gl.ended ~= nil }
            if dt > 2.2 then __gl.sampler:stop(); __gl.done = true end
        end)
    end
end)
