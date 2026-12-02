local Fnutils <const> = hs.fnutils
local Geometry <const> = hs.geometry
local LeftMouseDown <const> = hs.eventtap.event.types.leftMouseDown
local LeftMouseDragged <const> = hs.eventtap.event.types.leftMouseDragged
local LeftMouseUp <const> = hs.eventtap.event.types.leftMouseUp
local MouseEventDeltaX <const> = hs.eventtap.event.properties.mouseEventDeltaX
local MouseEventDeltaY <const> = hs.eventtap.event.properties.mouseEventDeltaY
local ScrollWheel <const> = hs.eventtap.event.types.scrollWheel
local ScrollWheelEventDeltaAxis1 <const> = hs.eventtap.event.properties.scrollWheelEventDeltaAxis1
local ScrollWheelEventDeltaAxis2 <const> = hs.eventtap.event.properties.scrollWheelEventDeltaAxis2
local FlagsChanged <const> = hs.eventtap.event.types.flagsChanged
local Screen <const> = hs.screen
local Spaces <const> = hs.spaces
local Timer <const> = hs.timer
local Window <const> = hs.window
local WindowFilter <const> = hs.window.filter

local Events = {}
Events.__index = Events

---initialize module with reference to PaperWM
---@param paperwm PaperWM
function Events.init(paperwm)
    Events.PaperWM = paperwm
    Events.Swipe = dofile(hs.spoons.resourcePath("swipe.lua"))
end

---refresh window layout on screen change
local screen_watcher = Screen.watcher.new((function()
    local pending_timer = nil
    return function()
        if not pending_timer then
            pending_timer = Timer.doAfter(Window.animationDuration, function()
                pending_timer = nil
                Events.PaperWM.logger.d("refreshing window layout on screen change")
                Events.PaperWM.windows.refreshWindows()
            end)
        end
    end
end)())

---track spaces on space changed
local space_watcher = Spaces.watcher.new(function(spaceID) Events.PaperWM.space.Tracker.trackSpaces(spaceID) end)

---timers that are waiting to fire, with the timer for keys. a timer has to be
---kept somewhere until it fires: one that nothing refers to is garbage
---collected, and then it never does
local waiting = {}

---call a function after a delay, as hs.timer.doAfter does, keeping the timer until then
---@param delay number seconds to wait
---@param fn function
local function call_after(delay, fn)
    local timer
    timer = Timer.doAfter(delay, function()
        if timer then waiting[timer] = nil end
        fn()
    end)
    if timer then waiting[timer] = true end
end

---timer that waits for the mouse button to come up after a window is dragged
local drag_timer = nil

---tile the space of a window again once the mouse button is released
---while the button is down the window is left where the mouse puts it
---@param self PaperWM
---@param window Window
local function tile_after_drag(self, window)
    if drag_timer then return end
    drag_timer = Timer.doEvery(0.1, function()
        if hs.eventtap.checkMouseButtons().left then return end
        drag_timer:stop()
        drag_timer = nil
        local spaces = Spaces.windowSpaces(window)
        if spaces and spaces[1] then self:tileSpace(spaces[1]) end
    end)
end

---callback for window events
---@param window Window
---@param event string name of the event
---@param self PaperWM
function Events.windowEventHandler(window, event, self)
    if not window["id"] then
        self.logger.ef("no id method for window %s in windowEventHandler", window)
        return
    end

    -- the title is a round trip to the window's application, and this runs for
    -- every move of a window: only ask for it if the message is logged (4: debug)
    if self.logger.getLogLevel() >= 4 then
        self.logger.df("%s for [%s]: %d", event, window:title(), window:id())
    end
    local space, anchor_window, dragging = nil, nil, false

    --[[ When a new window is created, We first get a windowVisible event but
    without a Space. Next we receive a windowFocused event for the window, but
    this also sometimes lacks a Space. Our approach is to store the window
    pending a Space in the pending_window variable and set a timer to try to add
    the window again later. Also schedule the windowFocused handler to run later
    after the window was added ]]
    --

    if self.floating.isFloating(window) then
        -- this event is only meaningful for floating windows
        if event == "windowDestroyed" then
            self.floating.removeFloating(window)
        end
        -- no other events are meaningful for floating windows
        return
    end

    if event == "windowFocused" then
        if self.state.pending_window and window == self.state.pending_window then
            call_after(Window.animationDuration,
                function()
                    self.logger.vf("pending window timer for %s", window)
                    Events.windowEventHandler(window, event, self)
                end)
            return
        end
        if self.state.prev_focused_window == window then
            self.logger.df("ignoring already focused window: [%s]: %d", window:title(), window:id())
            return
        end
        self.state.prev_focused_window = window -- for addWindow()
        space, anchor_window = Spaces.windowSpaces(window)[1], window
    elseif event == "windowVisible" or event == "windowUnfullscreened" then
        space, anchor_window = self.windows.addWindow(window), window
        if self.state.pending_window and window == self.state.pending_window then
            self.state.pending_window = nil -- tried to add window for the second time
        elseif not space then
            self.state.pending_window = window
            call_after(Window.animationDuration,
                function()
                    Events.windowEventHandler(window, event, self)
                end)
            return
        end
    elseif event == "windowNotVisible" then
        space, anchor_window = self.windows.removeWindow(window)
    elseif event == "windowFullscreened" then
        space = self.windows.removeWindow(window, true) -- don't focus new window if fullscreened
    elseif event == "AXWindowMoved" or event == "AXWindowResized" then
        space = Spaces.windowSpaces(window)[1]
        -- with a limit at the first and last window, a window moved or resized
        -- with the mouse is not pulled back until the button comes up
        dragging = (self.overscroll == "stop" or self.overscroll == "spring")
            and hs.eventtap.checkMouseButtons().left == true
    end

    if space then self:tileSpace(space, anchor_window, dragging) end
    if space and dragging then tile_after_drag(self, window) end
end

---map window id to the Window objects already tracked for a space
---hs.window.get(id) queries every running application over accessibility,
---which takes seconds per call when any application is slow to respond
---@param self PaperWM
---@param space Space
---@return table<number, Window>
local function tiled_windows_by_id(self, space)
    local by_id = {}
    for _, column in ipairs(self.state.windowList(space)) do
        for _, window in ipairs(column) do
            local id = window:id()
            if id then by_id[id] = window end
        end
    end
    return by_id
end

---spring back animation for windows released past the first or last window
local spring_back = nil ---@type { timer: userdata, complete: fun() }|nil

---distance to move windows that are pushed past the first or last window
---same curve as an iOS scroll view: follows closely at first, then flattens out
---@param over number distance pushed past the limit
---@param stretch number distance the result approaches but never reaches
---@return number
local function rubber_band(over, stretch)
    local stiffness <const> = 0.55
    return (1 - (1 / ((over * stiffness / stretch) + 1))) * stretch
end

---coroutine to slide all windows in a space by dx
---resuming it with a distance yields how far the windows moved in response
---@param self PaperWM
---@param space Space
---@param screen_frame Frame
local function slide_windows(self, space, screen_frame)
    -- windows from the previous slide may still be gliding or springing back
    Events.Swipe:settle()
    if spring_back then spring_back.complete() end

    local left_margin  = screen_frame.x + self.screen_margin
    local right_margin = screen_frame.x2 - self.screen_margin

    -- a slide that was never seen to finish must not keep watchers stopped
    self.state.uiWatcherStartAll("slide")

    -- cache windows, frame, and virtual x positions because window lookup is expensive
    -- stop window watchers
    local windows      = {}
    local tiled        = tiled_windows_by_id(self, space)
    local first_x      = math.huge  -- virtual left edge of the first window
    local last_x2      = -math.huge -- virtual right edge of the last window
    for id, x in pairs(self.state.xPositions(space)) do
        local window = tiled[id] or Window.get(id)
        if window then
            self.state.uiWatcherStop(id, "slide")
            local frame = window:frame()
            table.insert(windows, { window = window, frame = frame, x = x })
            first_x = math.min(first_x, x)
            last_x2 = math.max(last_x2, x + frame.w)
        end
    end

    -- how far the windows may move left (min_shift) and right (max_shift) of where they started
    -- "stop" and "spring" keep the first window at the left of the screen and the last at the right
    local min_shift, max_shift = -math.huge, math.huge
    local spring = self.overscroll == "spring"
    if #windows > 0 and (spring or self.overscroll == "stop") then
        max_shift = math.max(0, screen_frame.x + self.windows.getGap("left") - first_x)
        min_shift = math.min(0, screen_frame.x2 - self.windows.getGap("right") - last_x2)
    end
    local reach <const> = spring and screen_frame.w or 0 -- distance past the limits a slide is followed
    local stretch <const> = screen_frame.w / 5           -- distance past the limits windows can be pulled

    -- windows are moved one after another, from left to right or the reverse
    table.sort(windows, function(a, b) return a.x < b.x end)

    local placed = 0 -- distance the windows have been moved from where they started

    ---move every window by a distance from where it started
    ---@param shift number
    local function move(shift)
        shift = math.floor(shift + 0.5)
        -- the window at the back goes first and each one closes up on the next.
        -- that way two windows overlap until both have moved. the other way
        -- round a strip of the desktop would show between them, on every move
        local from, to, step = 1, #windows, 1
        if shift < placed then from, to, step = #windows, 1, -1 end
        for i = from, to, step do
            local item = windows[i]
            local x = math.max(left_margin - item.frame.w, math.min(item.x + shift, right_margin))
            if x ~= item.frame.x then
                item.frame.x = x
                item.window:setTopLeft(x, item.frame.y) -- avoid the animationDuration
            end
        end
        placed = shift
    end

    local shift, shown = 0, 0 -- distance asked for by the slide, and distance the windows are to be moved
    local moved = 0           -- change in the distance the windows are to be moved for the last dx

    -- moving a window means waiting for its application to answer, and nothing
    -- else happens meanwhile: touches wait in line. moving the windows again
    -- for each touch that waited would take longer than the touches took to
    -- arrive, and the windows would fall ever further behind the fingers. so
    -- right after a move the windows stay put for a moment, in which the touches
    -- that waited are taken in, and then move once, to where the last one leads
    local pause <const> = 0.002  -- seconds the windows stay put after a move
    local settled = -math.huge   -- when the last move was over
    local catch_up = nil         -- timer for the move that follows the pause

    ---move the windows to where the slide has got to
    local function place()
        if catch_up then catch_up:stop() end
        catch_up = nil
        move(shown)
        settled = Timer.secondsSinceEpoch()
    end

    while true do
        local dx = coroutine.yield(moved)
        if not dx then break end

        moved = 0
        if dx ~= 0 then
            local before = shown
            shift = math.max(min_shift - reach, math.min(shift + dx, max_shift + reach))
            if shift > max_shift then
                shown = max_shift + rubber_band(shift - max_shift, stretch)
            elseif shift < min_shift then
                shown = min_shift - rubber_band(min_shift - shift, stretch)
            else
                shown = shift
            end
            moved = shown - before
            -- with a move already on its way there is nothing to do: it goes to here
            if not catch_up then
                if Timer.secondsSinceEpoch() - settled >= pause then
                    place()
                else
                    catch_up = Timer.doAfter(pause, place)
                end
            end
        end
    end
    if catch_up then place() end -- the slide is over: do not leave the windows short of where it ended

    ---restart window watchers and ensure a focused window is on screen
    local function finish()
        -- start window watchers
        for _, item in ipairs(windows) do self.state.uiWatcherStart(item.window:id(), "slide") end
        windows = nil -- force collection

        -- ensure a focused window is on screen
        local focused_window = Window.focusedWindow()
        if focused_window then
            local frame = focused_window:frame()
            local visible_window = (function()
                if frame.x < screen_frame.x then
                    return self.windows.getFirstVisibleWindow(space, screen_frame,
                        self.windows.Direction.LEFT)
                elseif frame.x2 > screen_frame.x2 then
                    return self.windows.getFirstVisibleWindow(space, screen_frame,
                        self.windows.Direction.RIGHT)
                end
            end)()
            if visible_window and visible_window ~= focused_window then
                -- tile here rather than when the focus event arrives: none arrives
                -- if the focus does not take, and the positions the next slide
                -- starts from would then be the ones from before this slide
                visible_window:focus()
                self.state.prev_focused_window = visible_window
                self:tileSpace(space, visible_window)
            else
                self:tileSpace(space)  -- retile with same focused window
            end
        else
            self.logger.e("no focused window at end of swipe")
        end
    end

    local rest = math.max(min_shift, math.min(shown, max_shift))
    if rest == shown then
        finish()
    else
        -- released past the first or last window: ease back to the limit before finishing
        local duration <const> = 0.25
        local start <const> = Timer.secondsSinceEpoch()
        local timer
        local function complete()
            timer:stop()
            spring_back = nil
            move(rest)
            finish()
        end
        timer = Timer.doEvery(1 / 60, function()
            local progress = (Timer.secondsSinceEpoch() - start) / duration
            if progress >= 1 then return complete() end
            move(shown + (rest - shown) * (1 - (1 - progress) ^ 3))
        end)
        spring_back = { timer = timer, complete = complete }
    end

    while true do
        self.logger.ef("resumed finished slide_windows coroutine with: %s", coroutine.yield())
    end
end

---generate callback function for touchpad swipe gesture event
---@param self PaperWM
function Events.swipeHandler(self)
    -- saved upvalues between callback function calls
    local swipe_coro, screen_frame = nil, nil

    ---callback for touchpad swipe gesture event
    ---@param id number unique id across callbacks for the same swipe
    ---@param type number one of Swipe.BEGIN, Swipe.MOVED, Swipe.END
    ---@param dx number change in horizontal position since last callback: between 0 and 1
    ---@param dy number change in vertical position since last callback: between 0 and 1
    ---@return number|nil moved distance the windows moved, for Swipe.MOVED
    ---@return number|nil wanted distance the windows were asked to move, for Swipe.MOVED
    return function(id, type, dx, dy)
        if type == Events.Swipe.BEGIN then
            self.logger.df("new swipe: %d", id)

            -- use focused window for space to scroll windows
            local focused_window = Window.focusedWindow()
            if not focused_window then
                self.logger.d("focused window not found")
                return
            end

            local focused_index = self.state.windowIndex(focused_window)
            if not focused_index then
                self.logger.e("focused index not found")
                return
            end

            local screen = Screen(Spaces.spaceDisplay(focused_index.space))
            if not screen then
                self.logger.e("no screen for space")
                return
            end

            -- cache upvalues
            screen_frame = screen:frame()
            swipe_coro = coroutine.wrap(slide_windows)
            swipe_coro(self, focused_index.space, screen_frame)
        elseif swipe_coro and type == Events.Swipe.END then
            self.logger.df("swipe end: %d", id)
            swipe_coro(nil)
            swipe_coro = nil
        elseif swipe_coro and screen_frame and type == Events.Swipe.MOVED then
            if math.abs(dy) >= math.abs(dx) then return end -- horizontal swipes only
            dx = self.swipe_gain * dx * screen_frame.w
            return swipe_coro(dx), dx
        end
    end
end

---generate callback function for mouse events
---@param self PaperWM
function Events.mouseHandler(self)
    local lift_window, drag_coro = nil, nil

    ---find a Window under the mouse cursor
    ---@param event userdata
    ---@return Window|nil
    local function windowUnderCursor(event)
        local cursor = Geometry.new(event:location())
        local screen = Fnutils.find(Screen.allScreens(), function(screen) return cursor:inside(screen:frame()) end)
        if not screen then return end
        local space = Spaces.activeSpaceOnScreen(screen)
        if not space then return end
        local tiled = tiled_windows_by_id(self, space)
        for id, _ in pairs(self.state.xPositions(space)) do
            local window = tiled[id] or Window.get(id)
            if window and cursor:inside(window:frame()) then return window end
        end
    end

    ---callback for mouse event
    ---@param event userdata
    ---@return boolean delete or propagate event
    return function(event)
        local delete_event = false
        local type = event:getType()
        if type == LeftMouseDown then
            local flags = event:getFlags()
            if self.drag_window and flags:containExactly(self.drag_window) then
                local drag_window = windowUnderCursor(event)
                if drag_window then
                    local index = self.state.windowIndex(drag_window)
                    if not index then
                        self.logger.e("drag window index not found")
                        return delete_event
                    end
                    local screen = Screen(Spaces.spaceDisplay(index.space))
                    if not screen then
                        self.logger.e("no screen for space")
                        return delete_event
                    end
                    drag_coro = coroutine.wrap(slide_windows)
                    drag_coro(self, index.space, screen:frame())
                    self.logger.df("drag window start for: %s", drag_window)
                    delete_event = true
                end
            elseif self.lift_window and flags:containExactly(self.lift_window) then
                -- get window from cursor location, set window to floating, tile
                lift_window = windowUnderCursor(event)
                if lift_window then
                    self.floating.toggleFloating(lift_window)
                    self.logger.df("lift window start for: %s", lift_window)
                    delete_event = true -- with no window to lift, the click is not ours to take
                end
            end
        elseif type == LeftMouseDragged then
            if drag_coro then
                drag_coro(event:getProperty(MouseEventDeltaX))
                delete_event = true
            elseif lift_window then
                local frame = lift_window:frame()
                lift_window:setTopLeft(
                    frame.x + event:getProperty(MouseEventDeltaX),
                    frame.y + event:getProperty(MouseEventDeltaY)
                )
                delete_event = true
            end
        elseif type == LeftMouseUp then
            if drag_coro then
                self.logger.df("drag window stop")
                drag_coro(nil)
                drag_coro = nil
                delete_event = true
            elseif lift_window then
                -- set window to not floating, tile
                self.logger.d("lift window stop")
                -- the window goes where it was dropped: addWindow would otherwise
                -- put it next to the window that had focus before the lift
                self.state.prev_focused_window = nil
                self.floating.toggleFloating(lift_window)
                lift_window = nil
                delete_event = true
            end
        end
        return delete_event
    end
end

---generate callback for scroll wheel events
---@param self PaperWM
function Events.scrollHandler(self)
    local flags_watcher, scroll_coro = nil, nil

    ---callback for scroll wheel event
    ---@param event userdata
    ---@return boolean delete or propagate event
    return function(event)
        local delete_event = false
        if self.scroll_window and event:getType() == ScrollWheel
            and event:getFlags():containExactly(self.scroll_window or {}) then
            delete_event = true
            if not scroll_coro then
                self.logger.d("scroll window start")

                local focused_window = Window.focusedWindow()
                if not focused_window then
                    self.logger.d("focused window not found")
                    return delete_event
                end

                local focused_index = self.state.windowIndex(focused_window)
                if not focused_index then
                    self.logger.e("focused index not found")
                    return delete_event
                end

                local screen = Screen(Spaces.spaceDisplay(focused_index.space))
                if not screen then
                    self.logger.e("no screen for space")
                    return delete_event
                end

                scroll_coro = coroutine.wrap(slide_windows)
                scroll_coro(self, focused_index.space, screen:frame())
            else
                local deltaAxis1 = event:getProperty(ScrollWheelEventDeltaAxis1)
                local deltaAxis2 = event:getProperty(ScrollWheelEventDeltaAxis2)
                local delta = (math.abs(deltaAxis1) > math.abs(deltaAxis2)) and deltaAxis1 or deltaAxis2
                scroll_coro(delta * (self.scroll_gain or 1))
            end
            if not flags_watcher then
                flags_watcher = hs.eventtap.new({ FlagsChanged },
                    function(event) ---@diagnostic disable-line:redefined-local
                        if not event:getFlags():contain(self.scroll_window or {}) then
                            self.logger.d("scroll window stop")
                            assert(scroll_coro)(nil)
                            assert(flags_watcher):stop()
                            scroll_coro = nil
                            flags_watcher = nil
                        end
                        return false -- forward event
                    end):start()
            end
        end
        return delete_event
    end
end

---start monitoring for window events
function Events.start()
    -- listen for window events
    Events.PaperWM.window_filter:subscribe({
        WindowFilter.windowFocused, WindowFilter.windowVisible,
        WindowFilter.windowNotVisible, WindowFilter.windowFullscreened,
        WindowFilter.windowUnfullscreened, WindowFilter.windowDestroyed,
    }, function(window, _, event) Events.windowEventHandler(window, event, Events.PaperWM) end)

    -- watch for external monitor plug / unplug
    screen_watcher:start()
    space_watcher:start()

    -- recognize horizontal touchpad swipe gestures
    if Events.PaperWM.swipe_fingers > 1 then
        Events.Swipe:start(Events.PaperWM.swipe_fingers, Events.swipeHandler(Events.PaperWM),
            Events.PaperWM.swipe_block_scroll, Events.PaperWM.swipe_inertia)
    end

    -- register a mouse event watcher if the drag window or lift window hotkeys are set
    if Events.PaperWM.drag_window or Events.PaperWM.lift_window then
        Events.mouse_watcher = hs.eventtap.new({ LeftMouseDown, LeftMouseDragged, LeftMouseUp },
            Events.mouseHandler(Events.PaperWM)):start()
    end

    -- register a scroll wheel watcher if the scroll_window hotkey is set
    if Events.PaperWM.scroll_window then
        Events.scroll_watcher = hs.eventtap.new({ ScrollWheel },
            Events.scrollHandler(Events.PaperWM)):start()
    end
end

---stop monitoring for window events
function Events.stop()
    -- stop events
    Events.PaperWM.window_filter:unsubscribeAll()
    Events.PaperWM.state.uiWatcherStopAll()
    screen_watcher:stop()
    space_watcher:stop()

    -- stop listening for touchpad swipes
    Events.Swipe:stop()

    -- stop listening for mouse events
    if Events.mouse_watcher then Events.mouse_watcher:stop() end

    -- stop listening for scroll events
    if Events.scroll_watcher then Events.scroll_watcher:stop() end

    -- stop a spring back animation
    if spring_back then
        spring_back.timer:stop()
        spring_back = nil
    end

    -- stop waiting for the end of a mouse drag
    if drag_timer then
        drag_timer:stop()
        drag_timer = nil
    end

    -- stop timers for windows that were waiting to be added
    for timer in pairs(waiting) do timer:stop() end
    waiting = {}
end

return Events
