-- Values for the debugger: descriptions, pages of fields, code run on request, refs (devtools/inspect.lua)
package.path = "./?.lua;" .. package.path

local Inspect = require "devtools.inspect"
local check = require "test.check"
local eq = check.eq

-- Text: limits, broken UTF-8, functions by place
eq("short text", Inspect.limit("abc", 10), "abc")
eq("long text", Inspect.limit("abcdef", 3), "abc…")
eq("broken UTF-8", Inspect.sanitize("a\208b"), "a?b")
eq("cut in the middle of a letter", Inspect.limit("жж", 3), "ж?…")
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

-- Refs: released all at once, renumbered after the limit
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
eq("over the limit starts again", Inspect.describe({}).ref, 1)
Inspect.REFS_LIMIT = limit

check.done("inspect")
