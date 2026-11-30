local Swipe   = {}
Swipe.__index = Swipe


-- swipe types
Swipe.BEGIN = 1
Swipe.MOVED = 2
Swipe.END   = 3


local Cache = { id = nil, direction = nil, distance = 0, size = 0, touches = {} }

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
    tau = 0,      -- seconds for the speed to fall to about a third, 0 for no glide
    samples = {}, -- recent movement of the swipe, { t = time, dx = distance }
    timer = nil,  -- moves the swipe along while gliding
    grace = nil,  -- ends the swipe if the fingers that stopped a glide do not start one
    id = nil,     -- id of the swipe that is gliding
    callback = nil,
    speed = 0,
    last = 0,
}

local sample_window <const> = 0.08 -- seconds of movement before the fingers lift that set the speed
local sample_pause <const> = 0.06  -- fingers that rest longer than this before lifting do not glide
local min_speed <const> = 0.02     -- slowest swipe that glides
local max_speed <const> = 8        -- fastest glide
local min_step <const> = 0.5       -- a glide ends when the content moves less than this per step
local edge_tau <const> = 0.06      -- a glide that meets resistance slows down this fast
local grace_time <const> = 0.15    -- seconds for all fingers of a swipe to touch down

-- note a movement of the swipe
function Glide:track(dx)
    local samples = self.samples
    samples[#samples + 1] = { t = hs.timer.secondsSinceEpoch(), dx = dx }
    if #samples > 16 then table.remove(samples, 1) end
end

-- speed of the swipe over its last moments
function Glide:velocity()
    local samples = self.samples
    local last = samples[#samples]
    if not last or hs.timer.secondsSinceEpoch() - last.t > sample_pause then return 0 end
    local first, distance = #samples, 0
    while first > 1 and last.t - samples[first - 1].t <= sample_window do
        distance = distance + samples[first].dx
        first = first - 1
    end
    local duration = last.t - samples[first].t
    return duration > 0 and distance / duration or 0
end

-- the fingers lifted: keep the swipe going if it was moving
-- returns true when a glide started, the swipe then ends when the glide does
function Glide:start(id, callback)
    local speed = self.tau > 0 and self:velocity() or 0
    self.samples = {}
    if math.abs(speed) < min_speed then return false end
    self.id, self.callback = id, callback
    self.speed = math.max(-max_speed, math.min(speed, max_speed))
    self.last = hs.timer.secondsSinceEpoch()
    self.timer = hs.timer.doEvery(1 / 60, function() self:step() end)
    return true
end

-- move the swipe along and slow down
function Glide:step()
    local now = hs.timer.secondsSinceEpoch()
    local dt = math.min(now - self.last, 0.05)
    self.last = now
    -- how far the callback moved its content, and how far that was asked of it
    local moved, wanted = self.callback(self.id, Swipe.MOVED, self.speed * dt, 0)
    if not moved or not wanted or math.abs(moved) < min_step then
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
function Glide:finish()
    local id, callback = self.id, self.callback
    if not id then return end
    self:cancel()
    callback(id, Swipe.END, 0, 0)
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
--           for MOVED it can return how far it moved its content and how far
--           that was asked of it, in any unit, so that a glide stops at an end
-- block_scroll: discard the scrolling that the trackpad reports for a swipe
-- inertia: seconds for the speed of a released swipe to fall to about a third
local gesture <const> = hs.eventtap.event.types.gesture
function Swipe:start(fingers, callback, block_scroll, inertia)
    assert(fingers > 1)
    assert(callback)
    Glide.tau = inertia or 0

    self.watcher = hs.eventtap.new({ gesture }, function(event)
        local type = event:getType(true)
        if type ~= gesture then return end
        local touches = event:getTouches()

        if Glide.timer and any_began(touches) then Glide:pause() end

        if #touches ~= fingers then
            if Cache.id and Cache:any(touches) then
                local id = Cache.id
                Scroll:trail(Cache.touches)
                Cache:clear()
                -- glide when fingers lifted, not when another one touched down
                if #touches > fingers or not Glide:start(id, callback) then
                    callback(id, Swipe.END, 0, 0)
                end
            elseif Scroll.state == "trailing" and Scroll:landed(touches) then
                Scroll:pass() -- new fingers are down, scrolling from here on is not from the swipe
            end
        elseif Cache:none(touches) then
            local id = Cache:set(touches)
            if Glide.id then
                Glide:cancel() -- the fingers are back before the glide ended: the swipe carries on
            else
                callback(id, Swipe.BEGIN, 0, 0)
            end
            Glide.samples = {}
            Scroll:block()
        elseif Cache:all(touches) then
            local moved, delta, id = Cache:detect(touches)
            if moved then
                Glide:track(delta.dx)
                callback(id, Swipe.MOVED, delta.dx, delta.dy)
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
    Glide:finish()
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
    Glide:cancel()
end

return Swipe
