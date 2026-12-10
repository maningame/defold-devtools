-- What a request keeps: hidden secrets, clipped bodies, binary bodies, pages, the summary (devtools/http.lua)
package.path = "./?.lua;" .. package.path

local Http = require "devtools.http"
local check = require "test.check"
local eq = check.eq

-- Secret names: tokens, passwords, signatures, keys; ordinary fields stay
eq("access_token", Http.is_secret_name("access_token"), true)
eq("Password", Http.is_secret_name("Password"), true)
eq("sign", Http.is_secret_name("sign"), true)
eq("key", Http.is_secret_name("key"), true)
eq("pet_id", Http.is_secret_name("pet_id"), false)
eq("signal is not a signature", Http.is_secret_name("signal"), false)
eq("section", Http.is_secret_name("section"), false)

-- Login headers hidden in any case, the game's own one once added, the rest as strings
local before = Http.mask_headers({ ["App-Mob"] = "123" })
eq("own header before it is added", before["App-Mob"], "123")
Http.add_secret_header("App-Mob")
local headers = Http.mask_headers({ ["app-mob"] = "123", Authorization = "Bearer x", ["Content-Length"] = 42 })
eq("own header", headers["app-mob"], Http.HIDDEN)
eq("Authorization", headers.Authorization, Http.HIDDEN)
eq("Content-Length as a string", headers["Content-Length"], "42")
eq("no headers", next(Http.mask_headers(nil)), nil)

-- Address: secret parameters hidden, the others and the anchor in place
eq("token in the address", Http.mask_url("https://a.ru/api/app?section=state&token=abc&x=1#top"),
	"https://a.ru/api/app?section=state&token=" .. Http.HIDDEN .. "&x=1#top")
eq("an empty token stays", Http.mask_url("https://a.ru/?token=&a=b"), "https://a.ru/?token=&a=b")
eq("no parameters", Http.mask_url("https://a.ru/api/pets"), "https://a.ru/api/pets")

-- JSON: string values of secret fields hidden
eq("token in JSON", Http.mask_json("{\"token\": \"abc\", \"pet_id\": 31, \"name\":\"x\"}"),
	"{\"token\": \"" .. Http.HIDDEN .. "\", \"pet_id\": 31, \"name\":\"x\"}")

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

-- Pages: from an offset, at most PAGE, with the whole length
local body = { text = string.rep("б", Http.PAGE) }
local first = Http.page(body, 0)
eq("first page", #first.text, Http.PAGE)
eq("whole length", first.total, #body.text)
eq("second page", #Http.page(body, Http.PAGE).text, #body.text - Http.PAGE)
eq("page without a body", Http.page(nil, 0).total, 0)
eq("bad offset", Http.page(body, "x").offset, 0)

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

check.done("http")
