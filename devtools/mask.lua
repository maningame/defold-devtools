-- Secrets hidden in a text the debugger keeps: an address, a form, JSON — whole, broken or clipped. The value of a
-- secret name is replaced whole, the rest stays byte for byte. Pure Lua with no engine calls: test/mask_test.lua runs
-- it on plain Lua 5.1.
local M = {}

-- What a secret is replaced with
M.HIDDEN = "<hidden>"

local HIDDEN_JSON = "\"" .. M.HIDDEN .. "\""
-- JSON in a string of JSON in a form…: how deep to look
local DEPTH_LIMIT = 4
-- `name=` at the start: a form. Names are percent-encoded, so no quotes, brackets of JSON or spaces
local FORM_PATTERN = "^[^=&%s\"<>{}]+="

local secret_names = {
	["key"] = true,
	["sid"] = true,
	["sig"] = true,
	["sign"] = true,
}

local SECRET_PARTS = { "token", "secret", "passw", "signature", "auth", "api_key", "apikey", "session_key" }

-- Names met in JSON, as they are written there: a body repeats a few of them thousands of times
local NAMES_LIMIT = 1000
local names = {}
local names_count = 0

local ESCAPES = { b = "\8", f = "\12", n = "\n", r = "\r", t = "\t" }
local ESCAPED = {
	["\8"] = "\\b",
	["\12"] = "\\f",
	["\n"] = "\\n",
	["\r"] = "\\r",
	["\t"] = "\\t",
	["\""] = "\\\"",
	["\\"] = "\\\\",
}

-- One more field or parameter name that hides a secret (the game's own), any case
function M.add_secret_name(name)
	secret_names[string.lower(tostring(name))] = true
	names = {}
	names_count = 0
end

-- A field or parameter name a secret usually hides behind: token, access_token, password, sign, data[sign]…
function M.is_secret_name(name)
	-- An author is not a login; authorization is
	local lower = string.gsub(string.lower(tostring(name)), "author(i?)", function(next_letter)
		return next_letter == "" and "" or nil
	end)

	for word in string.gmatch(lower, "[^%[%]%.]+") do
		if secret_names[word] then
			return true
		end
	end

	for _, part in ipairs(SECRET_PARTS) do
		if string.find(lower, part, 1, true) then
			return true
		end
	end

	return false
end

local function decode_byte(hex)
	return string.char(tonumber(hex, 16))
end

local function encode_byte(char)
	return string.format("%%%02X", string.byte(char))
end

local function url_decode(text)
	return (string.gsub(string.gsub(text, "%+", " "), "%%(%x%x)", decode_byte))
end

local function url_encode(text)
	return (string.gsub(text, "[^%w_%-%.~]", encode_byte))
end

local function utf8_letter(code)
	if code < 0x80 then
		return string.char(code)
	end

	if code < 0x800 then
		return string.char(0xC0 + math.floor(code / 64), 0x80 + code % 64)
	end

	if code < 0x10000 then
		return string.char(0xE0 + math.floor(code / 4096), 0x80 + math.floor(code / 64) % 64, 0x80 + code % 64)
	end

	return string.char(0xF0 + math.floor(code / 262144), 0x80 + math.floor(code / 4096) % 64,
		0x80 + math.floor(code / 64) % 64, 0x80 + code % 64)
end

-- Two halves of an emoji, `\uD83D\uDE00`, each come out of utf8_letter as three bytes from 0xED
local function join_halves(a, b, c, d)
	local high = (string.byte(a) - 160) * 64 + string.byte(b) - 128
	local low = (string.byte(c) - 176) * 64 + string.byte(d) - 128

	return utf8_letter(0x10000 + high * 1024 + low)
end

local function unescape_one(char, hex)
	if char == "u" and #hex == 4 then
		return utf8_letter(tonumber(hex, 16))
	end

	return (ESCAPES[char] or char) .. hex
end

local function json_unescape(raw)
	if not string.find(raw, "\\", 1, true) then
		return raw
	end

	local text = string.gsub(raw, "\\(.)(%x?%x?%x?%x?)", unescape_one)

	return (string.gsub(text, "\237([\160-\175])([\128-\191])\237([\176-\191])([\128-\191])", join_halves))
end

local function json_escape(text)
	return (string.gsub(text, "[\8\9\10\12\13\"\\]", ESCAPED))
end

-- The place of the quote that closes a JSON string; nil when the text ends first
local function string_end(text, from)
	while true do
		local at = string.find(text, "[\"\\]", from)

		if not at then
			return nil
		end

		if string.byte(text, at) == 34 then
			return at
		end

		from = at + 2
	end
end

-- The first place after the JSON value that starts at from; the end of the text when the value is clipped
local function value_end(text, from)
	local first = string.sub(text, from, from)
	local text_end = #text + 1

	if first == "\"" then
		return (string_end(text, from + 1) or #text) + 1
	end

	if first ~= "{" and first ~= "[" then
		return string.match(text, "^[^,%]}%s]*()", from)
	end

	local depth = 0
	local at = from

	while at do
		local char = string.sub(text, at, at)

		if char == "\"" then
			at = string_end(text, at + 1)
		elseif char == "{" or char == "[" then
			depth = depth + 1
		else
			depth = depth - 1
		end

		if depth == 0 then
			return at + 1
		end

		at = at and string.find(text, "[\"%[%]{}]", at + 1)
	end

	return text_end
end

-- Values with nothing to hide stay readable
local function is_harmless(value)
	return value == "" or value == "\"\"" or value == "true" or value == "false" or value == "null"
end

local function mask_form(text, depth)
	return (string.gsub(text, "([^=&]+)=([^&]*)", function(name, value)
		if value == "" then
			return nil
		end

		if M.is_secret_name(url_decode(name)) then
			return name .. "=" .. M.HIDDEN
		end

		local decoded = url_decode(value)
		local masked = M.mask_text(decoded, depth + 1)

		return masked ~= decoded and (name .. "=" .. url_encode(masked)) or nil
	end))
end

-- A string of JSON that carries JSON or a form of its own
local function mask_string(raw, depth)
	if not string.find(raw, "\\[\"u]") and not string.find(raw, FORM_PATTERN) then
		return raw
	end

	local text = json_unescape(raw)
	local masked = M.mask_text(text, depth + 1)

	return masked ~= text and json_escape(masked) or raw
end

local function is_secret_key(raw)
	local is_secret = names[raw]

	if is_secret ~= nil then
		return is_secret
	end

	if names_count >= NAMES_LIMIT then
		names = {}
		names_count = 0
	end

	is_secret = M.is_secret_name(json_unescape(raw))
	names[raw] = is_secret
	names_count = names_count + 1

	return is_secret
end

-- Works on any text: it looks for `"name": value` and never needs the JSON to be whole
local function mask_json(text, depth)
	local parts = {}
	local copied = 1
	local at = 1

	while true do
		local open = string.find(text, "\"", at, true)

		if not open then
			break
		end

		local close = string_end(text, open + 1)
		local value_at = close and string.match(text, "^%s*:%s*()", close + 1)
		local from, to, masked = nil, nil, nil

		if value_at then
			at = value_at

			if is_secret_key(string.sub(text, open + 1, close - 1)) then
				from, to = value_at, value_end(text, value_at) - 1
				masked = not is_harmless(string.sub(text, from, to)) and HIDDEN_JSON or nil
				at = to + 1
			end
		else
			from, to = open + 1, (close or #text + 1) - 1
			local raw = string.sub(text, from, to)
			masked = mask_string(raw, depth)
			masked = masked ~= raw and masked or nil
			at = to + 2
		end

		if masked then
			parts[#parts + 1] = string.sub(text, copied, from - 1)
			parts[#parts + 1] = masked
			copied = to + 1
		end

		if not close then
			break
		end
	end

	if copied == 1 then
		return text
	end

	parts[#parts + 1] = string.sub(text, copied)

	return table.concat(parts)
end

-- A body's text with secrets hidden: a form by its names, anything else by the JSON in it
function M.mask_text(text, depth)
	depth = depth or 0

	if depth > DEPTH_LIMIT then
		return text
	end

	if string.find(text, FORM_PATTERN) then
		return mask_form(text, depth)
	end

	return mask_json(text, depth)
end

-- The address with the values of secret query parameters hidden
function M.mask_url(url)
	return (string.gsub(tostring(url or ""), "([?&])([^=&#]+)=([^&#]+)", function(sep, name)
		return M.is_secret_name(url_decode(name)) and (sep .. name .. "=" .. M.HIDDEN) or nil
	end))
end

return M
