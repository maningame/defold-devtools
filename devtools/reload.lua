-- A Lua module swapped in a running game. On `/post/@resource/reload` the engine runs a changed module's code
-- again, but `require` still hands out the old table, and everyone who required the module keeps the old functions.
-- Here the module is required afresh, its functions move into the old table, new fields are added, and the old
-- table's data stays. Pure Lua with no engine calls: test/reload_test.lua runs it on plain Lua 5.1.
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

-- Functions and new fields of fresh move into old, old stays the same table; how many fields changed
function M.patch(old, fresh)
	local count = 0

	for key, value in pairs(fresh) do
		if (type(value) == "function" or old[key] == nil) and old[key] ~= value then
			old[key] = value
			count = count + 1
		end
	end

	return count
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
	loaded[name] = old

	return {
		name = name,
		result = "patched",
		fields = count,
	}
end

return M
