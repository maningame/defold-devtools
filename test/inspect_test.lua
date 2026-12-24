-- Values for the debugger: descriptions, pages of fields, code run on request, refs (devtools/inspect.lua)
package.path = "./?.lua;" .. package.path

local Inspect = require "devtools.inspect"
local Wire = require "devtools.wire"
local check = require "test.check"
local eq = check.eq

-- Text: limits, broken UTF-8, functions by place
eq("short text", Inspect.limit("abc", 10), "abc")
eq("long text", Inspect.limit("abcdef", 3), "abc…")
eq("broken UTF-8", Inspect.sanitize("a\208b"), "a?b")
eq("cut at a whole letter", Inspect.limit("жж", 3), "ж…")
eq("Cyrillic stays", Inspect.sanitize("привет"), "привет")
eq("number", Inspect.text(42), "42")
eq("Lua function by place", Inspect.text(check.eq):match("^function %S+check%.lua:%d+$") ~= nil, true)
eq("C function", Inspect.text(print):match("^function") ~= nil, true)
eq("tostring that fails", Inspect.text(setmetatable({}, { __tostring = function() error("x") end })), "<tostring error>")

-- Descriptions
local s = Inspect.describe("hi")
eq("string type", s.type, "string")
eq("string text", s.text, "hi")
eq("string has no ref", s.ref, nil)

local arr = Inspect.describe({ 1, 2, 3 })
eq("array preview", arr.text, "Array(3)")
eq("array count", arr.count, 3)
eq("array ref", type(arr.ref), "number")

local map = { b = 1, a = 2, [1] = "x", [true] = "t" }
local m = Inspect.describe(map)
eq("map preview", m.text, "{…} (4)")
eq("same table, same ref", Inspect.describe(map).ref, m.ref)

local named = setmetatable({}, { __tostring = function() return "Vec(1, 2)" end })
eq("own tostring", Inspect.describe(named).text, "Vec(1, 2)")

local up = 7
local function closure()
	return up
end
local f = Inspect.describe(closure)
eq("function upvalues", f.count, 1)
eq("function with upvalues has a ref", type(f.ref), "number")
eq("function without upvalues has none", Inspect.describe(function() end).ref, nil)
eq("nil", Inspect.describe(nil).text, "nil")
eq("boolean", Inspect.describe(true).type, "boolean")

-- Fields page by page: numbers, then strings, then the rest, then the metatable
local page = Inspect.expand({ ref = m.ref })
eq("expand ok", page.is_ok, true)
eq("total", page.total, 4)
eq("number key first", page.items[1].key, "1")
eq("number key type", page.items[1].key_type, "number")
eq("then strings sorted", page.items[2].key .. page.items[3].key, "ab")
eq("then the rest", page.items[4].key, "true")
eq("child value", page.items[2].value.text, "2")

local with_meta = setmetatable({ x = 1 }, { __index = {} })
local wm = Inspect.expand({ ref = Inspect.describe(with_meta).ref })
eq("metatable last", wm.items[#wm.items].key, Inspect.METATABLE_KEY)

local big = {}
for i = 1, 250 do
	big[i] = i
end
local second = Inspect.expand({ ref = Inspect.describe(big).ref, offset = 100, limit = 100 })
eq("page offset", second.offset, 100)
eq("page size", #second.items, 100)
eq("page starts after offset", second.items[1].key, "101")
eq("string offset is taken", Inspect.expand({ ref = Inspect.describe(big).ref, offset = "240" }).items[1].key, "241")

-- Pages by size: nine texts of 4000 bytes and binary ones do not fit at once, nothing is lost or repeated
local function open_all(value, limit)
	local ref, keys, pages = Inspect.describe(value).ref, {}, 0

	repeat
		local part = Inspect.expand({ ref = ref, offset = #keys, limit = limit })
		eq("answer fits the bridge", Wire.size(part) <= Wire.LIMIT, true)
		eq("page is not empty", #part.items > 0, true)

		for _, item in ipairs(part.items) do
			keys[#keys + 1] = item.key
		end

		pages = pages + 1
	until #keys >= part.total

	return keys, pages
end

local texts, binaries = {}, {}
for i = 1, 30 do
	texts[i] = string.rep("a", 5000)
	binaries[string.rep("\1", 200) .. i] = string.rep("\0", 5000)
end
local text_keys, text_pages = open_all(texts)
eq("all long texts", table.concat(text_keys, ","), "1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30")
eq("in several pages", text_pages > 1, true)
eq("all binary texts", #open_all(binaries), 30)
local thousands = {}
for i = 1, 5000 do
	thousands[i] = i
end
eq("a huge limit is cut too", #open_all(thousands, 1000000), 5000)

-- Order: numbers, strings by bytes, the rest by their text; holes and negative numbers are fine
local mixed = { [3] = 1, [-1] = 1, [1.5] = 1, b = 1, B = 1, a10 = 1, a9 = 1, [true] = 1, [false] = 1 }
eq("mixed keys in order", table.concat(open_all(mixed, 2), " "), "-1 1.5 3 B a10 a9 b false true")

-- The table may change between pages
local changing = { 1, 2, 3 }
local changing_ref = Inspect.describe(changing).ref
Inspect.expand({ ref = changing_ref, limit = 1 })
changing[2], changing[3], changing[4] = nil, nil, nil
local changed = Inspect.expand({ ref = changing_ref, offset = 1 })
eq("shrunk table: total", changed.total, 1)
eq("shrunk table: nothing more", #changed.items, 0)

local up_page = Inspect.expand({ ref = f.ref })
eq("upvalue name", up_page.items[1].key, "up")
eq("upvalue value", up_page.items[1].value.text, "7")

eq("unknown ref", Inspect.expand({ ref = 999999 }).is_ok, false)
eq("no ref", Inspect.expand({}).is_ok, false)

-- Code: an expression gives its values, a statement runs, errors come back as text
local sum = Inspect.eval({ code = "1 + 1" })
eq("expression", sum.values[1].text, "2")
local many = Inspect.eval({ code = "1, 'a', nil" })
eq("several values", #many.values, 3)
eq("nil value kept", many.values[3].type, "nil")
eq("statement", Inspect.eval({ code = "devtools_test_global = 5" }).is_ok, true)
eq("statement ran", devtools_test_global, 5)
eq("statement returns nothing", #Inspect.eval({ code = "local x = 1" }).values, 0)
local syntax = Inspect.eval({ code = "1 +" })
eq("syntax error", syntax.is_ok, false)
eq("syntax error text", syntax.error:find("devtools", 1, true) ~= nil, true)
local runtime = Inspect.eval({ code = "error('boom')" })
eq("runtime error", runtime.is_ok, false)
eq("runtime error has a traceback", runtime.error:find("boom", 1, true) ~= nil and runtime.error:find("traceback", 1, true) ~= nil, true)
eq("no code", Inspect.eval({}).is_ok, true)
eq("table result opens", Inspect.expand({ ref = Inspect.eval({ code = "{ k = 'v' }" }).values[1].ref }).items[1].key, "k")

-- Globals of the code: _G first, then the given names; assignments go to _G
local env = Inspect.env({ hero = { hp = 3 }, print = "shadowed" })
eq("a name from the list", Inspect.eval({ code = "hero.hp" }, env).values[1].text, "3")
eq("_G wins over a name", Inspect.eval({ code = "type(print)" }, env).values[1].text, "function")
eq("assignment goes to _G", Inspect.eval({ code = "devtools_env_global = hero.hp + 1" }, env).is_ok, true)
eq("assignment landed", devtools_env_global, 4)
eq("closures see the names", Inspect.eval({ code = "(function() return hero.hp end)()" }, env).values[1].text, "3")
eq("no list: only _G", Inspect.eval({ code = "hero" }, Inspect.env(nil)).values[1].type, "nil")
eq("without env: _G", Inspect.eval({ code = "hero" }).values[1].type, "nil")

-- Entries: a list in its order, then map keys sorted
local entries = Inspect.entries({ { "Zeta", 1, "sub" }, { "Alpha", 2 }, beta = 3, alpha = 4 })
eq("entries count", #entries, 4)
eq("list order kept", entries[1].key .. entries[2].key, "ZetaAlpha")
eq("sub kept", entries[1].sub, "sub")
eq("map keys sorted after", entries[3].key .. entries[4].key, "alphabeta")
eq("not a table", #Inspect.entries(nil), 0)

-- Roots: the game's, then package.loaded and _G
local roots = Inspect.roots({ sim = { a = 1 } })
eq("roots ok", roots.is_ok, true)
eq("game root first", roots.items[1].key, "sim")
eq("then package.loaded", roots.items[2].key, "package.loaded")
eq("then _G", roots.items[3].key, "_G")
eq("roots without a list", #Inspect.roots(nil).items, 2)

-- Refs: released all at once, their numbers never open another value
eq("refs counted", Inspect.refs_count() > 0, true)
eq("release ok", Inspect.release().is_ok, true)
eq("refs gone", Inspect.refs_count(), 0)
eq("old ref stale", Inspect.expand({ ref = m.ref }).is_ok, false)

local limit = Inspect.REFS_LIMIT
Inspect.REFS_LIMIT = 3
for _ = 1, 3 do
	Inspect.describe({})
end
eq("at the limit", Inspect.refs_count(), 3)
local crowd = { { n = 1 }, { n = 2 }, { n = 3 }, { n = 4 }, { n = 5 } }
local crowd_page = Inspect.expand({ ref = Inspect.describe(crowd).ref })
Inspect.REFS_LIMIT = limit
for i, item in ipairs(crowd_page.items) do
	eq("refs of one answer over the limit open their own values", Inspect.expand({ ref = item.value.ref }).items[1].value.text, tostring(i))
end

Inspect.release()
local first_ref = Inspect.describe({ gold = 1 }).ref
Inspect.release()
local next_ref = Inspect.describe({ enemy = 1 }).ref
eq("a new number after release", next_ref > first_ref, true)
eq("the old number opens nothing", Inspect.expand({ ref = first_ref }).is_ok, false)
Inspect.start_refs(next_ref + 1000)
eq("numbers of a new run", Inspect.describe({}).ref, next_ref + 1001)
Inspect.start_refs(1)
eq("they never go back", Inspect.describe({}).ref, next_ref + 1002)

-- A released value is not held
local held = setmetatable({}, { __mode = "v" })
held[1] = {}
Inspect.describe(held[1])
collectgarbage()
eq("held under its ref", held[1] ~= nil, true)
Inspect.release()
collectgarbage()
collectgarbage()
eq("free after release", held[1], nil)

check.done("inspect")
