-- Minimal stand-in for busted, to run a PaperWM spec file inside Hammerspoon's
-- Lua without touching Hammerspoon's own globals. Everything the spec and the
-- modules it loads see as a global lives in a private environment.
--
-- assert(loadfile(root .. "/tools/run_spec.lua"))(root, "spec/tiling_spec.lua")
local root, spec = ...

local env = setmetatable({}, { __index = _G })
env._G = env
env.package = { preload = {}, loaded = {}, path = package.path, cpath = package.cpath }

local function resolve(path)
    if path:sub(1, 1) == "/" then return path end
    return root .. "/" .. path:gsub("^%./", "")
end

function env.dofile(path)
    return assert(loadfile(resolve(path), "t", env))()
end

function env.require(name)
    local loaded = env.package.loaded
    if loaded[name] == nil then
        local value
        local loader = env.package.preload[name]
        if loader then
            value = loader(name)
        elseif name == "luassert.spy" then
            return env.spy
        else
            -- busted runs from the checkout, where package.path finds ./<name>.lua
            local file = io.open(resolve(name .. ".lua"))
            if not file then return require(name) end
            file:close()
            value = env.dofile(name .. ".lua")
        end
        loaded[name] = value == nil and true or value
    end
    return loaded[name]
end

-- assertions -----------------------------------------------------------------
local function same(a, b, seen)
    if a == b then return true end
    if type(a) ~= "table" or type(b) ~= "table" then return false end
    seen = seen or {}
    if seen[a] == b then return true end -- tables that refer back to themselves
    seen[a] = b
    for k, v in pairs(a) do if not same(v, b[k], seen) then return false end end
    for k in pairs(b) do if a[k] == nil then return false end end
    return true
end
local function fail(msg) error(msg, 3) end
local assertions = setmetatable({
    are = {
        equal = function(want, got) if want ~= got then fail(("expected %s, got %s"):format(tostring(want), tostring(got))) end end,
        same = function(want, got) if not same(want, got) then fail("tables differ") end end,
    },
    is_true = function(v) if v ~= true then fail("expected true, got " .. tostring(v)) end end,
    is_false = function(v) if v ~= false then fail("expected false, got " .. tostring(v)) end end,
    is_nil = function(v) if v ~= nil then fail("expected nil, got " .. tostring(v)) end end,
    is_not_nil = function(v) if v == nil then fail("expected a value, got nil") end end,
}, { __call = function(_, v, msg) return assert(v, msg) end })

-- spies ----------------------------------------------------------------------
local Spy = {}
Spy.__index = Spy
Spy.__call = function(self, ...)
    self.calls[#self.calls + 1] = table.pack(...)
    if self.fn then return self.fn(...) end
end
local function new_spy(fn) return setmetatable({ calls = {}, fn = fn }, Spy) end
function Spy:revert() if self.owner then self.owner[self.key] = self.fn end end
function Spy:clear() self.calls = {} end
env.spy = {
    new = new_spy,
    on = function(owner, key)
        local s = new_spy(owner[key])
        s.owner, s.key = owner, key
        owner[key] = s
        return s
    end,
}
local function called_with(s, ...)
    local want = table.pack(...)
    for _, call in ipairs(s.calls) do
        local ok = call.n == want.n
        for i = 1, want.n do ok = ok and same(want[i], call[i]) end
        if ok then return true end
    end
    return false
end
local function spy_assertions(s)
    local function called(n)
        if n then
            if #s.calls ~= n then fail(("expected %d calls, got %d"):format(n, #s.calls)) end
        elseif #s.calls == 0 then
            fail("expected the spy to be called")
        end
    end
    local function not_called() if #s.calls ~= 0 then fail(("expected no calls, got %d"):format(#s.calls)) end end
    return {
        was = {
            called = called,
            not_called = not_called,
            called_with = function(...) if not called_with(s, ...) then fail("no call with the expected arguments") end end,
        },
        was_not = {
            called = not_called,
            called_with = function(...) if called_with(s, ...) then fail("unexpected call with those arguments") end end,
        },
        was_not_called = not_called,
    }
end
assertions.spy = spy_assertions
rawset(env, "assert", assertions)

-- describe / it --------------------------------------------------------------
local scopes, names = {}, {}
local passed, failed = 0, {}

function env.describe(name, fn)
    table.insert(scopes, { before = {}, after = {} })
    table.insert(names, name)
    fn()
    table.remove(scopes)
    table.remove(names)
end
function env.before_each(fn) table.insert(scopes[#scopes].before, fn) end
function env.after_each(fn) table.insert(scopes[#scopes].after, fn) end

function env.it(name, fn)
    local finals = {}
    env.finally = function(f) table.insert(finals, f) end
    local ok, err = pcall(function()
        for _, scope in ipairs(scopes) do for _, f in ipairs(scope.before) do f() end end
        fn()
    end)
    for i = #scopes, 1, -1 do for _, f in ipairs(scopes[i].after) do pcall(f) end end
    for _, f in ipairs(finals) do pcall(f) end
    if ok then
        passed = passed + 1
    else
        table.insert(failed, table.concat(names, " > ") .. " > " .. name .. "\n      " .. tostring(err))
    end
end

local chunk, load_err = loadfile(resolve(spec), "t", env)
if not chunk then
    print("could not load " .. spec .. ": " .. tostring(load_err))
    return
end
local ok, err = pcall(chunk)
if not ok then print("spec raised outside a test: " .. tostring(err)) end
print(("%s: %d passed, %d failed"):format(spec, passed, #failed))
for _, f in ipairs(failed) do print("  FAIL " .. f) end
print("Hammerspoon's own hs untouched:", type(hs.reload) == "function")
