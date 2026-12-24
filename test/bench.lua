-- What the inspector and the HTTP log cost: medians on big tables and a 256 KB answer.
--
--   luajit test/bench.lua [folder of another copy of the library, to compare]
package.path = (arg[1] or ".") .. "/?.lua;" .. package.path

local Inspect = require "devtools.inspect"
local Http = require "devtools.http"

local RUNS = 7

local function median(fn)
	local times = {}

	for i = 1, RUNS do
		local started = os.clock()
		fn()
		times[i] = (os.clock() - started) * 1000
	end

	table.sort(times)

	return times[math.ceil(RUNS / 2)]
end

local function garbage(fn)
	collectgarbage()
	collectgarbage("stop")
	local before = collectgarbage("count")
	fn()
	local size = collectgarbage("count") - before
	collectgarbage("restart")

	return size
end

local KEYS = {
	strings = function(i, count) return "key_" .. (i * 7919 % count) end,
	array = function(i) return i end,
	others = function(i) return setmetatable({}, { __tostring = function() return "hash: [" .. i .. "]" end }) end,
}

for _, kind in ipairs({ "strings", "array", "others" }) do
	for _, count in ipairs({ 1000, 10000, 50000 }) do
		-- Keys with a tostring of their own are few in a game, and 50 000 of them only slow the bench down
		if kind ~= "others" or count == 1000 then
			local value = {}

			for i = 1, count do
				value[KEYS[kind](i, count)] = i
			end

			local ref = Inspect.describe(value).ref
			local function open()
				return Inspect.expand({ ref = ref, limit = 10 })
			end

			open()
			print(string.format("expand, %s, %d keys: %.1f ms, %.0f KiB of garbage", kind, count, median(open), garbage(open)))
		end
	end
end

local items = {}

for i = 1, 6000 do
	items[i] = string.format("{\"id\":%d,\"name\":\"Клинок %d\",\"ok\":true}", i, i)
end

local body = string.sub("[" .. table.concat(items, ",") .. "]", 1, Http.RESPONSE_LIMIT)
print(string.format("an answer of %d KB: %.1f ms", #body / 1024, median(function() Http.body(body, Http.RESPONSE_LIMIT) end)))
