-- The public module on a fake engine: options, commands, the state, the http.request hook (devtools/devtools.lua).
-- automation_bridge, timer, http, json and socket are stand-ins with the engine's signatures.
package.path = "./?.lua;" .. package.path

local check = require "test.check"
local eq = check.eq

-- A JSON encoder good enough to compare states: sorted keys
local function encode(value)
	local t = type(value)

	if t == "table" then
		local keys = {}

		for k in pairs(value) do
			table.insert(keys, tostring(k))
		end

		table.sort(keys)

		local parts = {}

		for _, k in ipairs(keys) do
			local v = value[k] ~= nil and value[k] or value[tonumber(k)]
			table.insert(parts, string.format("%q:%s", k, encode(v)))
		end

		return "{" .. table.concat(parts, ",") .. "}"
	end

	return string.format("%q", tostring(value))
end

json = { encode = encode }
socket = { gettime = function() return 1000.5 end }

-- Lua memory moves with every call; the state should change only when the game's cards do
local engine_collectgarbage = collectgarbage
collectgarbage = function(opt, ...)
	if opt == "count" then
		return 2048.5
	end

	return engine_collectgarbage(opt, ...)
end

local timers = {}
timer = {
	delay = function(delay, is_repeat, fn)
		table.insert(timers, { delay = delay, is_repeat = is_repeat, fn = fn })
	end,
}

local sent = {}
http = {
	request = function(url, method, callback, headers, post_data, options)
		table.insert(sent, { url = url, method = method, callback = callback, headers = headers, post_data = post_data })
	end,
}
local engine_request = http.request

local function load_devtools()
	package.loaded["devtools.devtools"] = nil
	return require "devtools.devtools"
end

-- Without the bridge: nothing starts, nothing is replaced, but bad options still fail
automation_bridge = nil
local devtools = load_devtools()
eq("no bridge: not started", devtools.init({ namespace = "game" }), false)
eq("no bridge: not active", devtools.is_active(), false)
eq("no bridge: http.request untouched", http.request, engine_request)
eq("no bridge: no timer", #timers, 0)
eq("bad namespace fails", pcall(devtools.init, { namespace = "My Game" }), false)
eq("no namespace fails", pcall(devtools.init, {}), false)
eq("long namespace fails", pcall(devtools.init, { namespace = string.rep("a", 41) }), false)
eq("state must be a function", pcall(devtools.init, { namespace = "game", state = {} }), false)
eq("http_skip must be strings", pcall(devtools.init, { namespace = "game", http_skip = { 1 } }), false)
eq("no options fails", pcall(devtools.init), false)

-- The bridge
local commands, published, events = {}, {}, {}
automation_bridge = {
	command = function(name, fn)
		commands[name] = fn
	end,
	publish = function(name, value)
		table.insert(published, { name = name, value = value })
	end,
	emit = function(name, value)
		table.insert(events, { name = name, value = value })
	end,
}

local hash_scene = newproxy(true)
getmetatable(hash_scene).__tostring = function() return "hash: [/main]" end

local biome = "yard"
local sim = { hp = 10 }
devtools = load_devtools()
eq("started", devtools.init({
	namespace = "game",
	state = function()
		return { { "Scene", hash_scene }, { "Biome", biome, "hour I" } }
	end,
	roots = function()
		return { sim = sim }
	end,
	http_skip = { "net/api.lua" },
	secret_headers = { "App-Mob" },
}), true)
eq("active", devtools.is_active(), true)
eq("second init keeps the first", devtools.init({ namespace = "other" }), true)

for _, name in ipairs({ "eval", "expand", "roots", "release", "http_body", "reload_modules" }) do
	eq("command " .. name, type(commands["game." .. name]), "function")
end
eq("no commands of the second init", commands["other.eval"], nil)

-- The state: published at once and by a repeating timer, only when it changed
eq("one timer", #timers, 1)
eq("timer repeats", timers[1].is_repeat, true)
eq("state published", #published, 1)
local state = published[1].value
eq("state name", published[1].name, "game.app")
eq("version", state.devtools, devtools.VERSION)
eq("first card label", state.fields[1].label, "Scene")
eq("hash without wrapper", state.fields[1].value, "/main")
eq("second card", state.fields[2].value, "yard")
eq("card sub", state.fields[2].sub, "hour I")
eq("memory", state.memory_kb, 2048)
eq("refs", state.refs, 0)

timers[1].fn()
eq("unchanged state is not sent again", #published, 1)
biome = "pools"
timers[1].fn()
eq("changed state is sent", #published, 2)
eq("new value", published[2].value.fields[2].value, "pools")

-- Commands: answers and errors
local answer = commands["game.eval"]({ code = "1 + 2" })
eq("eval", answer.values[1].text, "3")
eq("eval without data", commands["game.eval"](nil).is_ok, true)
eq("eval sees roots by name", commands["game.eval"]({ code = "sim.hp" }).values[1].text, "10")
eq("eval still sees globals", commands["game.eval"]({ code = "type(json)" }).values[1].text, "table")
local roots = commands["game.roots"]({})
eq("roots from the function", roots.items[1].key, "sim")
local opened = commands["game.expand"]({ ref = roots.items[1].value.ref })
eq("expand a root", opened.items[1].key, "hp")
eq("release", commands["game.release"]({}).is_ok, true)

-- http.request: written down with secrets hidden, the game's callback called as before
eq("http.request replaced", http.request ~= engine_request, true)
local got
local function make_request()
	http.request("https://a.ru/api?token=abc&x=1", "POST", function(self, id, response)
		got = response
	end, { ["App-Mob"] = "1", Accept = "json" }, "{\"password\":\"p\",\"n\":1}")
end
make_request()
eq("engine got the request", #sent, 1)
eq("engine got the address as is", sent[1].url, "https://a.ru/api?token=abc&x=1")
eq("engine got the headers as is", sent[1].headers["App-Mob"], "1")
eq("request event", events[#events].name, "game.http")
local summary = events[#events].value
eq("request id", summary.id, 1)
eq("token hidden in the summary", summary.url:find("abc", 1, true), nil)
eq("source is the caller", summary.source:match("devtools_test%.lua:%d+$") ~= nil, true)
eq("no status yet", summary.status, nil)

local pending = commands["game.http_body"]({ id = 1, part = "response" })
eq("response pending", pending.is_pending, true)
local request_body = commands["game.http_body"]({ id = 1, part = "request" })
eq("request body secret hidden", request_body.text:find("\"p\"", 1, true), nil)
eq("own header hidden", request_body.headers["App-Mob"], "<hidden>")
eq("other header kept", request_body.headers.Accept, "json")

sent[1].callback({}, 1, { status = 200, headers = { ["content-type"] = "application/json" }, response = "{\"ok\":true}" })
eq("game callback called", got.status, 200)
eq("response event", events[#events].value.status, 200)
eq("response size", events[#events].value.size, 11)
local response_body = commands["game.http_body"]({ id = 1, part = "response" })
eq("response body", response_body.text, "{\"ok\":true}")
eq("unknown request", commands["game.http_body"]({ id = 99 }).is_ok, false)

-- A request without a callback still works
http.request("https://a.ru/fire", "GET")
sent[#sent].callback({}, 2, { status = 204 })
eq("no callback: response written", events[#events].value.status, 204)

-- Who called: frames in http_skip are passed over
local api = assert(loadstring("return function(f) return f() end", "=net/api.lua"))()
api(make_request)
eq("skipped file passed over", events[#events].value.source:match("devtools_test%.lua:%d+$") ~= nil, true)

-- The ring keeps the latest requests only
local http_log = require "devtools.http"
local ring = http_log.RING
http_log.RING = 3
for _ = 1, 5 do
	http.request("https://a.ru/r", "GET", function() end)
end
eq("old request forgotten", commands["game.http_body"]({ id = 4, part = "request" }).is_ok, false)
eq("latest request kept", commands["game.http_body"]({ id = 8, part = "request" }).is_ok, true)
http_log.RING = ring

-- reload_modules: patched in place, bad names left out
package.loaded["test.fixture_mod"] = nil
package.preload["test.fixture_mod"] = function()
	return { version = function() return 1 end }
end
local mod = require "test.fixture_mod"
package.preload["test.fixture_mod"] = function()
	return { version = function() return 2 end }
end
local reloaded = commands["game.reload_modules"]({ modules = { "test.fixture_mod", "bad/name", "not.loaded" } })
eq("reload ok", reloaded.is_ok, true)
eq("bad name left out", #reloaded.items, 2)
eq("patched", reloaded.items[1].result, "patched")
eq("holder sees new code", mod.version(), 2)
eq("not loaded", reloaded.items[2].result, "not_loaded")
eq("no modules", #commands["game.reload_modules"]({}).items, 0)

-- A second game whose state and roots fail: the error goes into the state and the answer, memory stays
local failing = true
local commands2, published2 = {}, {}
automation_bridge = {
	command = function(name, fn) commands2[name] = fn end,
	publish = function(_, value) table.insert(published2, value) end,
	emit = function() end,
}
local broken = load_devtools()
broken.init({
	namespace = "broken",
	state = function()
		if failing then
			error("no world")
		end

		return {}
	end,
	roots = function()
		error("no roots")
	end,
})
eq("state error", published2[1].error:find("no world", 1, true) ~= nil, true)
eq("state error keeps memory", published2[1].memory_kb, 2048)
failing = false
timers[#timers].fn()
eq("empty state has no fields", published2[2].fields, nil)
eq("empty state has no error", published2[2].error, nil)
eq("eval works when roots fail", commands2["broken.eval"]({ code = "1" }).values[1].text, "1")
local roots_error = commands2["broken.roots"]({})
eq("failing command answers", roots_error.is_ok, false)
eq("failing command error", roots_error.error:find("no roots", 1, true) ~= nil, true)

check.done("devtools")
