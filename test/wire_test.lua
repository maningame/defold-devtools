-- What fits one answer of the bridge: the size of JSON, texts cut at whole letters (devtools/wire.lua)
package.path = "./?.lua;" .. package.path

local Wire = require "devtools.wire"
local check = require "test.check"
local eq = check.eq

-- The size of strings as json.encode writes them
eq("plain", Wire.string_size("abc"), 5)
eq("quote, slash, backslash", Wire.string_size("\"/\\"), 8)
eq("line break and tab", Wire.string_size("\n\t"), 6)
eq("control characters", Wire.string_size("\0\1\31\127"), 26)
eq("Cyrillic is not escaped", Wire.string_size("ж"), 4)
eq("a table is not less than its JSON", Wire.size({ a = 1, b = { "x", "y" } }) >= #"{\"a\":1,\"b\":[\"x\",\"y\"]}", true)
eq("a list has no keys", Wire.size({ "a", "b" }), 2 + 4 + 4)
eq("a list with a hole has them", Wire.size({ "a", nil, "c" }) >= #"{\"1\":\"a\",\"3\":\"c\"}", true)

-- Whole letters: Cyrillic 2 bytes, Chinese 3, emoji 4
eq("short text stays", Wire.cut("жж", 10), "жж")
eq("exact length", Wire.cut("жж", 4), "жж")
for _, letter in ipairs({ "ж", "中", "😀" }) do
	local text = string.rep(letter, 5)

	for limit = #letter, #text - 1 do
		local part = Wire.cut(text, limit)
		eq(letter .. " whole at " .. limit, #part % #letter, 0)
		eq(letter .. " within " .. limit, #part <= limit and limit - #part < #letter, true)
	end
end
eq("not UTF-8: by bytes", #Wire.cut(string.rep("\150", 20), 10), 10)
eq("a limit less than a letter still moves", #Wire.cut("😀", 2), 2)

-- Room in JSON: escapes make the text shorter, one letter always goes
local quotes = Wire.fit(string.rep("\"a\",", 1000), 4000, 3000)
eq("fits the room", Wire.string_size(quotes) <= 3000, true)
eq("uses the room", Wire.string_size(quotes) > 2700, true)
eq("nothing to shorten", #Wire.fit(string.rep("a", 1000), 1000, 1002), 1000)
eq("no room: still a letter", Wire.fit("жжжжжж", 100, 0), "жж")

check.done("wire")
