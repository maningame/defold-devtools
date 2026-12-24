-- The game's side of a debugger over extension-automation-bridge: Lua run on request, tables opened field by field, a
-- summary of the game's state, the game's HTTP requests and Lua modules swapped in a running game. It wakes only where
-- the engine has the `automation_bridge` module — a debug build with the extension and
-- `[automation_bridge] application_api = 1`. Anywhere else `init` does nothing. The protocol is in SPEC.md.
local M = {}

local inspect = require "devtools.inspect"
local http_log = require "devtools.http"
local mask = require "devtools.mask"
local reload = require "devtools.reload"
local wire = require "devtools.wire"

M.VERSION = "1.1.0"

-- How often the state is looked at, seconds; it goes to the bridge only when it changed
local STATE_PERIOD = 1
-- Lua memory changes all the time. Alone it is sent only every so many looks: each state takes a place in the bridge's
-- ring of events, and the game's requests are pushed out of there
local MEMORY_PERIOD = 10
-- The longest label of a state card
local LABEL_LIMIT = 60
local NAMESPACE_PATTERN = "^[a-z][a-z0-9_]*$"
local NAMESPACE_LIMIT = 40
-- The bridge wraps a state into an event of the same limit
local STATE_LIMIT = wire.LIMIT - 512
-- What is left in an answer with a page of a body for the fields around it, bytes of JSON
local BODY_ANSWER_SIZE = 512

local options = nil
local namespace = nil
local original_http_request = nil
local last_state = ""
local looks = 0

local function check_list(value, name)
	if value == nil then
		return
	end

	assert(type(value) == "table", "devtools.init: " .. name .. " must be a list of strings")

	for _, item in ipairs(value) do
		assert(type(item) == "string", "devtools.init: " .. name .. " must be a list of strings")
	end
end

local function check_options(opts)
	assert(type(opts) == "table", "devtools.init: options must be a table")

	local ns = opts.namespace

	assert(type(ns) == "string" and #ns <= NAMESPACE_LIMIT and ns:match(NAMESPACE_PATTERN),
		"devtools.init: namespace must be [a-z][a-z0-9_]*, at most 40 characters")
	assert(opts.state == nil or type(opts.state) == "function", "devtools.init: state must be a function")
	assert(opts.roots == nil or type(opts.roots) == "table" or type(opts.roots) == "function",
		"devtools.init: roots must be a table or a function")
	check_list(opts.http_skip, "http_skip")
	check_list(opts.secret_headers, "secret_headers")
	check_list(opts.secret_fields, "secret_fields")
end

-- A value of a state card: a hash without its `hash: [ ]` wrapper
local function card_text(value)
	local text = inspect.text(value, inspect.PREVIEW_LIMIT)

	if type(value) == "userdata" then
		text = text:match("^hash: %[(.*)%]$") or text
	end

	return text
end

local function build_fields()
	local fields = {}

	if not options.state then
		return fields
	end

	for _, entry in ipairs(inspect.entries(options.state())) do
		table.insert(fields, {
			label = inspect.text(entry.key, LABEL_LIMIT),
			value = card_text(entry.value),
			sub = entry.sub ~= nil and card_text(entry.sub) or nil,
		})
	end

	return fields
end

local function publish_state()
	local state = {
		devtools = M.VERSION,
		refs = inspect.refs_count(),
	}

	local is_ok, fields = pcall(build_fields)

	if is_ok then
		-- An empty table would reach the bridge as an object, not a list
		state.fields = #fields > 0 and fields or nil
	else
		state.error = inspect.text(fields)
	end

	if wire.size(state) > STATE_LIMIT then
		state.fields = nil
		state.error = "devtools: the cards do not fit the bridge (32 KB), show fewer of them"
	end

	local encoded = json.encode(state)

	looks = looks + 1

	if encoded == last_state and looks < MEMORY_PERIOD then
		return
	end

	state.memory_kb = math.floor(collectgarbage("count"))

	if pcall(automation_bridge.publish, namespace .. ".app", state) then
		last_state = encoded
		looks = 0
	end
end

-- Who called http.request: the first Lua frame outside the files in http_skip (the game's own API client), else
-- the first Lua frame at all
local function http_caller()
	local fallback = nil

	for level = 3, 12 do
		local info = debug.getinfo(level, "Sl")

		if not info then
			break
		end

		if info.what ~= "C" then
			local place = info.short_src .. ":" .. tostring(info.currentline)
			local is_skipped = false

			for _, file in ipairs(options.http_skip or {}) do
				if string.find(info.short_src, file, 1, true) then
					is_skipped = true
					break
				end
			end

			fallback = fallback or place

			if not is_skipped then
				return place
			end
		end
	end

	return fallback or "?"
end

local function http_emit(record)
	pcall(automation_bridge.emit, namespace .. ".http", http_log.summary(record))
end

local function http_begin(url, method, headers, post_data, source)
	local record = http_log.open(url, method, headers, post_data, source, socket.gettime())
	http_emit(record)

	return record
end

local function http_end(record, response)
	local result = response or {}
	local error_text = result.error and inspect.limit(tostring(result.error), inspect.TEXT_LIMIT) or nil

	http_log.close(record, result.status, result.headers, result.response, error_text, socket.gettime())
	http_emit(record)
end

-- With `report_progress` the engine calls the callback on every piece of the body too, with no status yet
local function is_progress(response)
	return response ~= nil and response.status == nil and response.bytes_total ~= nil
end

-- Takes the place of http.request: the request and its response are written down, the game gets the response as
-- before. A failure to write leaves the game alone
local function http_request_hook(url, method, callback, headers, post_data, request_options)
	-- The engine's own error, the same as without the debugger
	if type(callback) ~= "function" then
		return original_http_request(url, method, callback, headers, post_data, request_options)
	end

	local is_ok, record = false, nil
	local source = http_caller()

	-- First the engine: a request it refuses with an error never happened
	local result = original_http_request(url, method, function(self, id, response)
		if is_ok and not is_progress(response) then
			pcall(http_end, record, response)
		end

		callback(self, id, response)
	end, headers, post_data, request_options)

	is_ok, record = pcall(http_begin, url, method, headers, post_data, source)

	return result
end

-- A request's body page by page: { id, part = "request" | "response", offset }
local function http_body(data)
	local record = http_log.find(tonumber(data.id))

	if not record then
		return {
			is_ok = false,
			error = "the request is gone from the debugger's memory",
		}
	end

	local part = data.part == "request" and record.request or record.response

	if not part then
		return {
			is_ok = true,
			is_pending = true,
		}
	end

	local answer = {
		is_ok = true,
		headers = part.headers,
		status = part.status,
		error = part.error,
		size = part.body.size,
		is_binary = part.body.is_binary,
		is_clipped = part.body.is_clipped,
		is_dropped = part.body.is_dropped,
	}
	local page = http_log.page(part.body, data.offset, wire.LIMIT - BODY_ANSWER_SIZE - wire.size(answer))

	answer.text = page.text
	answer.offset = page.offset
	answer.next_offset = page.next_offset
	answer.total = page.total

	return answer
end

-- The modules the debugger has just reloaded in the engine: { modules = { "game.sim", … } }
local function reload_modules(data)
	local items = {}

	for _, name in ipairs(type(data.modules) == "table" and data.modules or {}) do
		if reload.is_module_name(name) then
			local item = reload.reload(name, package.loaded, require)

			if item.error then
				item.error = inspect.limit(item.error, inspect.TEXT_LIMIT)
			end

			table.insert(items, item)
		end
	end

	return {
		is_ok = true,
		items = items,
	}
end

local function root_list()
	local list = options.roots

	if type(list) == "function" then
		list = list()
	end

	return list
end

local function roots()
	return inspect.roots(root_list())
end

-- Code sees the game's roots by name, so a game without globals can write `S.souls` instead of a require
local function eval(data)
	local names = {}
	local is_ok, list = pcall(root_list)

	for _, entry in ipairs(is_ok and inspect.entries(list) or {}) do
		if type(entry.key) == "string" then
			names[entry.key] = entry.value
		end
	end

	return inspect.eval(data, inspect.env(names))
end

-- The bridge's catalog (GET /application/catalog) tells a client what the debugger offers; older bridges have none
local function describe(kind, name, description)
	if automation_bridge.describe then
		pcall(automation_bridge.describe, kind, namespace .. "." .. name, { description = description })
	end
end

local function register(name, handler, description)
	automation_bridge.command(namespace .. "." .. name, function(data)
		local is_ok, result = pcall(handler, type(data) == "table" and data or {})

		if not is_ok then
			return {
				is_ok = false,
				error = inspect.text(result),
			}
		end

		if wire.size(result) > wire.LIMIT then
			return {
				is_ok = false,
				error = "the answer does not fit the bridge (32 KB), ask for less at once",
			}
		end

		return result
	end)

	describe("command", name, description)
end

local function register_all()
	register("eval", eval, "devtools: run Lua { code } in the game, its values described; roots are names in it")
	register("expand", inspect.expand, "devtools: fields of a table or upvalues of a function { ref, offset, limit }")
	register("roots", roots, "devtools: where to start looking: the game's roots, package.loaded, _G")
	register("release", inspect.release, "devtools: let every ref go")
	register("http_body", http_body, "devtools: a page of a request's body { id, part, offset }")
	register("reload_modules", reload_modules, "devtools: move new functions of reloaded modules { modules }")
	describe("state", "app", "devtools: the game's cards, Lua memory and refs, when they change")
	describe("event", "http", "devtools: a request's summary, on its start and on its response")
end

---Starts the debugger once, from the init of a script that lives as long as the game: the state timer runs in that
---script's context. Does nothing without the `automation_bridge` module (release builds, no extension). When the bridge
---refuses the commands it prints why, leaves the game as it was and may be called again.
---@param opts { namespace: string, state?: fun(): table, roots?: table|fun(): table, http_skip?: string[], secret_headers?: string[], secret_fields?: string[] }
---@return boolean started the debugger is on
function M.init(opts)
	check_options(opts)

	if options or not automation_bridge then
		return options ~= nil
	end

	namespace = opts.namespace

	local is_ok, error_text = pcall(register_all)

	if not is_ok then
		print("devtools: not started: " .. tostring(error_text))

		return false
	end

	options = opts

	for _, name in ipairs(opts.secret_headers or {}) do
		http_log.add_secret_header(name)
	end

	for _, name in ipairs(opts.secret_fields or {}) do
		mask.add_secret_name(name)
	end

	-- A new thousand for every millisecond: refs a client kept from the game's previous run open nothing in this one
	inspect.start_refs(math.floor(socket.gettime() * 1000) % 1e9 * 1000)

	original_http_request = http.request
	http.request = http_request_hook

	publish_state()
	timer.delay(STATE_PERIOD, true, publish_state)

	return true
end

---The debugger is on: init ran in a build with the automation bridge
---@return boolean
function M.is_active()
	return options ~= nil
end

return M
