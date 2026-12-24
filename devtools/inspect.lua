-- Lua values for the debugger: a short description of any value, the fields of a table or the upvalues of a function
-- page by page, Lua code run on request. A table or a function the debugger may open is kept under a number (a ref)
-- until the debugger lets the refs go. Pure Lua with no engine calls: test/inspect_test.lua runs it on plain Lua 5.1.
local M = {}

local wire = require "devtools.wire"

M.TEXT_LIMIT = 4000
M.PREVIEW_LIMIT = 160
M.PAGE_LIMIT = 100
M.REFS_LIMIT = 20000
M.METATABLE_KEY = "[[metatable]]"

-- What is left in an answer for the pages' own fields, bytes of JSON
local ANSWER_SIZE = 256

local refs = {}
local ids = setmetatable({}, { __mode = "k" })
local refs_count = 0
-- Grows for the whole run and never goes back: a number let go must not open another value
local last_ref = 0

-- Valid UTF-8: a broken byte becomes `?`, so the text survives JSON
function M.sanitize(text)
	if not text:find("[\128-\255]") then
		return text
	end

	local parts = {}
	local i = 1
	local n = #text

	while i <= n do
		local c = text:byte(i)
		local len = 0

		if c < 0x80 then
			len = 1
		elseif c >= 0xF0 and c < 0xF5 then
			len = 4
		elseif c >= 0xE0 and c < 0xF0 then
			len = 3
		elseif c >= 0xC2 and c < 0xE0 then
			len = 2
		end

		local is_valid = len > 0 and i + len - 1 <= n

		for j = i + 1, i + len - 1 do
			local b = text:byte(j)

			if not b or b < 0x80 or b >= 0xC0 then
				is_valid = false
			end
		end

		if is_valid then
			table.insert(parts, text:sub(i, i + len - 1))
			i = i + len
		else
			table.insert(parts, "?")
			i = i + 1
		end
	end

	return table.concat(parts)
end

-- At most limit bytes and valid UTF-8
function M.limit(text, limit)
	if #text > limit then
		text = wire.cut(text, limit) .. "…"
	end

	return M.sanitize(text)
end

-- Any value as text; a Lua function as the place it is defined
function M.text(value, limit)
	local is_ok, text = pcall(tostring, value)

	if not is_ok or type(text) ~= "string" then
		text = "<tostring error>"
	end

	if type(value) == "function" then
		local info = debug.getinfo(value, "S")

		if info and info.what ~= "C" then
			text = "function " .. info.short_src .. ":" .. info.linedefined
		end
	end

	return M.limit(text, limit or M.TEXT_LIMIT)
end

local function store(value)
	if ids[value] then
		return ids[value]
	end

	refs_count = refs_count + 1
	last_ref = last_ref + 1
	refs[last_ref] = value
	ids[value] = last_ref

	return last_ref
end

-- Before an answer, never in the middle of one: all refs of an answer stay good
local function make_room()
	if refs_count >= M.REFS_LIMIT then
		M.release()
	end
end

-- Refs of this run go after number: a client may still show refs of the game's previous run
function M.start_refs(number)
	last_ref = math.max(last_ref, number)
end

local function count_fields(value)
	local count = 0

	for _ in pairs(value) do
		count = count + 1
	end

	return count
end

local function count_upvalues(fn)
	local count = 0

	while debug.getupvalue(fn, count + 1) do
		count = count + 1
	end

	return count
end

local function preview_table(value, count)
	local meta = getmetatable(value)

	if type(meta) == "table" and meta.__tostring then
		return M.text(value, M.PREVIEW_LIMIT)
	end

	if count > 0 and #value == count then
		return "Array(" .. count .. ")"
	end

	return "{…} (" .. count .. ")"
end

-- A value for the debugger: its type, a short text, the number of fields or upvalues and a ref to open it
function M.describe(value)
	local value_type = type(value)

	if value_type == "string" then
		return {
			type = value_type,
			text = M.limit(value, M.TEXT_LIMIT),
		}
	end

	if value_type == "table" then
		local count = count_fields(value)

		return {
			type = value_type,
			text = preview_table(value, count),
			count = count,
			ref = store(value),
		}
	end

	if value_type == "function" then
		local count = count_upvalues(value)

		return {
			type = value_type,
			text = M.text(value, M.PREVIEW_LIMIT),
			count = count,
			ref = count > 0 and store(value) or nil,
		}
	end

	return {
		type = value_type,
		text = M.text(value, M.PREVIEW_LIMIT),
	}
end

-- The keys of a table: numbers in order, strings sorted, then the rest by their text
local function sorted_keys(value)
	local keys, strings, others = {}, {}, {}
	local texts = {}

	for key in pairs(value) do
		local key_type = type(key)

		if key_type == "number" then
			keys[#keys + 1] = key
		elseif key_type == "string" then
			strings[#strings + 1] = key
		else
			others[#others + 1] = key
			texts[key] = M.text(key)
		end
	end

	table.sort(keys)
	table.sort(strings)
	table.sort(others, function(a, b)
		return texts[a] < texts[b]
	end)

	for _, key in ipairs(strings) do
		keys[#keys + 1] = key
	end

	for _, key in ipairs(others) do
		keys[#keys + 1] = key
	end

	return keys
end

-- A field of a table by its place among the sorted keys, the metatable after them; an upvalue of a function
local function child(value, keys, index)
	if type(value) == "function" then
		return debug.getupvalue(value, index)
	end

	local key = keys[index]

	if key == nil then
		return M.METATABLE_KEY, getmetatable(value)
	end

	return key, value[key]
end

-- The fields of a table or the upvalues of a function by its ref: { ref, offset, limit }. A page is shorter than limit
-- when more does not fit the bridge
function M.expand(data)
	local value = refs[tonumber(data.ref)]

	if value == nil then
		return {
			is_ok = false,
			error = "the ref is stale, ask for the value again",
		}
	end

	make_room()

	local keys, total

	if type(value) == "function" then
		total = count_upvalues(value)
	else
		keys = sorted_keys(value)
		total = #keys + (getmetatable(value) ~= nil and 1 or 0)
	end

	local offset = math.max(0, math.floor(tonumber(data.offset) or 0))
	local limit = math.max(1, math.floor(tonumber(data.limit) or M.PAGE_LIMIT))
	local room = wire.LIMIT - ANSWER_SIZE
	local items = {}

	for index = offset + 1, math.min(total, offset + limit) do
		local key, field = child(value, keys, index)
		local item = {
			key = M.text(key, M.PREVIEW_LIMIT),
			key_type = type(key),
			value = M.describe(field),
		}

		room = room - wire.size(item) - 1

		-- The first one always goes, so a client that asks on from the last item never stands still
		if room < 0 and #items > 0 then
			break
		end

		items[#items + 1] = item
	end

	return {
		is_ok = true,
		total = total,
		offset = offset,
		items = items,
	}
end

local function pack(...)
	return {
		n = select("#", ...),
		...,
	}
end

-- An expression first, so `1 + 1` gives its value; a statement if it isn't one
local function compile(code)
	local chunk = loadstring("return " .. code, "=devtools")

	if chunk then
		return chunk
	end

	return loadstring(code, "=devtools")
end

-- Globals for code from the debugger: _G first, then names (the game's roots) that are not globals. Assignments go
-- to _G, as in any other chunk
function M.env(names)
	return setmetatable({}, {
		__index = function(_, key)
			local value = _G[key]

			if value == nil and names then
				value = names[key]
			end

			return value
		end,
		__newindex = _G,
	})
end

-- Lua code from the debugger, run in the game: { code } → the values it returned, described. env — the chunk's
-- globals (M.env), _G when absent
function M.eval(data, env)
	local code = type(data.code) == "string" and data.code or ""
	local chunk, error_text = compile(code)

	if not chunk then
		return {
			is_ok = false,
			error = M.limit(tostring(error_text), M.TEXT_LIMIT),
		}
	end

	if env then
		setfenv(chunk, env)
	end

	local results = pack(xpcall(chunk, debug.traceback))

	if not results[1] then
		return {
			is_ok = false,
			error = M.text(results[2]),
		}
	end

	make_room()

	local values = {}

	for index = 2, results.n do
		table.insert(values, M.describe(results[index]))
	end

	return {
		is_ok = true,
		values = values,
	}
end

-- Pairs of a list in its order ({ { key, value [, sub] }, … }), then the string keys of a map in sorted order
function M.entries(list)
	local out = {}

	if type(list) ~= "table" then
		return out
	end

	for _, item in ipairs(list) do
		if type(item) == "table" then
			table.insert(out, { key = item[1], value = item[2], sub = item[3] })
		end
	end

	local keys = {}

	for key in pairs(list) do
		if type(key) == "string" then
			table.insert(keys, key)
		end
	end

	table.sort(keys)

	for _, key in ipairs(keys) do
		table.insert(out, { key = key, value = list[key] })
	end

	return out
end

-- Where the debugger starts: the game's roots, then package.loaded and _G
function M.roots(list)
	make_room()

	local items = {}

	for _, entry in ipairs(M.entries(list)) do
		table.insert(items, { key = M.text(entry.key, M.PREVIEW_LIMIT), value = M.describe(entry.value) })
	end

	table.insert(items, { key = "package.loaded", value = M.describe(package.loaded) })
	table.insert(items, { key = "_G", value = M.describe(_G) })

	return {
		is_ok = true,
		items = items,
	}
end

-- Every ref goes: the debugger asks for the values again. The numbers are not used twice
function M.release()
	refs = {}
	ids = setmetatable({}, { __mode = "k" })
	refs_count = 0

	return {
		is_ok = true,
	}
end

function M.refs_count()
	return refs_count
end

return M
