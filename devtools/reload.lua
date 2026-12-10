-- A Lua module swapped in a running game. On `/post/@resource/reload` the engine runs a changed module's code
-- again, but `require` still hands out the old table, and everyone who required the module keeps the old functions.
-- Here the module is required afresh, its functions move into the old table, new fields are added, and the old
-- table's data stays. The new functions reach their module through the new code's own table (`M.x` inside the
-- module), so that table is emptied and turned into a window onto the old one. Pure Lua with no engine calls:
-- test/reload_test.lua runs it on plain Lua 5.1.
local M = {}

local NAME_LIMIT = 200

-- A module name as `require` takes it: parts of letters, digits, `_` and `-` joined by dots
function M.is_module_name(name)
	if type(name) ~= "string" or #name == 0 or #name > NAME_LIMIT then
		return false
	end

	for part in (name .. "."):gmatch("([^.]*)%.") do
		if not part:match("^[%w_%-]+$") then
			return false
		end
	end

	return true
end

-- The file a Lua function was written in; nil for a C function
local function source_of(fn)
	local info = debug.getinfo(fn, "S")

	if info.what == "C" then
		return nil
	end

	return info.source
end

-- A function the game put into the module from another file — a hook such as `analytics.play = function() … end`
-- in a script — and not one the module's code defines
local function is_hook(current, value)
	if type(current) ~= "function" or type(value) ~= "function" then
		return false
	end

	local source = source_of(current)

	return source ~= nil and source ~= source_of(value)
end

-- Functions and new fields of fresh move into old, old stays the same table; how many fields changed. Hooks the game
-- put into old from other files stay
function M.patch(old, fresh)
	local count = 0

	for key, value in pairs(fresh) do
		local current = old[key]

		if (type(value) == "function" or current == nil) and current ~= value and not is_hook(current, value) then
			old[key] = value
			count = count + 1
		end
	end

	return count
end

-- After patch: the new code's own table becomes a window onto old. Its functions read `M.x` and write `M.x = v`
-- through that table, so they reach old's data and hooks instead of the defaults the new code set up. A table with a
-- metatable of its own is left as it is; whether the window was made
function M.link(old, fresh)
	if getmetatable(fresh) ~= nil then
		return false
	end

	for key in pairs(fresh) do
		fresh[key] = nil
	end

	setmetatable(fresh, {
		__index = old,
		__newindex = old,
	})

	return true
end

-- The module `name` afresh: loaded is package.loaded, load is require. A module nobody required is left alone, an
-- error in the new code keeps the old one
function M.reload(name, loaded, load)
	local old = loaded[name]

	if old == nil then
		return {
			name = name,
			result = "not_loaded",
		}
	end

	loaded[name] = nil
	local is_ok, fresh = pcall(load, name)

	if not is_ok then
		loaded[name] = old

		return {
			name = name,
			result = "error",
			error = tostring(fresh),
		}
	end

	if type(old) ~= "table" or type(fresh) ~= "table" or old == fresh then
		return {
			name = name,
			result = "replaced",
		}
	end

	local count = M.patch(old, fresh)
	M.link(old, fresh)
	loaded[name] = old

	return {
		name = name,
		result = "patched",
		fields = count,
	}
end

return M
