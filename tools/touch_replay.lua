-- Replays recorded trackpad touch frames (recordings/touch_frames.log) through
-- a swipe.lua (fake `hs`, manual clock and timers) and reports swipes that are
-- left without an END. It takes the path of swipe.lua itself, so an older copy
-- can be replayed for comparison.
--
-- assert(loadfile(root .. "/tools/touch_replay.lua"))(swipe_path, recording, inertia, verbose)
local swipe_path, rec_path, inertia, verbose = ...

local ctx = { now = 0, taps = {}, timers = {} }
local function fake_tap(types, fn)
    local w = { fn = fn, enabled = false }
    function w:start() self.enabled = true; return self end
    function w:stop() self.enabled = false; return self end
    function w:isEnabled() return self.enabled end
    ctx.taps[types[1]] = w
    return w
end
local function fake_timer(kind, interval, fn)
    local t = { kind = kind, interval = interval, fn = fn, running = true, due = ctx.now + interval }
    function t:stop() self.running = false; return self end
    ctx.timers[#ctx.timers + 1] = t
    return t
end
local fake_hs = {
    eventtap = {
        new = fake_tap,
        event = {
            types = { gesture = "gesture", scrollWheel = "scroll" },
            properties = { scrollWheelEventScrollPhase = "sp", scrollWheelEventMomentumPhase = "mp" },
        },
    },
    timer = {
        secondsSinceEpoch = function() return ctx.now end,
        doEvery = function(interval, fn) return fake_timer("every", interval, fn) end,
        doAfter = function(delay, fn) return fake_timer("after", delay, fn) end,
    },
    math = { randomFromRange = function() return 1 end },
}
local Swipe = assert(loadfile(swipe_path, "t", setmetatable({ hs = fake_hs }, { __index = _G })))()

local function advance_to(target)
    while true do
        local nxt
        for _, t in ipairs(ctx.timers) do
            if t.running and t.due <= target and (not nxt or t.due < nxt.due) then nxt = t end
        end
        if not nxt then break end
        ctx.now = nxt.due
        if nxt.kind == "after" then nxt.running = false else nxt.due = nxt.due + nxt.interval end
        nxt.fn()
    end
    ctx.now = target
end
local function timers_running()
    for _, t in ipairs(ctx.timers) do if t.running then return true end end
    return false
end

-- content that moves freely, like windows with room to slide
local open, begins, ends, moves = false, 0, 0, 0
local function callback(_, type, dx)
    if type == Swipe.BEGIN then open = true; begins = begins + 1
    elseif type == Swipe.END then open = false; ends = ends + 1
    elseif type == Swipe.MOVED then moves = moves + 1; return dx * 5880, dx * 5880 end
end
Swipe:start(4, callback, true, inertia)

local phases = { b = "began", m = "moved", s = "stationary", e = "ended", c = "cancelled" }
local frames = {}
for line in io.lines(rec_path) do
    local t, rest = line:match("^([%d.]+) (.*)$")
    if t then
        local touches = {}
        for id, ph, x in rest:gmatch("(%d+)(%a)([%d.]+)") do
            touches[#touches + 1] = { identity = "t" .. id, phase = phases[ph], normalizedPosition = { x = tonumber(x), y = 0.5 } }
        end
        frames[#frames + 1] = { t = tonumber(t), touches = touches, raw = rest }
    end
end

local stuck, contacts = 0, 0
local was_open = false
for i, f in ipairs(frames) do
    advance_to(f.t)
    ctx.taps.gesture.fn({ getType = function() return "gesture" end, getTouches = function() return f.touches end })
    if open and not was_open then contacts = contacts + 1 end
    was_open = open
    local nxt = frames[i + 1]
    -- a pause in the touches: every finger is up (frames come at 60-120 per second while any is down)
    if not nxt or nxt.t - f.t > 0.4 then
        advance_to(f.t + 0.4)
        if open and not timers_running() then
            stuck = stuck + 1
            if verbose and stuck <= 4 then
                print(string.format("  swipe left open after t=%.3f (no END, no glide); last frames:", f.t))
                for j = math.max(1, i - 5), i do print(string.format("    %.4f  %s", frames[j].t, frames[j].raw)) end
            end
        end
    end
end
advance_to(ctx.now + 5)
print(string.format("%d frames: %d BEGIN, %d END, %d MOVED | swipes left open with all fingers up: %d | still open at the end: %s",
    #frames, begins, ends, moves, stuck, tostring(open)))
