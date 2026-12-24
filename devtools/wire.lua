-- What fits one answer of the bridge: it takes at most 32 KB of JSON from the game, so answers are measured before they
-- go. Pure Lua with no engine calls: test/wire_test.lua runs it on plain Lua 5.1.
local M = {}

-- The bridge's limit on the JSON of a command's result, a state or an event, bytes
M.LIMIT = 32768

-- No number takes more in json.encode
local NUMBER_SIZE = 24
-- The longest letter of UTF-8, bytes
local LETTER_SIZE = 4

local function count(text, pattern)
	local _, found = string.gsub(text, pattern, "")

	return found
end

-- Bytes of a string in JSON as json.encode writes it: quotes, slashes and line breaks take two, other control
-- characters six
function M.string_size(text)
	local size = #text + 2

	if string.find(text, "[%c\"\\/]") then
		size = size + count(text, "[\"\\/\8\9\10\12\13]") + 5 * count(text, "[%z\1-\7\11\14-\31\127]")
	end

	return size
end

-- Bytes of a value in JSON, never less than json.encode gives
function M.size(value)
	local value_type = type(value)

	if value_type == "string" then
		return M.string_size(value)
	end

	if value_type ~= "table" then
		return NUMBER_SIZE
	end

	local size = 2
	local keys_size = 0
	local fields = 0

	for key, item in pairs(value) do
		size = size + M.size(item) + 1
		keys_size = keys_size + M.string_size(tostring(key)) + 1
		fields = fields + 1
	end

	-- A list goes without its keys
	if fields == #value then
		return size
	end

	return size + keys_size
end

local function is_inside_letter(text, position)
	local byte = string.byte(text, position)

	return byte ~= nil and byte >= 0x80 and byte < 0xC0
end

-- The start of text, at most limit bytes and never half of a UTF-8 letter. Where the bytes are not UTF-8, exactly
-- limit of them
function M.cut(text, limit)
	if #text <= limit then
		return text
	end

	local last = limit

	while last > 0 and limit - last < LETTER_SIZE and is_inside_letter(text, last + 1) do
		last = last - 1
	end

	if last == 0 or limit - last == LETTER_SIZE then
		last = limit
	end

	return string.sub(text, 1, last)
end

-- The start of text, at most limit bytes and at most room bytes of JSON; at least one letter of it
function M.fit(text, limit, room)
	local part = M.cut(text, limit)
	local size = M.string_size(part)

	while size > room and #part > LETTER_SIZE do
		part = M.cut(part, math.max(LETTER_SIZE, math.floor(#part * room / size * 0.98)))
		size = M.string_size(part)
	end

	return part
end

return M
