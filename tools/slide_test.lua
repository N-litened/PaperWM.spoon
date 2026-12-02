-- Runs the checkout's events.lua and swipe.lua together against a fake `hs`,
-- with windows that take time to move, to check how a swipe moves windows
-- whose applications are slow to answer.
--
-- Hammerspoon does one thing at a time. While a window is being moved nothing
-- else runs: touches wait in line and timers fire late. The loop below does the
-- same: moving a fake window puts the clock forward, and what came due
-- meanwhile is handed out afterwards, timers first or touches first.
--
-- assert(loadfile(root .. "/tools/slide_test.lua"))(root)
local root = ...

local screen_w <const> = 1728
local margin <const> = 16
local gain <const> = 4
local width <const> = 700 -- of every window

---a screen with six windows side by side and no gap, the third one focused
---@param opts { cost: (fun(id: number, now: number): number), first: "timers"|"touches", overscroll: string|nil, inertia: number|nil, coarse: number|nil }
local function world(opts)
    local w = { now = 100, timers = {}, frames = {}, next_frame = 1, taps = {}, calls = {}, tiled = 0 }

    -- timers, like NSTimer: one that is overdue fires once, and a repeating
    -- one then waits for its next turn on the beat it started with.
    -- opts.coarse: timers only fire on a beat this many seconds apart, as on a
    -- system that puts timers off to save power
    local function fake_timer(kind, interval, fn)
        local t = { kind = kind, interval = interval, fn = fn, running = true, due = w.now + interval }
        function t:stop() self.running = false; return self end
        w.timers[#w.timers + 1] = t
        return t
    end
    local function fires_at(t)
        if not opts.coarse then return t.due end
        return math.ceil(t.due / opts.coarse - 1e-9) * opts.coarse
    end
    local function timers_due()
        local due = {}
        for _, t in ipairs(w.timers) do
            if t.running and fires_at(t) <= w.now then due[#due + 1] = t end
        end
        table.sort(due, function(a, b) return a.due < b.due end)
        return due
    end
    local function fire(due)
        for _, t in ipairs(due) do
            if t.running then
                if t.kind == "after" then t.running = false end
                t.fn()
                if t.running then
                    repeat t.due = t.due + t.interval until t.due > w.now
                end
            end
        end
    end
    function w.running_timers()
        local n = 0
        for _, t in ipairs(w.timers) do if t.running then n = n + 1 end end
        return n
    end

    -- windows
    local windows, by_id, columns, positions = {}, {}, {}, {}
    local screen_frame = { x = 0, y = 25, w = screen_w, h = 1000, x2 = screen_w, y2 = 1025 }
    local left, right = margin - width, screen_w - margin -- where windows wait off screen
    for i = 1, 6 do
        local virtual = (i - 3) * width
        local win = { n = i, x = math.max(left, math.min(virtual, right)), virtual = virtual }
        function win:id() return self.n end
        function win:title() return "window " .. self.n end
        function win:frame() return { x = self.x, y = 25, w = width, h = 1000, x2 = self.x + width, y2 = 1025 } end
        function win:focus() w.focused = self end
        function win:setTopLeft(x)
            w.now = w.now + opts.cost(self.n, w.now) -- the application takes its time
            self.x = x
            -- neighbours may overlap for a moment, but must not come apart
            for j = 1, 5 do
                local gap = windows[j + 1].x - (windows[j].x + width)
                if gap > 0 then w.widest_gap = math.max(w.widest_gap or 0, gap) end
            end
            w.calls[#w.calls + 1] = { t = w.now, id = self.n, x = x }
        end
        windows[i], by_id[i], columns[i], positions[i] = win, win, { win }, virtual
    end
    w.windows, w.focused = windows, windows[3]

    local quiet = setmetatable({}, { __index = function() return function() end end })
    local names = setmetatable({}, { __index = function(_, k) return k end })
    local watcher = { new = function() return quiet end }
    local paperwm = {
        screen_margin = margin,
        overscroll = opts.overscroll or "free",
        swipe_gain = gain,
        logger = quiet,
        state = {
            windowList = function() return columns end,
            xPositions = function() return positions end,
            windowIndex = function(win) return { space = 1, col = win.n, row = 1 } end,
            uiWatcherStartAll = function() end,
            uiWatcherStart = function() end,
            uiWatcherStop = function() end,
        },
        windows = {
            Direction = { LEFT = -1, RIGHT = 1 },
            getGap = function() return 0 end,
            getFirstVisibleWindow = function()
                for _, win in ipairs(windows) do
                    if win.x >= 0 and win.x + width <= screen_w then return win end
                end
            end,
        },
        tileSpace = function() w.tiled = w.tiled + 1 end,
    }
    local fake_hs = {
        fnutils = {},
        geometry = {},
        eventtap = {
            new = function(types, fn)
                local tap = { fn = fn }
                function tap:start() return self end
                function tap:stop() return self end
                w.taps[types[1]] = tap
                return tap
            end,
            event = { types = names, properties = names },
        },
        screen = setmetatable({ watcher = watcher }, {
            __call = function() return { frame = function() return screen_frame end } end,
        }),
        spaces = { watcher = watcher, spaceDisplay = function() return "screen" end },
        timer = {
            secondsSinceEpoch = function() return w.now end,
            doEvery = function(interval, fn) return fake_timer("every", interval, fn) end,
            doAfter = function(delay, fn) return fake_timer("after", delay, fn) end,
        },
        window = {
            animationDuration = 0,
            filter = {},
            focusedWindow = function() return w.focused end,
            get = function(id) return by_id[id] end,
        },
        spoons = { resourcePath = function(file) return root .. "/" .. file end },
        math = { randomFromRange = function() return 1 end },
    }
    local env = setmetatable({ hs = fake_hs }, { __index = _G })
    function env.dofile(path) return assert(loadfile(path, "t", env))() end
    local Events = env.dofile(root .. "/events.lua")
    Events.init(paperwm)

    -- listen in on what the swipe tells PaperWM
    local handler = Events.swipeHandler(paperwm)
    w.events, w.moves, w.shown = {}, 0, 0
    Events.Swipe:start(4, function(id, type, dx, dy)
        if type == Events.Swipe.BEGIN then w.events[#w.events + 1] = "BEGIN" end
        if type == Events.Swipe.END then w.events[#w.events + 1] = "END"; w.ended_at = w.now end
        if type == Events.Swipe.MOVED then w.moves = w.moves + 1 end
        local moved, wanted = handler(id, type, dx, dy)
        w.shown = w.shown + (moved or 0)
        return moved, wanted
    end, false, opts.inertia or 0.25)

    ---fingers that will touch the trackpad at a time, at horizontal position x (0..1)
    function w.touch(at, n, x, phase)
        local touches = {}
        for i = 1, n do
            touches[i] = { identity = i, phase = phase or "moved", normalizedPosition = { x = x, y = 0.5 } }
        end
        w.frames[#w.frames + 1] = { t = at, touches = touches }
    end

    ---four fingers that move at `speed` trackpad widths per second for `seconds`,
    ---reporting every 10 ms. returns when the last touch is made, and where
    function w.swipe(speed, seconds, from)
        local t0, x0 = w.now, from or 0.5
        w.t0, w.speed = t0, speed * gain * screen_w
        w.touch(t0, 4, x0, "began")
        local n = math.floor(seconds / 0.01 + 0.5)
        for i = 1, n do w.touch(t0 + i * 0.01, 4, x0 + speed * i * 0.01) end
        w.last_touch = t0 + n * 0.01
        return w.last_touch, x0 + speed * n * 0.01
    end

    ---let time pass until `till`, handing out touches and timers as they come due
    function w.run(till)
        local timers_turn = opts.first == "timers"
        while true do
            local due = timers_due()
            local frame = w.frames[w.next_frame]
            if frame and frame.t > w.now then frame = nil end
            if #due > 0 and (timers_turn or not frame) then
                fire(due)
                timers_turn = false
            elseif frame then
                w.next_frame = w.next_frame + 1
                w.delivered = (w.delivered or 0) + 1
                w.taps.gesture.fn({ getType = function() return "gesture" end, getTouches = function() return frame.touches end })
                w.now = w.now + 0.0001 -- handling a touch takes a little time too
                timers_turn = true
            else
                -- nothing to do: sleep until the next timer or touch
                local wake = math.huge
                for _, t in ipairs(w.timers) do if t.running then wake = math.min(wake, fires_at(t)) end end
                local nxt = w.frames[w.next_frame]
                if nxt then wake = math.min(wake, nxt.t) end
                if wake > till then break end
                w.now = wake
            end
        end
        w.now = math.max(w.now, till)
    end

    ---how far behind the fingers a window was at worst when it was moved, in pixels.
    ---only moves made while the fingers were down count
    function w.worst_lag(id)
        local worst = 0
        for _, call in ipairs(w.calls) do
            if call.id == id and call.t <= w.last_touch then
                local fingers = w.speed * (call.t - w.t0)
                worst = math.max(worst, math.abs(fingers - (call.x - windows[id].virtual)))
            end
        end
        return worst
    end
    function w.times_moved(id, till)
        local n = 0
        for _, call in ipairs(w.calls) do
            if call.id == id and (not till or call.t <= till) then n = n + 1 end
        end
        return n
    end
    return w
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
local function slow(seconds) return function() return seconds end end

local speed <const> = 0.1                       -- trackpad widths per second
local pixels <const> = speed * gain * screen_w  -- the same in pixels per second: 691

-- window 4 is on screen in every scenario and never held back at an edge

for _, first in ipairs({ "timers", "touches" }) do
    local tag = " (" .. first .. " first)"

    -- 1. windows that take 8 ms each, three or four of them on screen: a move
    --    takes about 30 ms, in which three touches arrive
    do
        local w = world({ cost = slow(0.008), first = first })
        local last = w.swipe(-speed, 0.6)
        w.run(last)
        local lag, times = w.worst_lag(4), w.times_moved(4, last)
        expect("slow windows: they keep up with the fingers" .. tag, lag < 0.1 * pixels, string.format("%.0f px behind", lag))
        expect("slow windows: one move for the touches that waited" .. tag, times >= 12 and times <= 25, times .. " moves for 60 touches")
        expect("slow windows: no glide under fingers that are down" .. tag, w.moves == w.delivered - 1, string.format("%d movements for %d touches", w.moves, w.delivered - 1))
        expect("slow windows: neighbours never come apart" .. tag, not w.widest_gap, w.widest_gap and (w.widest_gap .. " px"))
        w.touch(last + 0.01, 3, 0.44)           -- a finger lifts
        w.run(last + 3)
        expect("slow windows: one BEGIN, one END" .. tag, table.concat(w.events, ",") == "BEGIN,END", table.concat(w.events, ","))
        expect("slow windows: windows end where the slide did" .. tag, w.windows[4].x == width + math.floor(w.shown + 0.5), string.format("%d vs %d", w.windows[4].x, width + math.floor(w.shown + 0.5)))
        expect("slow windows: the glide after the lift is as long as the speed calls for" .. tag, near(-w.shown - 0.6 * pixels, 0.25 * pixels, 0.2 * 0.25 * pixels), string.format("%.0f px, for %.0f", -w.shown - 0.6 * pixels, 0.25 * pixels))
        expect("slow windows: tiled once at the end" .. tag, w.tiled == 1, tostring(w.tiled))
        expect("slow windows: no timers left" .. tag, w.running_timers() == 0, tostring(w.running_timers()))
        if first == "timers" then
            print(string.format("  windows that take 8 ms each: %d moves for 60 touches, at worst %.0f px (%.0f ms) behind the fingers", times, lag, lag / pixels * 1000))
        end
    end

    -- 2. every finger lifts in the same instant while the windows are being
    --    moved: the touches just stop
    do
        local w = world({ cost = slow(0.008), first = first })
        local last = w.swipe(-speed, 0.6)
        w.run(last + 0.1)
        expect("lift while busy: gliding within 100 ms" .. tag, -w.shown > 0.6 * pixels + 10 and w.events[#w.events] == "BEGIN", string.format("%.0f px", -w.shown - 0.6 * pixels))
        w.run(last + 3)
        expect("lift while busy: the swipe ends" .. tag, w.events[#w.events] == "END")
        expect("lift while busy: full glide" .. tag, near(-w.shown - 0.6 * pixels, 0.25 * pixels, 0.2 * 0.25 * pixels), string.format("%.0f px, for %.0f", -w.shown - 0.6 * pixels, 0.25 * pixels))
        expect("lift while busy: windows end where the slide did" .. tag, w.windows[4].x == width + math.floor(w.shown + 0.5))
        expect("lift while busy: neighbours never come apart" .. tag, not w.widest_gap, w.widest_gap and (w.widest_gap .. " px"))
        expect("lift while busy: no timers left" .. tag, w.running_timers() == 0)
    end

    -- 3. windows that move at once: every touch moves them, as before
    do
        local w = world({ cost = slow(0.0005), first = first })
        local last = w.swipe(speed, 0.4)
        w.run(last)
        local lag, times = w.worst_lag(4), w.times_moved(4, last)
        expect("quick windows: a move for every touch" .. tag, times >= 39, times .. " moves for 40 touches")
        expect("quick windows: right under the fingers" .. tag, lag < 0.006 * pixels, string.format("%.1f px behind", lag))
        expect("quick windows: neighbours never come apart" .. tag, not w.widest_gap, w.widest_gap and (w.widest_gap .. " px"))
        w.touch(last + 0.01, 3, 0.54)
        w.run(last + 3)
        expect("quick windows: one BEGIN, one END" .. tag, table.concat(w.events, ",") == "BEGIN,END", table.concat(w.events, ","))
    end

    -- 4. quick windows, but one application stalls for 80 ms in the middle of
    --    the swipe: the windows catch up in one move, and nothing glides
    do
        local stalled = false
        local w
        w = world({
            cost = function(id, now)
                if id == 4 and not stalled and now > w.t0 + 0.2 then stalled = true; return 0.08 end
                return 0.0005
            end,
            first = first,
        })
        local last = w.swipe(-speed, 0.5)
        w.run(last)
        local behind = math.abs(w.speed * 0.5 - (w.windows[4].x - width))
        expect("a stall: stalled once", stalled)
        expect("a stall: no glide under fingers that are down" .. tag, w.moves == w.delivered - 1, string.format("%d movements for %d touches", w.moves, w.delivered - 1))
        expect("a stall: caught up afterwards" .. tag, behind < 0.012 * pixels, string.format("%.1f px behind", behind))
        expect("a stall: one move for the touches that waited" .. tag, w.times_moved(4, last) <= 45, w.times_moved(4, last) .. " moves")
    end
end

-- 5. pulled past the last window and released: the windows spring back to the
--    limit, in the right order on the way out and on the way back
do
    local w = world({ cost = slow(0.002), first = "timers", overscroll = "spring", inertia = 0 })
    local last, x = w.swipe(-0.5, 0.4)          -- 1380 px left, the limit is 1072
    w.run(last)
    local out = w.windows[4].x
    expect("spring: pulled past the limit, but not as far as the fingers went", out < width - 1072 and out > width - 1380, tostring(out))
    w.touch(last + 0.01, 3, x)
    w.run(last + 2)
    expect("spring: back at the limit", w.windows[4].x == width - 1072, tostring(w.windows[4].x))
    expect("spring: ended", w.events[#w.events] == "END" and w.tiled == 1)
    expect("spring: neighbours never come apart", not w.widest_gap, w.widest_gap and (w.widest_gap .. " px"))
    expect("spring: no timers left", w.running_timers() == 0)
end

-- 6. timers that all come late, every 20 ms, with nothing keeping Hammerspoon
--    busy: no glide starts while the fingers are down, and when every finger
--    lifts in the same instant the swipe still glides and ends
do
    local w = world({ cost = slow(0.0005), first = "timers", coarse = 0.02 })
    local last = w.swipe(-speed, 0.5)
    w.run(last)
    expect("late timers: no glide under fingers that are down", w.moves == w.delivered - 1, string.format("%d movements for %d touches", w.moves, w.delivered - 1))
    w.run(last + 0.1)
    expect("late timers: gliding within 100 ms of the lift", -w.shown > 0.5 * pixels + 10 and w.events[#w.events] == "BEGIN", string.format("%.0f px", -w.shown - 0.5 * pixels))
    w.run(last + 3)
    expect("late timers: the swipe ends", w.events[#w.events] == "END")
    expect("late timers: no timers left", w.running_timers() == 0)
end

print(string.format("slide scenarios: %d checks, %d failures", checks, failures))
