-- A Lua module swapped in a running game: which names are taken, what moves into the old table, what stays
-- (devtools/reload.lua)
package.path = "./?.lua;" .. package.path

local Reload = require "devtools.reload"
local check = require "test.check"
local eq = check.eq

-- Module names
eq("dotted path", Reload.is_module_name("game.sim"), true)
eq("hyphen", Reload.is_module_name("game.valley.ui.top-bar"), true)
eq("empty part", Reload.is_module_name("game..sim"), false)
eq("dot at the end", Reload.is_module_name("game.sim."), false)
eq("slash", Reload.is_module_name("game/sim"), false)
eq("empty", Reload.is_module_name(""), false)
eq("not a string", Reload.is_module_name(42), false)
eq("too long", Reload.is_module_name(string.rep("a", 201)), false)

-- The old table gets the new functions and the new fields, its data stays
local function old_greet()
	return "old"
end

local old = { greet = old_greet, count = 5, cache = { a = 1 } }
local holder = old
local loaded = { ["game.mod"] = old }
local runs = 0

local function load_fresh(name)
	runs = runs + 1
	eq("require sees no old value", loaded[name], nil)
	local fresh = {
		greet = function()
			return "new"
		end,
		count = 0,
		cache = {},
		added = "yes",
	}
	loaded[name] = fresh

	return fresh
end

local item = Reload.reload("game.mod", loaded, load_fresh)
eq("result", item.result, "patched")
eq("fields", item.fields, 2)
eq("code ran once", runs, 1)
eq("the same table in package.loaded", loaded["game.mod"], old)
eq("a holder sees the new function", holder.greet(), "new")
eq("data stays", holder.count, 5)
eq("cache stays", holder.cache.a, 1)
eq("new field", holder.added, "yes")

-- A module as games write it: its functions reach data and hooks through `M.x`, the game sets hooks from its scripts
local MODULE_CODE = [[
local M = {}
M.save = nil
M.play = function() return "default" end
function M.get() return M.save end
function M.set(value) M.save = value end
function M.emit() return M.on_event and M.on_event() or "nobody" end
function M.time() return M.play() end
return M
]]

local mod_loaded = {}

local function load_module(name)
	local value = assert(loadstring(MODULE_CODE, "@game/sim.lua"))()
	mod_loaded[name] = value

	return value
end

local sim = load_module("game.sim")
sim.set("saved")
sim.on_event = function()
	return "game"
end
sim.play = function()
	return "game time"
end

local sim_item = Reload.reload("game.sim", mod_loaded, load_module)
eq("module patched", sim_item.result, "patched")
eq("the module's functions moved, the game's hook did not", sim_item.fields, 4)
eq("the same table", mod_loaded["game.sim"], sim)
eq("new code reads the old data", sim.get(), "saved")
sim.set("after")
eq("new code writes the old table", rawget(sim, "save"), "after")
eq("new code calls the game's hook", sim.emit(), "game")
eq("a hook from another file stays", sim.time(), "game time")

local again = Reload.reload("game.sim", mod_loaded, load_module)
eq("second reload", again.fields, 4)
eq("data through two reloads", sim.get(), "after")
eq("hook through two reloads", sim.emit(), "game")

-- What a second version of a module changes in a running game and what it does not
local version_loaded = {}

local function load_version(step)
	return function(name)
		local value = assert(loadstring(([[
			local M = {}
			local local_step = %d
			M.count = 0
			M.STEP = %d
			function M.add() M.count = M.count + local_step return M.count end
			function M.step() return M.STEP end
			function M.fields() local n = 0 for _ in pairs(M) do n = n + 1 end return n end
			%s
			return M
		]]):format(step, step, step == 1 and "function M.old_only() return 'old' end" or ""), "@game/counter.lua"))()
		version_loaded[name] = value

		return value
	end
end

local counter = load_version(1)("game.counter")
local kept_add = counter.add
counter.add()
counter.add()
eq("before: adds 1", counter.count, 2)
Reload.reload("game.counter", version_loaded, load_version(10))
eq("after: adds 10 to the same count", counter.add(), 12)
Reload.reload("game.counter", version_loaded, load_version(100))
eq("third version, same count", counter.add(), 112)
eq("a constant of the table stays as it was", counter.step(), 1)
eq("a function kept in a local is the old one", kept_add(), 113)
eq("a function removed from the code stays", counter.old_only(), "old")
eq("new code sees no fields when it walks its own table", counter.fields(), 0)

-- A module with a metatable of its own: functions are new, but they write to the new code's table
local meta_loaded = {}
local function load_meta(result)
	return function(name)
		local value = setmetatable({ get = function() return result end }, { __call = function() return "called" end })
		meta_loaded[name] = value

		return value
	end
end
local with_meta = load_meta("one")("game.meta")
eq("metatable: patched", Reload.reload("game.meta", meta_loaded, load_meta("two")).result, "patched")
eq("metatable: new function", with_meta.get(), "two")
eq("metatable: it stays", with_meta(), "called")

-- A table with a metatable of its own is not made a window
local own_meta = {}
local classy = setmetatable({}, own_meta)
eq("not linked", Reload.link({}, classy), false)
eq("its metatable stays", getmetatable(classy), own_meta)

-- An error in the new code: the old module stays
local broken = Reload.reload("game.mod", loaded, function()
	error("syntax")
end)
eq("error", broken.result, "error")
eq("error text", broken.error:find("syntax", 1, true) ~= nil, true)
eq("old module in place", loaded["game.mod"], old)

-- A module nobody required is not loaded
local untouched = Reload.reload("game.other", loaded, function()
	error("must not load")
end)
eq("not loaded", untouched.result, "not_loaded")
eq("and did not appear", loaded["game.other"], nil)

-- A function module is replaced whole
loaded["game.fn"] = function()
	return 1
end
local fn_item = Reload.reload("game.fn", loaded, function(name)
	loaded[name] = function()
		return 2
	end

	return loaded[name]
end)
eq("function module", fn_item.result, "replaced")
eq("new function", loaded["game.fn"](), 2)

check.done("reload")
