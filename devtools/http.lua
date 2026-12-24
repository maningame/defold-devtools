-- What the debugger keeps of a game's HTTP requests: secrets hidden, long bodies clipped, binary bodies only sized,
-- old bodies dropped when they take too much memory, a body handed out in pages. Pure Lua with no engine calls: test/http_test.lua runs it on plain Lua 5.1.
local M = {}

local mask = require "devtools.mask"
local wire = require "devtools.wire"

-- How many of the latest requests the debugger keeps
M.RING = 500
-- Bodies are kept up to this many bytes; a longer one is clipped and marked
M.REQUEST_LIMIT = 65536
M.RESPONSE_LIMIT = 262144
-- All bodies together, bytes: past this the oldest ones are dropped
M.BODIES_LIMIT = 16 * 1024 * 1024
-- One page of a body in one command answer; shorter when its JSON would not fit the bridge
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

-- Requests by id; ids go one after another from first_id to last_id
local records = {}
local first_id = 1
local last_id = 0
local bodies_size = 0

-- One more header whose value is hidden (the game's own login header), any case
function M.add_secret_header(name)
	secret_headers[string.lower(tostring(name))] = true
end

-- A copy of the headers with secrets hidden; values as strings
function M.mask_headers(headers)
	local out = {}

	for name, value in pairs(headers or {}) do
		local key = tostring(name)

		if secret_headers[string.lower(key)] then
			out[key] = mask.HIDDEN
		else
			out[key] = tostring(value)
		end
	end

	return out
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
		body = wire.cut(body, limit)
	end

	return { size = size, text = mask.mask_text(body), is_clipped = is_clipped }
end

-- A page of a body's text from byte offset (from zero), at most room bytes of JSON; whole letters of UTF-8, so pages
-- read by next_offset join into the same text
function M.page(body, offset, room)
	local text = body and body.text or ""
	local from = math.max(0, math.floor(tonumber(offset) or 0))
	local part = wire.fit(string.sub(text, from + 1, from + M.PAGE + 1), M.PAGE, room or wire.LIMIT)

	return {
		text = part,
		offset = from,
		next_offset = from + #part,
		total = #text,
	}
end

local function text_size(part)
	return part and part.body.text and #part.body.text or 0
end

local function forget(id)
	local record = records[id]

	bodies_size = bodies_size - text_size(record.request) - text_size(record.response)
	records[id] = nil
end

local function drop_body(part)
	if text_size(part) == 0 then
		return
	end

	bodies_size = bodies_size - #part.body.text
	part.body = { size = part.body.size, is_dropped = true }
end

-- The oldest bodies go first, what is known of the requests stays
local function drop_bodies()
	local id = first_id

	while bodies_size > M.BODIES_LIMIT and id <= last_id do
		drop_body(records[id].request)
		drop_body(records[id].response)
		id = id + 1
	end
end

-- A new request of the game, body — what it sends
function M.open(url, method, headers, body, source, time)
	last_id = last_id + 1

	local record = {
		id = last_id,
		method = method or "GET",
		url = mask.mask_url(url),
		source = source,
		at = math.floor(time * 1000),
		started = time,
		request = {
			headers = M.mask_headers(headers),
			body = M.body(body, M.REQUEST_LIMIT),
		},
	}

	records[last_id] = record
	bodies_size = bodies_size + text_size(record.request)

	while last_id - first_id >= M.RING do
		forget(first_id)
		first_id = first_id + 1
	end

	drop_bodies()

	return record
end

-- The response to it, error — text or nil. A request already out of the ring keeps no body
function M.close(record, status, headers, body, error_text, time)
	record.duration_ms = math.floor((time - record.started) * 1000)
	record.response = {
		status = status,
		headers = M.mask_headers(headers),
		body = M.body(body, M.RESPONSE_LIMIT),
		error = error_text,
	}

	if records[record.id] == record then
		bodies_size = bodies_size + text_size(record.response)
		drop_bodies()
	end
end

function M.find(id)
	return records[id]
end

-- Bytes of all bodies kept
function M.bodies_size()
	return bodies_size
end

-- A request's summary for the `<namespace>.http` event: no bodies, the address at most URL_LIMIT long
function M.summary(record)
	local response = record.response
	local size = response and response.body and response.body.size or nil
	local length = response and M.header(response.headers, "content-length")

	return {
		id = record.id,
		method = record.method,
		url = wire.cut(record.url, M.URL_LIMIT),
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
