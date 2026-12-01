-- Runs every spec file of a PaperWM checkout through run_spec.lua and prints
-- one line per file, the failures, and a total.
--
-- assert(loadfile(root .. "/tools/run_all_specs.lua"))(root)
local root = ...

local specs = {}
for file in hs.fs.dir(root .. "/spec") do
    if file:match("_spec%.lua$") then specs[#specs + 1] = file end
end
table.sort(specs)

local total_pass, total_fail = 0, 0
local real_print = print
for _, file in ipairs(specs) do
    -- run_spec.lua and the specs print: collect that, and show only what matters
    local lines = {}
    print = function(...)
        local parts = table.pack(...)
        for i = 1, parts.n do parts[i] = tostring(parts[i]) end
        lines[#lines + 1] = table.concat(parts, "\t")
    end
    local ok, err = pcall(function()
        assert(loadfile(root .. "/tools/run_spec.lua"))(root, "spec/" .. file)
    end)
    print = real_print
    if not ok then real_print("ERROR in " .. file .. ": " .. tostring(err)) end
    for _, line in ipairs(lines) do
        local passed, failed = line:match(": (%d+) passed, (%d+) failed")
        if passed then
            total_pass = total_pass + tonumber(passed)
            total_fail = total_fail + tonumber(failed)
            real_print(line)
        elseif line:find("FAIL") or line:find("raised") or line:find("could not load") or line:find("^%s+%S") then
            real_print(line)
        end
    end
end
real_print(string.format("ALL SPECS: %d files, %d passed, %d failed", #specs, total_pass, total_fail))
