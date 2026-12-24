-- What a request keeps: hidden secrets, clipped bodies, binary bodies, pages, memory, the summary (devtools/http.lua)
package.path = "./?.lua;" .. package.path

local Http = require "devtools.http"
local Mask = require "devtools.mask"
local Wire = require "devtools.wire"
local check = require "test.check"
local eq = check.eq

-- Login headers hidden in any case, the game's own one once added, the rest as strings
local before = Http.mask_headers({ ["App-Mob"] = "123" })
eq("own header before it is added", before["App-Mob"], "123")
Http.add_secret_header("App-Mob")
local headers = Http.mask_headers({ ["app-mob"] = "123", Authorization = "Bearer x", ["Content-Length"] = 42 })
eq("own header", headers["app-mob"], Mask.HIDDEN)
eq("Authorization", headers.Authorization, Mask.HIDDEN)
eq("Content-Length as a string", headers["Content-Length"], "42")
eq("no headers", next(Http.mask_headers(nil)), nil)

-- Text and binary
eq("JSON is text", Http.is_text("{\"a\":1}\n\t"), true)
eq("Cyrillic is text", Http.is_text("привет"), true)
eq("PNG is not text", Http.is_text("\137PNG\r\n\26\n\0\0"), false)

local binary = Http.body("PK\3\4\0\0zip", 100)
eq("binary has no text", binary.text, nil)
eq("binary has a size", binary.size, 9)
eq("binary is marked", binary.is_binary, true)

local long = Http.body(string.rep("a", 10), 4)
eq("long is clipped", long.text, "aaaa")
eq("size before clipping", long.size, 10)
eq("clipping is marked", long.is_clipped, true)
eq("empty body", Http.body(nil, 10).size, 0)
eq("clipped at a whole letter", Http.body("жжж", 5).text, "жж")
eq("secrets of a body", Http.body("password=S3cret", 100).text, "password=" .. Mask.HIDDEN)
eq("a secret at the clip", Http.body("{\"token\":\"S3cret\"}", 13).text, "{\"token\":" .. "\"" .. Mask.HIDDEN .. "\"")

-- Pages: from an offset, at most PAGE, with the whole length
local body = { text = string.rep("б", Http.PAGE) }
local first = Http.page(body, 0)
eq("first page", #first.text, Http.PAGE)
eq("whole length", first.total, #body.text)
eq("next page", first.next_offset, Http.PAGE)
eq("second page", #Http.page(body, Http.PAGE).text, #body.text - Http.PAGE)
eq("page without a body", Http.page(nil, 0).total, 0)
eq("bad offset", Http.page(body, "x").offset, 0)
eq("past the end: nothing, and the end is reached", Http.page(body, 1e9).next_offset >= #body.text, true)

-- All pages by next_offset make the same text, each fits its room
local function read_all(text, room)
	local parts, offset, pages = {}, 0, 0

	repeat
		local page = Http.page({ text = text }, offset, room)
		eq("page fits", Wire.string_size(page.text) <= room, true)
		eq("page moves", page.next_offset > offset, true)
		parts[#parts + 1] = page.text
		offset = page.next_offset
		pages = pages + 1
	until offset >= page.total

	return table.concat(parts), parts, pages
end

for name, text in pairs({
	ascii = string.rep("abcdefg", 9000),
	cyrillic = "x" .. string.rep("ж", 40000),
	chinese = "x" .. string.rep("中文", 12000),
	emoji = "xy" .. string.rep("😀ж", 9000),
	quotes = string.rep("\"a\",", 15000),
	broken = string.rep("\208x\150\150\150\150\150\255", 8000),
}) do
	local joined, parts = read_all(text, 30000)
	eq(name .. " joined", joined == text, true)

	if name ~= "broken" then
		for _, part in ipairs(parts) do
			eq(name .. " whole letters", part:find("^[\128-\191]"), nil)
		end
	end
end

-- A client reads at most 20 pages: the longest body of nothing but quotes still goes
local _, _, pages = read_all(string.rep("\"", Http.RESPONSE_LIMIT), 31000)
eq("the longest body in 20 pages", pages <= 20, true)

-- Summary: no bodies, the size from the body or Content-Length, the address clipped
local summary = Http.summary({
	id = 7,
	method = "POST",
	url = "https://a.ru/" .. string.rep("x", Http.URL_LIMIT),
	source = "net/api.lua:120",
	at = 1700000000000,
	duration_ms = 812,
	response = { status = 500, headers = { ["Content-Length"] = "88" }, body = { size = 0, text = "" } },
})
eq("status", summary.status, 500)
eq("size from the header", summary.size, 88)
eq("address clipped", #summary.url, Http.URL_LIMIT)
eq("no body", summary.body, nil)
eq("a pending request has no status", Http.summary({ id = 1, method = "GET", url = "u", at = 1 }).status, nil)

-- Memory: past the budget the oldest bodies go, what is known of the requests stays
local limit, ring = Http.BODIES_LIMIT, Http.RING
Http.BODIES_LIMIT = 1000
local first_record = Http.open("https://a.ru/1", "POST", {}, string.rep("a", 400), "a.lua:1", 1)
Http.close(first_record, 200, { ["x-a"] = "1" }, string.rep("b", 400), nil, 1.5)
eq("kept in the budget", Http.bodies_size(), 800)
eq("duration", first_record.duration_ms, 500)
local second_record = Http.open("https://a.ru/2", "POST", {}, string.rep("c", 400), "a.lua:1", 2)
eq("within the budget", Http.bodies_size() <= 1000, true)
eq("the oldest request body is dropped", first_record.request.body.is_dropped, true)
eq("its size is known", first_record.request.body.size, 400)
eq("its headers stay", first_record.response.headers["x-a"], "1")
eq("the new one stays", #second_record.request.body.text, 400)

-- A response to a request that is out of the ring: it is told of, its body is not kept
Http.RING = 2
local late = Http.open("https://a.ru/3", "GET", nil, nil, "a.lua:1", 3)
Http.open("https://a.ru/4", "GET", nil, nil, "a.lua:1", 4)
Http.open("https://a.ru/5", "GET", nil, nil, "a.lua:1", 5)
eq("out of the ring", Http.find(late.id), nil)
local before_late = Http.bodies_size()
Http.close(late, 200, nil, "late", nil, 6)
eq("no memory for it", Http.bodies_size(), before_late)
eq("but a summary", Http.summary(late).status, 200)

-- Thousands of requests, answers sixteen times smaller than the longest, the budget too
Http.RING, Http.BODIES_LIMIT = ring, limit / 16
local big = string.rep("x", Http.RESPONSE_LIMIT / 16)
for i = 1, 3000 do
	Http.close(Http.open("https://a.ru/n", "GET", nil, nil, "a.lua:1", i), 200, nil, big, nil, i)
end
eq("never past the budget", Http.bodies_size() <= Http.BODIES_LIMIT, true)
eq("the budget is in use", Http.bodies_size() > Http.BODIES_LIMIT * 0.9, true)
local newest = Http.find(3005)
eq("the newest body is there", #newest.response.body.text, #big)
eq("the ring's oldest is known", Http.find(3005 - ring + 1).response.status, 200)
eq("older ones are gone", Http.find(3005 - ring), nil)

local held = 0
for id = 3005 - ring + 1, 3005 do
	held = held + #(Http.find(id).response.body.text or "")
end
eq("the count is right", held, Http.bodies_size())

check.done("http")
