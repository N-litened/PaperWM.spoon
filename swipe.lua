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

-- fingers: number of fingers for swipe (must be at least 2)
-- callback: function(type, distance, id) end
--           id is a unique id across callbacks for the same swipe
--           type is Swipe.type { BEGIN, MOVED, END}
--           dx change in horizontal position between 0.0 and 1.0
--           dy change in vertical position between 0.0 and 1.0
-- block_scroll: discard the scrolling that the trackpad reports for a swipe
local gesture <const> = hs.eventtap.event.types.gesture
function Swipe:start(fingers, callback, block_scroll)
    assert(fingers > 1)
    assert(callback)

    self.watcher = hs.eventtap.new({ gesture }, function(event)
        local type = event:getType(true)
        if type ~= gesture then return end
        local touches = event:getTouches()

        if #touches ~= fingers then
            if Cache.id and Cache:any(touches) then
                callback(Cache.id, Swipe.END, 0, 0)
                Scroll:trail(Cache.touches)
                Cache:clear()
            elseif Scroll.state == "trailing" and Scroll:landed(touches) then
                Scroll:pass() -- new fingers are down, scrolling from here on is not from the swipe
            end
        elseif Cache:none(touches) then
            callback(Cache:set(touches), Swipe.BEGIN, 0, 0)
            Scroll:block()
        elseif Cache:all(touches) then
            local moved, delta, id = Cache:detect(touches)
            if moved then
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

function Swipe:stop()
    if self.watcher then
        self.watcher:stop()
        self.watcher = nil
    end
    if Scroll.watcher then
        Scroll:pass()
        Scroll.watcher = nil
    end
end

return Swipe
