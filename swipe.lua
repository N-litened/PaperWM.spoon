local Swipe   = {}
Swipe.__index = Swipe


-- swipe types
Swipe.BEGIN = 1
Swipe.MOVED = 2
Swipe.END   = 3


local Cache = { id = nil, direction = nil, distance = 0, size = 0, touches = {}, seen = 0 }

function Cache:clear()
    self.id = nil
    self.direction = nil
    self.distance = 0
    self.size = 0
    self.touches = {}
end

function Cache:none(touches)
    local absent = true
    for _, touch in ipairs(touches) do
        absent = absent and (self.touches[touch.identity] == nil)
    end
    return absent
end

function Cache:all(touches)
    local present = true
    for _, touch in ipairs(touches) do
        present = present and (self.touches[touch.identity] ~= nil)
    end
    return present
end

function Cache:any(touches)
    for _, touch in ipairs(touches) do
        if self.touches[touch.identity] then return true end
    end
    return false
end

function Cache:set(touches)
    self:clear()
    for i, touch in ipairs(touches) do
        self.touches[touch.identity] = {
            x = touch.normalizedPosition.x,
            y = touch.normalizedPosition.y,
            dx = 0,
            dy = 0,
        }
        self.size = i
    end
    self.id = hs.math.randomFromRange(1, 0xFFFF)
    self.seen = hs.timer.secondsSinceEpoch()
    return self.id
end

function Cache:detect(touches)
    local moved = true
    local delta = { dx = 0, dy = 0 }
    local size = 0
    for i, touch in ipairs(touches) do
        local id = touch.identity
        local x, y = touch.normalizedPosition.x, touch.normalizedPosition.y
        local dx, dy = x - assert(self.touches[id]).x, y - assert(self.touches[id]).y

        moved = moved and (touch.phase == "moved")
        delta = { dx = delta.dx + dx, dy = delta.dy + dy }
        self.touches[id] = { x = x, y = y, dx = dx, dy = dy }
        size = i
    end

    assert(self.size == size)
    delta = { dx = delta.dx / size, dy = delta.dy / size }
    self.seen = hs.timer.secondsSinceEpoch()

    return moved, delta, self.id
end

-- the trackpad also reports the finger movement of a swipe as scroll wheel
-- events: while the fingers are down, as they lift, and as momentum afterwards.
-- the window under the cursor reacts to them, for example by revealing the
-- swipe actions of a list row, so they are discarded
-- state is "idle", "swiping" while a swipe is in progress, or "trailing" after
-- a swipe ends, until the scroll events that follow it stop
local Scroll = { watcher = nil, state = "idle", last = 0 }

local scroll_wheel <const> = hs.eventtap.event.types.scrollWheel
local scroll_phase <const> = hs.eventtap.event.properties.scrollWheelEventScrollPhase
local momentum_phase <const> = hs.eventtap.event.properties.scrollWheelEventMomentumPhase

-- longest pause in seconds between scroll events that belong to the same swipe
local trail_gap <const> = 0.2

-- a swipe began: start discarding scroll events
function Scroll:block()
    if not self.watcher then return end
    if self.state == "idle" then self.watcher:start() end
    self.state = "swiping"
end

-- the swipe ended: keep discarding the scroll events that trail behind it
-- fingers: the touches of the swipe, with touch identity for keys
function Scroll:trail(fingers)
    if self.state ~= "swiping" then return end
    self.state = "trailing"
    self.fingers = fingers
    self.last = hs.timer.secondsSinceEpoch()
end

-- let scroll events through again
function Scroll:pass()
    if self.state == "idle" then return end
    self.state = "idle"
    self.fingers = nil
    self.watcher:stop()
end

-- true when the fingers of the swipe are all up and others have touched down.
-- a finger that lifts and lands again while others stay down does not count
function Scroll:landed(touches)
    local began = false
    for _, touch in ipairs(touches) do
        if self.fingers[touch.identity] then return false end
        began = began or touch.phase == "began"
    end
    return began
end

-- after the fingers lift from a swipe that was moving, the swipe keeps going by
-- itself and slows down the way scrolling does: MOVED callbacks continue with
-- ever smaller distances, and END comes when the glide is over. fingers that
-- touch down stop the glide; if they start a swipe, it carries on as the same one
-- speeds are in trackpad widths per second, like the distances of a swipe
local Glide = {
    tau = 0,       -- seconds for the speed to fall to about a third, 0 for no glide
    samples = {},  -- recent movement of the swipe, { t = time, dx = distance }
    timer = nil,   -- moves the swipe along while gliding
    grace = nil,   -- ends the swipe later, unless fingers carry it on first
    id = nil,      -- id of the swipe that is gliding
    callback = nil,
    speed = 0,
    last = 0,
    coasted = 0,   -- distance the glide has moved the swipe
    confirm = nil, -- time from which the fingers are certain to have lifted, nil if they are
}

local sample_window <const> = 0.08 -- seconds of movement before the fingers lift that set the speed
local sample_pause <const> = 0.06  -- fingers that rest longer than this before lifting do not glide
local min_speed <const> = 0.02     -- slowest swipe that glides
local max_speed <const> = 8        -- fastest glide
local min_rate <const> = 30        -- a glide ends when the content moves less than this per second
local min_dt <const> = 0.004       -- a step that comes sooner than this after the last one waits for the next
local edge_tau <const> = 0.06      -- a glide that meets resistance slows down this fast
local grace_time <const> = 0.15    -- seconds for all fingers of a swipe to touch down

-- the trackpad reports nothing at all when every finger lifts in the same
-- instant, so silence has to stand in for it. while fingers are down, resting
-- ones included, touches arrive every 10 ms or so, with pauses up to 65 ms
local lift_silence <const> = 0.025 -- moving fingers are taken to have lifted after this long without a touch
local rest_silence <const> = 0.15  -- the same for fingers that are not moving, and to be certain of a lift
local pulse_time <const> = 0.008   -- how often to check for silence during a swipe

-- while the callback is busy, moving windows for one, touches wait in line and
-- then arrive in one go, long after the fingers made them
local burst_gap <const> = 0.002    -- touches that arrive closer together than this had waited in line

-- note a movement of the swipe
-- at: when its touch arrived
function Glide:track(dx, at)
    local samples = self.samples
    local last = samples[#samples]
    if last and at - last.t < burst_gap then
        -- touches that waited in line say nothing of when the fingers moved,
        -- only that they had by now: taken apart they would look like a flick
        last.dx = last.dx + dx
        return
    end
    samples[#samples + 1] = { t = at, dx = dx }
    if #samples > 16 then table.remove(samples, 1) end
end

-- speed of the swipe over its last moments
-- at: when the fingers lifted
function Glide:velocity(at)
    local samples = self.samples
    local last = samples[#samples]
    if not last or at - last.t > sample_pause then return 0 end
    local first, distance = #samples, 0
    while first > 1 and last.t - samples[first - 1].t <= sample_window do
        distance = distance + samples[first].dx
        first = first - 1
    end
    local duration = last.t - samples[first].t
    return duration > 0 and distance / duration or 0
end

-- the fingers lifted: keep the swipe going if it was moving
-- since: when the fingers were last seen, the glide makes up the time since then
-- unsure: the trackpad went quiet, which is not yet certain to be a lift
-- returns true when a glide started, the swipe then ends when the glide does
function Glide:start(id, callback, since, unsure)
    -- a lift that is noticed late, after a wait behind a busy callback, did not come late
    local lifted = math.min(hs.timer.secondsSinceEpoch(), since + lift_silence)
    local speed = self.tau > 0 and self:velocity(lifted) or 0
    if math.abs(speed) < min_speed then return false end
    self.id, self.callback = id, callback
    self.speed = math.max(-max_speed, math.min(speed, max_speed))
    self.last = since
    self.coasted = 0
    self.confirm = unsure and since + rest_silence or nil
    self.timer = hs.timer.doEvery(1 / 60, function() self:step() end)
    return true
end

-- move the swipe along and slow down
-- first: the step that makes up for lost time, which is too short to judge the glide by
function Glide:step(first)
    local now = hs.timer.secondsSinceEpoch()
    local dt = math.min(now - self.last, 0.1)
    -- when the callback took longer than the timer waits, the next step comes
    -- on the heels of the last. so short a step moves the content by next to
    -- nothing, which must not be taken for the content coming to a stop
    if not first and dt < min_dt then return end
    self.last = now
    self.coasted = self.coasted + self.speed * dt
    -- how far the callback moved its content, and how far that was asked of it
    local moved, wanted = self.callback(self.id, Swipe.MOVED, self.speed * dt, 0)
    if not moved or not wanted or (not first and math.abs(moved) < min_rate * dt) then
        return self:finish() -- the content hardly moves any more, or can go no further
    end
    -- content that gives way less than asked is at an end and resists
    local tau = math.abs(moved) < 0.75 * math.abs(wanted) and math.min(self.tau, edge_tau) or self.tau
    self.speed = self.speed * math.exp(-dt / tau)
end

-- fingers touched down: stop moving, and end the swipe unless they start one
function Glide:pause()
    self.timer:stop()
    self.timer = nil
    self.grace = hs.timer.doAfter(grace_time, function() self:finish() end)
end

-- stop gliding without ending the swipe
function Glide:cancel()
    if self.timer then self.timer:stop() end
    if self.grace then self.grace:stop() end
    self.timer, self.grace, self.id, self.callback = nil, nil, nil, nil
end

-- stop gliding and end the swipe
-- now: end it even if the fingers are not yet certain to have lifted
function Glide:finish(now)
    local id, callback = self.id, self.callback
    if not id then return end
    local wait = (self.confirm and not now) and self.confirm - hs.timer.secondsSinceEpoch() or 0
    if wait > 0 then
        -- the trackpad may only have gone quiet: hold still until a lift is certain,
        -- the same fingers can still carry the swipe on
        if self.timer then self.timer:stop() end
        if self.grace then self.grace:stop() end
        self.timer, self.confirm = nil, nil
        self.grace = hs.timer.doAfter(wait, function() self:finish() end)
        return
    end
    self:cancel()
    Cache:clear()
    callback(id, Swipe.END, 0, 0)
end

-- timer that notices the fingers lifting when the trackpad goes quiet
local pulse = nil

local function stop_pulse()
    if pulse then pulse:stop() end
    pulse = nil
end

local function any_began(touches)
    for _, touch in ipairs(touches) do
        if touch.phase == "began" then return true end
    end
    return false
end

-- fingers: number of fingers for swipe (must be at least 2)
-- callback: function(type, distance, id) end
--           id is a unique id across callbacks for the same swipe
--           type is Swipe.type { BEGIN, MOVED, END}
--           dx change in horizontal position between 0.0 and 1.0
--           dy change in vertical position between 0.0 and 1.0
--           for MOVED it returns how far it moved its content and how far
--           that was asked of it, in any unit, so that a glide stops at an end,
--           or nothing if it ignored the movement, which then does not glide
-- block_scroll: discard the scrolling that the trackpad reports for a swipe
-- inertia: seconds for the speed of a released swipe to fall to about a third
local gesture <const> = hs.eventtap.event.types.gesture
function Swipe:start(fingers, callback, block_scroll, inertia)
    assert(fingers > 1)
    assert(callback)
    Glide.tau = inertia or 0

    -- the fingers lifted, or the trackpad went quiet: glide on if they were moving
    -- the touches are kept when unsure, in case the same fingers carry on
    local function glide_on(unsure)
        if not Glide:start(Cache.id, callback, Cache.seen, unsure) then return false end
        stop_pulse()
        Scroll:trail(Cache.touches)
        -- make up the time since the fingers were last seen right away, if there is any to speak of
        if hs.timer.secondsSinceEpoch() - Cache.seen > pulse_time then Glide:step(true) end
        return true
    end

    -- the fingers lifted without moving: the swipe is over
    local function end_swipe()
        local id = Cache.id
        stop_pulse()
        Scroll:trail(Cache.touches)
        Cache:clear()
        callback(id, Swipe.END, 0, 0)
    end

    -- fingers are down: watch for them going quiet
    -- a pulse that comes late means that something kept Hammerspoon busy, such
    -- as the callback moving windows, and that touches may be waiting in line
    -- behind it. that is not silence: taking it for a lift would start a glide
    -- under fingers that are still down. the touches get a moment to arrive.
    -- only once for each touch though: when pulses keep coming late and no
    -- touch arrives in between, none was waiting, and the silence is real
    local function watch()
        stop_pulse()
        local beat = hs.timer.secondsSinceEpoch() -- when the pulse last came
        local deaf = beat                         -- until when silence means nothing
        local excused = nil                       -- the touch last seen when a late pulse was let pass
        pulse = hs.timer.doEvery(pulse_time, function()
            local now = hs.timer.secondsSinceEpoch()
            local late = now - beat > 2 * pulse_time
            beat = now
            if late and excused ~= Cache.seen then
                excused = Cache.seen
                deaf = now + pulse_time / 2
            end
            if now < deaf then return end
            local quiet = now - Cache.seen
            if quiet > rest_silence then
                end_swipe()
            elseif quiet > lift_silence then
                glide_on(true)
            end
        end)
    end

    self.watcher = hs.eventtap.new({ gesture }, function(event)
        local type = event:getType(true)
        if type ~= gesture then return end
        local touches = event:getTouches()

        if Glide.timer and any_began(touches) then Glide:pause() end

        if #touches ~= fingers then
            if Cache.id and Cache:any(touches) then
                -- fingers of the swipe are leaving
                if Glide.id then
                    Cache:clear() -- its glide is under way already
                elseif #touches < fingers and glide_on(false) then
                    Cache:clear()
                else
                    end_swipe() -- not moving, or another finger touched down
                end
            elseif Scroll.state == "trailing" and Scroll:landed(touches) then
                Scroll:pass() -- new fingers are down, scrolling from here on is not from the swipe
            end
        elseif Cache:none(touches) then
            if Cache.id and not Glide.id then end_swipe() end -- an earlier swipe was never seen to end
            local id = Cache:set(touches)
            if Glide.id then
                Glide:cancel() -- the fingers are back before the glide ended: the swipe carries on
            else
                callback(id, Swipe.BEGIN, 0, 0)
            end
            Glide.samples = {}
            Scroll:block()
            watch()
        elseif Cache:all(touches) then
            local coasted = 0
            if Glide.id then
                -- the trackpad only went quiet: the same fingers carry on, less what the glide moved meanwhile
                coasted = Glide.coasted
                Glide:cancel()
                Scroll:block()
                watch()
            end
            local moved, delta, id = Cache:detect(touches)
            if moved or coasted ~= 0 then
                -- only movement that the callback acted on may carry on as a glide:
                -- a callback that ignores vertical swipes must not glide after one
                local used = callback(id, Swipe.MOVED, delta.dx - coasted, delta.dy)
                if moved then Glide:track(used and delta.dx or 0, Cache.seen) end
            end
        end
    end)

    -- two fingers is how the trackpad scrolls, blocking that would stop all scrolling
    if block_scroll and fingers > 2 then
        Scroll.watcher = hs.eventtap.new({ scroll_wheel }, function(event)
            -- only the trackpad reports phases, leave the mouse wheel alone
            if event:getProperty(scroll_phase) == 0 and event:getProperty(momentum_phase) == 0 then
                return false
            end
            if Scroll.state == "swiping" then return true end
            if Scroll.state == "idle" then return false end

            local now = hs.timer.secondsSinceEpoch()
            if now - Scroll.last > trail_gap then
                Scroll:pass() -- a later scroll that has nothing to do with the swipe
                return false
            end
            Scroll.last = now
            return true
        end)
    end

    Cache:clear()
    self.watcher:start()
end

-- end a swipe that is gliding, for when its content is about to be moved some other way
function Swipe:settle()
    Glide:finish(true)
end

function Swipe:stop()
    if self.watcher then
        self.watcher:stop()
        self.watcher = nil
    end
    if Scroll.watcher then
        Scroll:pass()
        Scroll.watcher = nil
    end
    stop_pulse()
    Glide:cancel()
    Cache:clear()
end

return Swipe
