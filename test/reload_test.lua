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
