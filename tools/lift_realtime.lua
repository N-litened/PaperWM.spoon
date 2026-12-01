-- Real-time check of lift detection: a second copy of swipe.lua running on
-- Hammerspoon's real timers, fed touch frames by a real 60 Hz timer, moving a
-- stand-in for the windows (no real window moves). It takes about 9 seconds.
-- Results accumulate in the global __lt: wait for __lt.done, then read the
-- lines in __lt.results.
--
-- assert(loadfile(root .. "/tools/lift_realtime.lua"))(root)
local root = ...
local swipe_path = root .. "/swipe.lua"
local now = hs.timer.secondsSinceEpoch
local gesture = hs.eventtap.event.types.gesture

__lt = { results = {}, done = false }

local function instance(inertia)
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
    local Swipe = assert(loadfile(swipe_path, "t", env))()
    local k = { pos = 0, events = {}, Swipe = Swipe }
    Swipe:start(4, function(_, type, dx)
        if type == Swipe.BEGIN then k.events[#k.events + 1] = { "BEGIN", now() }
        elseif type == Swipe.END then k.events[#k.events + 1] = { "END", now() }
        elseif type == Swipe.MOVED then
            k.pos = k.pos + dx * 1000
            k.last_move = now()
            return dx * 1000, dx * 1000
        end
    end, false, inertia)
    function k.touches(n, x, phase, base)
        local t = {}
        for i = 1, n do t[i] = { identity = (base or 0) + i, phase = phase or "moved", normalizedPosition = { x = x, y = 0.5 } } end
        taps[1].fn({ getType = function() return gesture end, getTouches = function() return t end })
    end
    return k
end

-- run steps one after another; each step is function(done) and calls done() when finished
local function sequence(steps)
    local i = 0
    local function next_step()
        i = i + 1
        if steps[i] then steps[i](next_step) else __lt.done = true end
    end
    next_step()
end

-- feed 60 Hz frames for `seconds`, position from the real clock, then call after(x, last_frame_time)
local function swipe(k, speed, seconds, phase_after, after)
    local t0, x0 = now(), 0.2
    k.touches(4, x0, "began")
    local last_x, last_t = x0, t0
    local timer
    timer = hs.timer.doEvery(1 / 60, function()
        local t = now() - t0
        if t < seconds then
            last_x, last_t = x0 + speed * t, now()
            k.touches(4, last_x)
        else
            timer:stop()
            after(last_x, last_t, x0)
        end
    end)
    __lt.keep = timer
end

sequence({
    -- A. moving fingers, every finger lifts at once
    function(done)
        local k = instance(0.25)
        swipe(k, 1.0, 0.3, nil, function(x, t_last, x0)
            local at_lift = k.pos
            local finger = (x - x0) * 1000
            local first_glide
            local watch
            watch = hs.timer.doEvery(0.002, function()
                if not first_glide and k.pos ~= at_lift then first_glide = now() - t_last end
                if now() - t_last > 1.6 then
                    watch:stop()
                    local e = k.events[#k.events]
                    __lt.results[#__lt.results + 1] = string.format(
                        "A  simultaneous lift while moving: tracked fingers to %.0f of %.0f units; glide began %.0f ms after the last touch; glided %.0f units; %s %.2f s after the last touch; events %d",
                        at_lift, finger, (first_glide or -1) * 1000, k.pos - at_lift, e[1], e[2] - t_last, #k.events)
                    k.Swipe:stop()
                    done()
                end
            end)
            __lt.keep2 = watch
        end)
    end,
    -- B. fingers come to rest (still reporting), then all lift at once
    function(done)
        local k = instance(0.25)
        swipe(k, 1.0, 0.2, nil, function(x)
            local n = 0
            local rest
            rest = hs.timer.doEvery(0.03, function()
                n = n + 1
                if n <= 15 then
                    k.touches(4, x, "stationary")
                else
                    rest:stop()
                    local open_while_resting = k.events[#k.events][1] == "BEGIN"
                    local t_last, at_lift = now(), k.pos
                    hs.timer.doAfter(0.5, function()
                        local e = k.events[#k.events]
                        __lt.results[#__lt.results + 1] = string.format(
                            "B  rest 450 ms, then lift at once: open while resting: %s; %s %.0f ms after the last touch; moved after lift: %.0f units; events %d",
                            tostring(open_while_resting), e[1], (e[2] - t_last) * 1000, k.pos - at_lift, #k.events)
                        k.Swipe:stop()
                        done()
                    end)
                end
            end)
            __lt.keep2 = rest
        end)
    end,
    -- C. inertia off, every finger lifts at once
    function(done)
        local k = instance(0)
        swipe(k, 1.0, 0.2, nil, function(_, t_last)
            local at_lift = k.pos
            hs.timer.doAfter(0.5, function()
                local e = k.events[#k.events]
                __lt.results[#__lt.results + 1] = string.format(
                    "C  inertia off, lift at once: %s %.0f ms after the last touch; moved after lift: %.0f units",
                    e[1], (e[2] - t_last) * 1000, k.pos - at_lift)
                k.Swipe:stop()
                done()
            end)
        end)
    end,
    -- D. a long swipe on real timers: does the content stay with the fingers, and is it ever cut?
    function(done)
        local k = instance(0.25)
        swipe(k, 0.5, 2.0, nil, function(x, t_last, x0)
            local at_lift, finger, events = k.pos, (x - x0) * 1000, #k.events
            hs.timer.doAfter(1.5, function()
                local e = k.events[#k.events]
                __lt.results[#__lt.results + 1] = string.format(
                    "D  2 s swipe: content at %.1f, fingers at %.1f units at lift; BEGIN/END events during the swipe: %d (1 = never cut); then %s",
                    at_lift, finger, events, e[1])
                k.Swipe:stop()
                done()
            end)
        end)
    end,
})
