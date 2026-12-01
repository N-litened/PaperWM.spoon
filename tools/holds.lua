-- Reports which tiled windows of the running PaperWM have their move watcher
-- held stopped, and by whom ("move", "slide"). At rest nothing should be held.
-- Returns one "App=owners" word per window and the number of windows held.
--
-- return assert(loadfile(root .. "/tools/holds.lua"))()
local p = _G.spoon.PaperWM

local function upvalue(fn, name)
    local i = 1
    while true do
        local n, v = debug.getupvalue(fn, i)
        if not n then return end
        if n == name then return v end
        i = i + 1
    end
end

local holds = assert(upvalue(p.state.uiWatcherStop, "ui_holds"), "state.lua no longer keeps ui_holds")
local out, held = {}, 0
for _, columns in pairs(p.state.get().window_list) do
    for _, column in ipairs(columns) do
        for _, window in ipairs(column) do
            local owners = holds[window:id()]
            local names = {}
            if owners then
                for owner in pairs(owners) do names[#names + 1] = owner end
                held = held + 1
            end
            out[#out + 1] = window:application():name():sub(1, 8) .. "=" .. (owners and table.concat(names, "+") or "-")
        end
    end
end
return table.concat(out, " "), held
