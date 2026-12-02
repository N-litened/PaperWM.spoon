-- Runs the checkout's swipe.lua against a fake `hs` with a manual clock and
-- manual timers, to check the glide after a swipe is released.
--
-- assert(loadfile(root .. "/tools/glide_test.lua"))(root)
local root = ...
local swipe_path = root .. "/swipe.lua"

local function load_swipe()
    local ctx = { now = 100, taps = {}, timers = {}, base = 0, log = {} }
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
    local env = setmetatable({ hs = fake_hs }, { __index = _G })
    ctx.Swipe = assert(loadfile(swipe_path, "t", env))()

    -- advance the clock, firing timers that come due
    function ctx.advance(seconds, step)
        step = step or (1 / 60)
        local target = ctx.now + seconds
        while ctx.now < target - 1e-9 do
            ctx.now = math.min(ctx.now + step, target)
            for _, t in ipairs(ctx.timers) do
                while t.running and t.due <= ctx.now + 1e-9 do
                    if t.kind == "after" then t.running = false else t.due = t.due + t.interval end
                    t.fn()
                end
            end
        end
    end
    function ctx.running_timers()
        local n = 0
        for _, t in ipairs(ctx.timers) do if t.running then n = n + 1 end end
        return n
    end

    -- fingers at horizontal position x (0..1), identities base+1 .. base+n
    function ctx.touches(n, x, phase, y)
        local t = {}
        for i = 1, n do
            t[i] = { identity = ctx.base + i, phase = phase or "moved", normalizedPosition = { x = x or 0.5, y = y or 0.5 } }
        end
        ctx.taps.gesture.fn({ getType = function() return "gesture" end, getTouches = function() return t end })
    end
    -- a swipe of four fingers moving at `speed` trackpad widths per second for `seconds`
    function ctx.swipe(speed, seconds, from)
        local x = from or 0.3
        ctx.touches(4, x, "began")
        local frames = math.floor(seconds * 60 + 0.5)
        for _ = 1, frames do
            ctx.advance(1 / 60)
            x = x + speed / 60
            ctx.touches(4, x)
        end
        return x
    end
    return ctx
end

-- a stand-in for PaperWM's handler: content that moves 1000 units per trackpad
-- width, optionally with a hard stop or a springy end at `limit`
local function content(ctx, opts)
    opts = opts or {}
    local c = { pos = 0, events = {}, moves = 0 }
    function c.callback(_, type, dx, _)
        if type == ctx.Swipe.BEGIN then c.events[#c.events + 1] = "BEGIN"
        elseif type == ctx.Swipe.END then c.events[#c.events + 1] = "END"; c.ended_at = ctx.now
        elseif type == ctx.Swipe.MOVED then
            c.moves = c.moves + 1
            local wanted = dx * 1000
            local before = c.pos
            if opts.limit and c.pos + wanted > opts.limit then
                if opts.spring then
                    local over = math.max(c.pos, opts.limit) - opts.limit
                    local room = math.max(0, opts.limit - c.pos)
                    c.pos = c.pos + room + (wanted - room) * 0.4 / (1 + over / 50) -- gives way less and less
                else
                    c.pos = opts.limit
                end
            else
                c.pos = c.pos + wanted
            end
            return c.pos - before, wanted
        end
    end
    return c
end

local failures, checks = 0, 0
local function expect(what, ok, detail)
    checks = checks + 1
    if not ok then
        failures = failures + 1
        print(string.format("  FAIL %s%s", what, detail and (": " .. detail) or ""))
    end
end
local function near(a, b, tol) return math.abs(a - b) <= tol end

-- 1. a released swipe glides on, and the distance matches speed x time constant
do
    local c = load_swipe()
    local k = content(c)
    c.Swipe:start(4, k.callback, true, 0.25)
    c.swipe(1.0, 0.3)                       -- 1 trackpad width per second = 1000 units/s
    local at_lift = k.pos
    c.touches(3, 0.6)                       -- a finger lifts
    expect("no END at lift when gliding", k.events[#k.events] == "BEGIN")
    c.advance(0.25)
    local after_tau = k.pos - at_lift
    c.advance(3)
    local glide = k.pos - at_lift
    expect("swipe ends after the glide", k.events[#k.events] == "END")
    expect("glide distance ~ speed x 0.25 s", near(glide, 250, 25), string.format("glided %.0f units", glide))
    expect("63% of the glide in the first time constant", near(after_tau / glide, 0.632, 0.06), string.format("%.2f", after_tau / glide))
    -- it ends below 30 units/s: 0.25 s x ln(1000 / 30) = 0.88 s
    expect("glide lasts about 0.9 s for this speed", near(k.ended_at - 100.3, 0.88, 0.1), string.format("%.2f s", k.ended_at - 100.3))
    expect("no timers left running", c.running_timers() == 0)
    print(string.format("  speed 1000 units/s, inertia 0.25: glided %.0f units (%.0f after 0.25 s), ended %.2f s after lift", glide, after_tau, k.ended_at - 100.3))
end

-- 2. a bigger setting glides proportionally further; direction is kept
do
    local c = load_swipe()
    local k = content(c)
    c.Swipe:start(4, k.callback, true, 0.5)
    c.swipe(-2.0, 0.3, 0.9)
    local at_lift = k.pos
    c.touches(3, 0.3)
    c.advance(6)
    local glide = k.pos - at_lift
    expect("leftward glide, twice the time constant", near(glide, -1000, 100), string.format("glided %.0f units", glide))
    expect("ended", k.events[#k.events] == "END")
end

-- 3. inertia off: the swipe ends when the fingers lift
do
    local c = load_swipe()
    local k = content(c)
    c.Swipe:start(4, k.callback, true, 0)
    c.swipe(1.0, 0.3)
    local at_lift = k.pos
    c.touches(3, 0.6)
    expect("inertia 0: END at lift", k.events[#k.events] == "END")
    c.advance(1)
    expect("inertia 0: nothing moves afterwards", k.pos == at_lift)
    expect("inertia 0: no timers", c.running_timers() == 0)
end

-- 4. fingers that rest before lifting do not glide
do
    local c = load_swipe()
    local k = content(c)
    c.Swipe:start(4, k.callback, true, 0.25)
    local x = c.swipe(1.0, 0.3)
    local at_lift = k.pos
    for _ = 1, 8 do c.advance(0.025, 0.002); c.touches(4, x, "stationary") end -- hold still: resting fingers still report
    c.touches(3, x)
    expect("rested fingers: END at lift", k.events[#k.events] == "END")
    c.advance(1)
    expect("rested fingers: no movement", k.pos == at_lift)
end

-- 5. a hard stop ends the glide at once
do
    local c = load_swipe()
    local k = content(c, { limit = 350 })
    c.Swipe:start(4, k.callback, true, 0.25)
    c.swipe(1.0, 0.3)                       -- reaches 300, would glide 250 more
    c.touches(3, 0.6)
    c.advance(3)
    expect("hard stop: content stays at the limit", k.pos == 350, tostring(k.pos))
    expect("hard stop: glide ended early", k.ended_at and k.ended_at - 100.3 < 0.2, k.ended_at and string.format("%.2f s", k.ended_at - 100.3))
end

-- 6. a springy end: the glide pushes in a little, dies quickly, then ends
do
    local c = load_swipe()
    local k = content(c, { limit = 350, spring = true })
    c.Swipe:start(4, k.callback, true, 0.25)
    c.swipe(1.0, 0.3)
    c.touches(3, 0.6)
    c.advance(3)
    local over = k.pos - 350
    expect("springy end: pushed past the limit a little", over > 2 and over < 60, string.format("%.0f units past", over))
    expect("springy end: ended sooner than a free glide", k.ended_at and k.ended_at - 100.3 < 0.8, k.ended_at and string.format("%.2f s", k.ended_at - 100.3))
    print(string.format("  springy end: glide pushed %.0f units past the limit and ended %.2f s after lift", over, k.ended_at - 100.3))
end

-- 7. swiping again during a glide carries on as the same swipe
do
    local c = load_swipe()
    local k = content(c)
    c.Swipe:start(4, k.callback, true, 0.25)
    c.swipe(1.0, 0.3)
    c.touches(3, 0.6); c.touches(0)
    c.advance(0.1)                          -- gliding
    local during = k.pos
    c.base = 10
    c.touches(2, 0.3, "began")              -- two fingers land first
    c.advance(0.03)
    expect("touch stops the glide", k.pos == during, string.format("%.1f vs %.1f", k.pos, during))
    local x = c.swipe(1.0, 0.2)             -- then all four, and swipe on
    expect("no END or second BEGIN when swiping on", #k.events == 1, table.concat(k.events, ","))
    expect("the new swipe moves the same content", near(k.pos - during, 200, 20), string.format("%.0f", k.pos - during))
    c.touches(3, x)
    c.advance(3)
    expect("ends once, after the second glide", #k.events == 2 and k.events[2] == "END", table.concat(k.events, ","))
    expect("no timers left running", c.running_timers() == 0)
end

-- 8. a touch that does not become a swipe stops the glide and ends the swipe
do
    local c = load_swipe()
    local k = content(c)
    c.Swipe:start(4, k.callback, true, 0.25)
    c.swipe(1.0, 0.3)
    c.touches(3, 0.6); c.touches(0)
    c.advance(0.1)
    local during = k.pos
    c.base = 10
    c.touches(1, 0.5, "began")              -- one finger rests on the trackpad
    c.advance(0.05)
    expect("still open during the grace time", k.events[#k.events] == "BEGIN")
    c.advance(0.3)
    expect("then the swipe ends", k.events[#k.events] == "END")
    expect("and nothing moved after the touch", k.pos == during)
end

-- 9. settle() ends a glide right away; stop() cancels without calling back
do
    local c = load_swipe()
    local k = content(c)
    c.Swipe:start(4, k.callback, true, 0.25)
    c.swipe(1.0, 0.3)
    c.touches(3, 0.6)
    c.advance(0.05)
    c.Swipe:settle()
    expect("settle: END", k.events[#k.events] == "END")
    local pos = k.pos
    c.advance(1)
    expect("settle: no movement afterwards", k.pos == pos)
    c.Swipe:settle()
    expect("settle twice: one END only", #k.events == 2)

    local d = load_swipe()
    local m = content(d)
    d.Swipe:start(4, m.callback, true, 0.25)
    d.swipe(1.0, 0.3)
    d.touches(3, 0.6)
    d.Swipe:stop()
    d.advance(1)
    expect("stop: no END callback", m.events[#m.events] == "BEGIN")
    expect("stop: no timers", d.running_timers() == 0)
end

-- 10. another finger touching down mid-swipe ends it without a glide
do
    local c = load_swipe()
    local k = content(c)
    c.Swipe:start(4, k.callback, true, 0.25)
    local x = c.swipe(1.0, 0.3)
    c.touches(5, x)
    expect("fifth finger: END, no glide", k.events[#k.events] == "END" and c.running_timers() == 0)
end

-- 11. a callback that returns nothing (no content to move) ends the glide
do
    local c = load_swipe()
    local events = {}
    c.Swipe:start(4, function(_, type) events[#events + 1] = type end, true, 0.25)
    c.swipe(1.0, 0.3)
    c.touches(3, 0.6)
    c.advance(0.1)
    expect("no content: swipe ended", events[#events] == c.Swipe.END and c.running_timers() == 0)
end


-- 12. every finger lifts in the same instant: the touches just stop. the swipe
--     must still glide and end
do
    local c = load_swipe()
    local k = content(c)
    c.Swipe:start(4, k.callback, true, 0.25)
    c.swipe(1.0, 0.3)
    local at_lift = k.pos
    c.advance(0.06, 0.002)                  -- silence
    expect("simultaneous lift: gliding within 60 ms", k.pos > at_lift + 20 and k.events[#k.events] == "BEGIN", string.format("%.0f", k.pos - at_lift))
    c.advance(3, 0.002)
    expect("simultaneous lift: swipe ends", k.events[#k.events] == "END")
    expect("simultaneous lift: full glide distance", near(k.pos - at_lift, 250, 25), string.format("%.0f", k.pos - at_lift))
    expect("simultaneous lift: no timers left", c.running_timers() == 0)
end

-- 13. fingers rest, then all lift at once: no glide, the swipe ends shortly after
do
    local c = load_swipe()
    local k = content(c)
    c.Swipe:start(4, k.callback, true, 0.25)
    local x = c.swipe(1.0, 0.3)
    for _ = 1, 12 do c.advance(0.03, 0.002); c.touches(4, x, "stationary") end -- resting fingers still report
    expect("resting fingers keep the swipe open", k.events[#k.events] == "BEGIN")
    local at_lift, t_lift = k.pos, c.now
    c.advance(0.1, 0.002)
    expect("resting lift: still open after 100 ms of silence", k.events[#k.events] == "BEGIN")
    c.advance(0.1, 0.002)
    expect("resting lift: ended within 200 ms", k.events[#k.events] == "END" and near(k.ended_at - t_lift, 0.15, 0.02), k.ended_at and string.format("%.3f", k.ended_at - t_lift))
    expect("resting lift: no glide", k.pos == at_lift)
end

-- 14. inertia off: a simultaneous lift still ends the swipe
do
    local c = load_swipe()
    local k = content(c)
    c.Swipe:start(4, k.callback, true, 0)
    c.swipe(1.0, 0.3)
    local at_lift, t_lift = k.pos, c.now
    c.advance(0.3, 0.002)
    expect("inertia 0, simultaneous lift: ended", k.events[#k.events] == "END" and near(k.ended_at - t_lift, 0.15, 0.02))
    expect("inertia 0, simultaneous lift: no movement", k.pos == at_lift)
end

-- 15. the trackpad pauses for 50 ms mid-swipe while the fingers keep moving:
--     the swipe carries on, and the content ends up where the fingers put it
do
    local c = load_swipe()
    local k = content(c)
    c.Swipe:start(4, k.callback, true, 0.25)
    local x0 = 0.2
    local x = c.swipe(1.0, 0.2, x0)
    c.advance(0.05, 0.002)                  -- no frames for 50 ms
    local during = k.pos
    x = x + 0.05
    c.touches(4, x)                         -- the same fingers report again
    expect("pause mid-swipe: glided meanwhile", during > (x - 0.05 - x0) * 1000 + 5, string.format("%.1f", during))
    expect("pause mid-swipe: content where the fingers are", near(k.pos, (x - x0) * 1000, 1.5), string.format("%.1f vs %.1f", k.pos, (x - x0) * 1000))
    for _ = 1, 6 do c.advance(1 / 60); x = x + 1 / 60; c.touches(4, x) end
    expect("pause mid-swipe: still tracking the fingers", near(k.pos, (x - x0) * 1000, 1.5), string.format("%.1f vs %.1f", k.pos, (x - x0) * 1000))
    expect("pause mid-swipe: no END, one BEGIN", #k.events == 1, table.concat(k.events, ","))
    c.touches(3, x)
    c.advance(3)
    expect("pause mid-swipe: one END after the real lift", #k.events == 2 and k.events[2] == "END", table.concat(k.events, ","))
end

-- 16. after a glide started on silence, some of the same fingers report once more
do
    local c = load_swipe()
    local k = content(c)
    c.Swipe:start(4, k.callback, true, 0.25)
    local x = c.swipe(1.0, 0.3)
    c.advance(0.04, 0.002)                  -- silence: glide starts
    c.touches(3, x)                         -- three of them show up again, leaving
    c.touches(1, x)
    c.advance(3, 0.002)
    expect("late leaving fingers: exactly one END", #k.events == 2 and k.events[2] == "END", table.concat(k.events, ","))
    expect("late leaving fingers: no timers left", c.running_timers() == 0)
end

-- 17. silence while pushing against a hard stop: nothing ends until a lift is
--     certain, and fingers that are still there carry on
do
    local c = load_swipe()
    local k = content(c, { limit = 100 })
    c.Swipe:start(4, k.callback, true, 0.25)
    local x = c.swipe(1.0, 0.3)             -- content pinned at 100
    c.advance(0.05, 0.002)                  -- 50 ms of silence
    expect("silence at a hard stop: not ended while a lift is uncertain", k.events[#k.events] == "BEGIN")
    x = x + 0.05
    c.touches(4, x)
    for _ = 1, 6 do c.advance(1 / 60); x = x + 1 / 60; c.touches(4, x) end
    expect("silence at a hard stop: swipe carried on", #k.events == 1 and k.pos == 100, table.concat(k.events, ","))
    c.advance(0.3, 0.002)                   -- now a real simultaneous lift
    expect("silence at a hard stop: ends after the real lift", #k.events == 2 and k.events[2] == "END", table.concat(k.events, ","))
    expect("silence at a hard stop: no timers left", c.running_timers() == 0)
end

-- 18. a swipe that was never seen to end is closed when the next one begins
do
    local c = load_swipe()
    local k = content(c)
    c.Swipe:start(4, k.callback, true, 0.25)
    c.swipe(1.0, 0.1)
    c.advance(1, 0.002)                     -- simultaneous lift, glide, END
    c.base = 10
    c.swipe(1.0, 0.1)
    c.advance(1, 0.002)
    expect("two swipes: BEGIN END BEGIN END", table.concat(k.events, ",") == "BEGIN,END,BEGIN,END", table.concat(k.events, ","))
end


-- 19. a vertical swipe with some sideways drift: a callback that only acts on
--     horizontal movement must not be made to glide afterwards
do
    local c = load_swipe()
    local pos, events, moves = 0, {}, 0
    c.Swipe:start(4, function(_, type, dx, dy)
        if type == c.Swipe.BEGIN then events[#events + 1] = "BEGIN"
        elseif type == c.Swipe.END then events[#events + 1] = "END"
        elseif type == c.Swipe.MOVED then
            if math.abs(dy) >= math.abs(dx) then return end -- like PaperWM's handler
            moves = moves + 1
            pos = pos + dx * 1000
            return dx * 1000, dx * 1000
        end
    end, true, 0.25)
    local x, y = 0.5, 0.2
    c.touches(4, x, "began", y)
    for _ = 1, 18 do                        -- 0.3 s: 1 width/s upward, 0.1 width/s sideways
        c.advance(1 / 60)
        x, y = x + 0.1 / 60, y + 1.0 / 60
        c.touches(4, x, "moved", y)
    end
    c.advance(1, 0.002)                     -- every finger lifts at once
    expect("vertical swipe: content never moved", pos == 0 and moves == 0, string.format("pos %.1f, %d moves", pos, moves))
    expect("vertical swipe: ended without a glide", events[#events] == "END" and c.running_timers() == 0, table.concat(events, ","))
end

-- 20. a callback that keeps Hammerspoon busy for 30 ms at a time: the three
--     touches made meanwhile arrive together afterwards. the speed of the
--     glide must come from when the fingers moved, not from how close together
--     their touches arrived
do
    local c = load_swipe()
    local k = content(c)
    c.Swipe:start(4, k.callback, true, 0.25)
    local x = 0.3
    c.touches(4, x, "began")
    for _ = 1, 10 do
        c.now = c.now + 0.03                -- busy: no timer fires, three touches wait in line
        for _ = 1, 3 do x = x + 0.01; c.touches(4, x) end
        c.advance(0.002, 0.002)             -- the timers that came due get their turn
    end
    local at_lift, moves = k.pos, k.moves
    expect("touches in bursts: no glide while they arrive", moves == 30, moves .. " movements for 30 touches")
    c.touches(3, x)
    c.advance(3)
    -- 0.03 trackpad widths every 32 ms is 937 units/s
    local glide = k.pos - at_lift
    expect("touches in bursts: glide distance ~ speed x 0.25 s", near(glide, 234, 20), string.format("glided %.0f units", glide))
    expect("touches in bursts: ended", k.events[#k.events] == "END" and c.running_timers() == 0)
end

print(string.format("glide scenarios: %d checks, %d failures", checks, failures))
