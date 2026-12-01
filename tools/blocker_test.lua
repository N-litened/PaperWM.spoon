-- Runs the checkout's swipe.lua against a fake `hs`, so its scroll blocking
-- logic can be checked with scripted events and, when a recording is given,
-- with recorded ones (recordings/scroll_events.log).
--
-- assert(loadfile(root .. "/tools/blocker_test.lua"))(root, recording)
local root, rec_path = ...
local swipe_path = root .. "/swipe.lua"

local function load_swipe()
    local ctx = { now = 0, taps = {}, calls = {}, base = 0 }
    local function fake_tap(types, fn)
        local w = { fn = fn, enabled = false }
        function w:start() self.enabled = true; return self end
        function w:stop() self.enabled = false; return self end
        function w:isEnabled() return self.enabled end
        ctx.taps[types[1]] = w
        return w
    end
    local fake_hs = {
        eventtap = {
            new = fake_tap,
            event = {
                types = { gesture = "gesture", scrollWheel = "scroll" },
                properties = { scrollWheelEventScrollPhase = "sp", scrollWheelEventMomentumPhase = "mp" },
            },
        },
        -- timers never fire here: these scenarios are about the scroll blocker alone
        timer = {
            secondsSinceEpoch = function() return ctx.now end,
            doEvery = function() return { stop = function() end } end,
            doAfter = function() return { stop = function() end } end,
        },
        math = { randomFromRange = function() return 1 end },
    }
    local env = setmetatable({ hs = fake_hs }, { __index = _G })
    ctx.Swipe = assert(loadfile(swipe_path, "t", env))()
    -- list: { { identity, phase }, ... }
    function ctx.touch_list(list)
        local t = {}
        for i, item in ipairs(list) do
            t[i] = { identity = item[1], phase = item[2] or "moved", normalizedPosition = { x = 0.5, y = 0.5 } }
        end
        ctx.taps.gesture.fn({ getType = function() return "gesture" end, getTouches = function() return t end })
    end
    -- n fingers with identities base+1 .. base+n
    function ctx.touches(n, phase)
        local list = {}
        for i = 1, n do list[i] = { ctx.base + i, phase } end
        ctx.touch_list(list)
    end
    -- the OS only calls an enabled tap; a disabled one lets the event through
    function ctx.scroll(sp, mp)
        local tap = ctx.taps.scroll
        if not tap or not tap.enabled then return "passed" end
        local ev = { getProperty = function(_, p) return p == "sp" and sp or mp end }
        return tap.fn(ev) and "blocked" or "passed"
    end
    return ctx
end

local failures, checks = 0, 0
local function expect(what, got, want)
    checks = checks + 1
    if got ~= want then
        failures = failures + 1
        print(string.format("  FAIL %s: got %s, want %s", what, tostring(got), tostring(want)))
    end
end

-- scripted scenarios ---------------------------------------------------------
do
    local c = load_swipe()
    c.Swipe:start(4, function(_, type) c.calls[#c.calls + 1] = type end, true)
    expect("idle: scroll passes", c.scroll(1, 0), "passed")
    c.touches(2, "began"); c.touches(2)
    expect("two fingers down: scroll passes", c.scroll(1, 0), "passed")
    c.touches(4)
    expect("swipe began callback", c.calls[#c.calls], c.Swipe.BEGIN)
    expect("swiping: gesture began blocked", c.scroll(1, 0), "blocked")
    expect("swiping: gesture changed blocked", c.scroll(2, 0), "blocked")
    expect("swiping: mouse wheel passes", c.scroll(0, 0), "passed")
    c.now = c.now + 3
    expect("swiping after a 3 s hold: still blocked", c.scroll(2, 0), "blocked")
    c.touches(0)
    expect("empty touch event does not end swipe", c.scroll(2, 0), "blocked")
    c.touches(3)
    expect("swipe end callback", c.calls[#c.calls], c.Swipe.END)
    c.now = c.now + 0.11
    expect("trailing: began 110 ms after end blocked", c.scroll(1, 0), "blocked")
    c.touches(2); c.touches(0)
    for i = 1, 40 do
        c.now = c.now + 0.016
        expect("trailing: momentum " .. i .. " blocked", c.scroll(0, i == 1 and 1 or 2), "blocked")
    end
    c.now = c.now + 0.084
    expect("trailing: after an 84 ms pause still blocked", c.scroll(0, 3), "blocked")
    c.now = c.now + 0.25
    expect("250 ms later: new scroll passes", c.scroll(1, 0), "passed")
    expect("blocker tap switched off again", c.taps.scroll.enabled, false)
    expect("and keeps passing", c.scroll(2, 0), "passed")

    -- new fingers land during the trailing momentum: their scroll must pass
    c.base = 10
    c.touches(4, "began"); c.touches(4)
    expect("second swipe: blocked", c.scroll(1, 0), "blocked")
    c.touches(3); c.touches(0)
    c.now = c.now + 0.05
    expect("second swipe trailing momentum blocked", c.scroll(0, 1), "blocked")
    c.now = c.now + 0.03
    c.base = 20
    c.touches(2, "began")
    expect("new fingers landed: scroll passes at once", c.scroll(1, 0), "passed")
    expect("blocker tap off after new fingers landed", c.taps.scroll.enabled, false)

    -- a finger bounces while the others lift: still the same swipe
    c.touches(0)
    c.base = 30
    c.touches(4, "began"); c.touches(4)
    c.touch_list({ { 31 }, { 32 }, { 33 } })                 -- one finger lifted: swipe ends
    c.now = c.now + 0.03
    c.touch_list({ { 31 }, { 32 }, { 33 }, { 39, "began" } }) -- it lands again with a new identity
    expect("bounce with swipe fingers still down: blocked", c.scroll(1, 0), "blocked")
    c.now = c.now + 0.03
    c.touch_list({ { 39 } })                                  -- the others lift, the bounced one remains
    expect("only the bounced finger left: blocked", c.scroll(2, 0), "blocked")
    c.now = c.now + 0.05
    expect("momentum after bounce: blocked", c.scroll(0, 1), "blocked")
    c.now = c.now + 0.3
    expect("after the pause: passes", c.scroll(1, 0), "passed")

    -- swipe again straight after a swipe
    c.base = 40
    c.touches(4, "began"); c.touches(4)
    c.touches(3)
    c.now = c.now + 0.02
    c.base = 50
    c.touches(4, "began")
    expect("swipe re-begun during trailing: blocked", c.scroll(2, 0), "blocked")
    c.now = c.now + 1
    expect("still blocked while that swipe is held", c.scroll(2, 0), "blocked")

    c.Swipe:stop()
    expect("after stop: scroll passes", c.scroll(1, 0), "passed")
end

do -- option off, and two finger swipes: no blocker at all
    local c = load_swipe()
    c.Swipe:start(4, function() end, false)
    expect("option off: no scroll tap", c.taps.scroll, nil)
    c.touches(4)
    expect("option off: scroll passes during a swipe", c.scroll(1, 0), "passed")
    c.Swipe:stop()
    local d = load_swipe()
    d.Swipe:start(2, function() end, true)
    expect("two finger swipes: no scroll tap", d.taps.scroll, nil)
    d.touches(2)
    expect("two finger swipes: scroll passes", d.scroll(1, 0), "passed")
    d.Swipe:stop()
end
print(string.format("scripted scenarios: %d checks, %d failures", checks, failures))

-- replay of the recording of real swipes ------------------------------------
-- the recording has finger counts but not identities: fingers that appear after
-- 150 ms without any touch are taken to be new ones touching down
if rec_path then
    local c = load_swipe()
    local swiping = false
    c.Swipe:start(4, function(_, type)
        if type == c.Swipe.BEGIN then swiping = true elseif type == c.Swipe.END then swiping = false end
    end, true)
    local swipes = 0
    local during = { blocked = 0, passed = 0 }
    local after = { blocked = 0, passed = 0 } -- up to 1 s after a swipe ended, before new fingers land
    local other = { blocked = 0, passed = 0 }
    local last_end, last_touch, was_swiping, landed_since_end = -10, -10, false, true
    local gestures = { whole = 0, split = 0 } -- scroll gestures outside swipes: delivered whole or cut
    local open = nil
    for line in io.lines(rec_path) do
        local t, n = line:match("^%s*([%d.]+) touches %-?%d+ %-> (%d+)")
        if t then
            c.now = tonumber(t); n = tonumber(n)
            local landed = n > 0 and (c.now - last_touch > 0.15)
            if n > 0 then last_touch = c.now end
            if landed then c.base = c.base + 10; landed_since_end = true end
            c.touches(n, landed and "began" or "moved")
            if was_swiping and not swiping then last_end = c.now; swipes = swipes + 1; landed_since_end = false end
            was_swiping = swiping
        else
            local ts, sp, mp = line:match("^%s*([%d.]+) scroll%s+phase=(%d+) momentum=(%d+)")
            if ts then
                c.now = tonumber(ts); sp = tonumber(sp); mp = tonumber(mp)
                local tail = (not landed_since_end) and (c.now - last_end < 1)
                local bucket = swiping and during or (tail and after or other)
                local r = c.scroll(sp, mp)
                bucket[r] = bucket[r] + 1
                if bucket == other then
                    if sp == 1 then open = { began = r, cut = false }
                    elseif open and r ~= open.began then open.cut = true end
                    if open and (sp == 4 or sp == 8) then
                        if open.cut or open.began == "blocked" then gestures.split = gestures.split + 1
                        else gestures.whole = gestures.whole + 1 end
                        open = nil
                    end
                end
            end
        end
    end
    print(string.format("replay of recorded input: %d swipes", swipes))
    print(string.format("  scroll events during a swipe:              %4d blocked, %4d passed", during.blocked, during.passed))
    print(string.format("  trailing a swipe (before new fingers):     %4d blocked, %4d passed", after.blocked, after.passed))
    print(string.format("  all other scroll events:                   %4d blocked, %4d passed", other.blocked, other.passed))
    print(string.format("  ordinary scroll gestures outside swipes:   %4d delivered whole, %d cut or blocked", gestures.whole, gestures.split))
end
