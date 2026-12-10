-- What the debugger keeps of a game's HTTP request: secrets hidden, long bodies clipped, binary bodies only sized,
-- a body handed out in pages. Pure Lua with no engine calls: test/http_test.lua runs it on plain Lua 5.1.
local M = {}

-- What a secret is replaced with: a login header, a token in the address or in JSON
M.HIDDEN = "<hidden>"
-- How many of the latest requests the debugger keeps
M.RING = 500
-- Bodies are kept up to this many bytes; a longer one is clipped and marked
M.REQUEST_LIMIT = 65536
M.RESPONSE_LIMIT = 262144
-- One page of a body in one command answer: the bridge takes at most 32 KB of JSON from the game
M.PAGE = 24576
-- The address in a request's summary
M.URL_LIMIT = 2000

local secret_headers = {
	["authorization"] = true,
	["proxy-authorization"] = true,
	["cookie"] = true,
	["set-cookie"] = true,
	["x-api-key"] = true,
	["x-auth-token"] = true,
}

local SECRET_NAMES = {
	["key"] = true,
	["sid"] = true,
	["sig"] = true,
	["sign"] = true,
}

local SECRET_PARTS = { "token", "secret", "passw", "signature", "auth", "api_key", "apikey", "session_key" }

-- One more header whose value is hidden (the game's own login header), any case
function M.add_secret_header(name)
	secret_headers[string.lower(tostring(name))] = true
end

-- A field or parameter name a secret usually hides behind: token, access_token, password, sign…
function M.is_secret_name(name)
	local lower = string.lower(tostring(name))

	if SECRET_NAMES[lower] then
		return true
	end

	for _, part in ipairs(SECRET_PARTS) do
		if string.find(lower, part, 1, true) then
			return true
		end
	end

	return false
end

-- A copy of the headers with secrets hidden; values as strings
function M.mask_headers(headers)
	local out = {}

	for name, value in pairs(headers or {}) do
		local key = tostring(name)

		if secret_headers[string.lower(key)] then
			out[key] = M.HIDDEN
		else
			out[key] = tostring(value)
		end
	end

	return out
end

-- The address with the values of secret query parameters hidden
function M.mask_url(url)
	local masked = string.gsub(tostring(url or ""), "([?&])([^=&#]+)=([^&#]*)", function(sep, name, value)
		if M.is_secret_name(name) and value ~= "" then
			return sep .. name .. "=" .. M.HIDDEN
		end

		return sep .. name .. "=" .. value
	end)

	return masked
end

-- JSON text with the string values of secret fields hidden ("token": "…")
function M.mask_json(text)
	local masked = string.gsub(text, "(\"([%w_%-]+)\"%s*:%s*)\"([^\"]*)\"", function(head, name, value)
		if M.is_secret_name(name) and value ~= "" then
			return head .. "\"" .. M.HIDDEN .. "\""
		end

		return head .. "\"" .. value .. "\""
	end)

	return masked
end

-- Text, not a picture or an archive: no zero or control bytes but tabs and line breaks
function M.is_text(body)
	return not string.find(body, "[%z\1-\8\11\12\14-\31]")
end

-- A header by name, any case
function M.header(headers, name)
	local wanted = string.lower(name)

	for key, value in pairs(headers or {}) do
		if string.lower(tostring(key)) == wanted then
			return tostring(value)
		end
	end

	return nil
end

-- A body for the debugger: text (JSON secrets hidden, a long one clipped) or only the size of a binary one
function M.body(raw, limit)
	local body = raw or ""
	local size = #body

	if size == 0 then
		return { size = 0, text = "" }
	end

	if not M.is_text(body) then
		return { size = size, is_binary = true }
	end

	local is_clipped = size > limit

	if is_clipped then
		body = string.sub(body, 1, limit)
	end

	return { size = size, text = M.mask_json(body), is_clipped = is_clipped }
end

-- A page of a body's text from byte offset (from zero)
function M.page(body, offset)
	local text = body and body.text or ""
	local from = math.max(0, math.floor(tonumber(offset) or 0))

	return {
		text = string.sub(text, from + 1, from + M.PAGE),
		offset = from,
		total = #text,
	}
end

-- A request's summary for the `<namespace>.http` event: no bodies, the address at most URL_LIMIT long
function M.summary(record)
	local response = record.response
	local size = response and response.body and response.body.size or nil
	local length = response and M.header(response.headers, "content-length")

	return {
		id = record.id,
		method = record.method,
		url = string.sub(record.url, 1, M.URL_LIMIT),
		source = record.source,
		at = record.at,
		status = response and response.status or nil,
		duration_ms = record.duration_ms,
		size = (size and size > 0) and size or tonumber(length),
		is_binary = response and response.body and response.body.is_binary or nil,
		error = response and response.error or nil,
	}
end

return M
