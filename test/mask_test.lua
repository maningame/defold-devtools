-- Secrets in what the debugger keeps: names, addresses, forms, JSON (devtools/mask.lua)
package.path = "./?.lua;" .. package.path

local Mask = require "devtools.mask"
local check = require "test.check"
local eq = check.eq
local HIDDEN = Mask.HIDDEN

local function no_secret(name, text)
	eq(name .. ": " .. text, text:find("S3cret", 1, true), nil)
end

-- Secret names: tokens, passwords, signatures, keys; ordinary fields stay
for _, name in ipairs({ "access_token", "Password", "sign", "key", "data[sign]", "user.token", "authorization", "auth" }) do
	eq(name, Mask.is_secret_name(name), true)
end
for _, name in ipairs({ "pet_id", "signal", "section", "author", "co_author_id", "monkey", "" }) do
	eq("ordinary " .. name, Mask.is_secret_name(name), false)
end
eq("own name before it is added", Mask.is_secret_name("pin"), false)
Mask.add_secret_name("PIN")
eq("own name", Mask.is_secret_name("pin"), true)
eq("own name inside a form's name", Mask.is_secret_name("user[pin]"), true)
eq("own name is whole", Mask.is_secret_name("spin"), false)

-- Address: secret parameters hidden, the others and the anchor in place
eq("token in the address", Mask.mask_url("https://a.ru/api/app?section=state&token=abc&x=1#top"),
	"https://a.ru/api/app?section=state&token=" .. HIDDEN .. "&x=1#top")
eq("an empty token stays", Mask.mask_url("https://a.ru/?token=&a=b"), "https://a.ru/?token=&a=b")
eq("no parameters", Mask.mask_url("https://a.ru/api/pets"), "https://a.ru/api/pets")
eq("an encoded name", Mask.mask_url("https://a.ru/?data%5Bsign%5D=S3cret"), "https://a.ru/?data%5Bsign%5D=" .. HIDDEN)

-- Form
eq("password in a form", Mask.mask_text("email=a%40b.ru&password=S3cret&registration=1"),
	"email=a%40b.ru&password=" .. HIDDEN .. "&registration=1")
eq("first field", Mask.mask_text("token=S3cret"), "token=" .. HIDDEN)
eq("nested name", Mask.mask_text("a=1&data%5Bsign%5D=S3cret"), "a=1&data%5Bsign%5D=" .. HIDDEN)
eq("nothing to hide: byte for byte", Mask.mask_text("text=a+b%20c&empty=&n=%7B1"), "text=a+b%20c&empty=&n=%7B1")
no_secret("JSON in a form", Mask.mask_text("data=%7B%22token%22%3A%22S3cret%22%7D&x=1"))
no_secret("clipped form", Mask.mask_text("x=1&password=S3cr"))

-- JSON
eq("token in JSON", Mask.mask_text("{\"token\": \"abc\", \"pet_id\": 31, \"name\":\"x\"}"),
	"{\"token\": \"" .. HIDDEN .. "\", \"pet_id\": 31, \"name\":\"x\"}")
eq("nothing to hide: byte for byte", Mask.mask_text("[ {\"a\" : \"x\\\"y\\u0416\"},\n 2 ]"), "[ {\"a\" : \"x\\\"y\\u0416\"},\n 2 ]")
eq("quote in the value", Mask.mask_text([[{"password":"ab\"S3cret\\","x":1}]]), [[{"password":"<hidden>","x":1}]])
eq("number", Mask.mask_text([[{"password":123456,"x":1}]]), [[{"password":"<hidden>","x":1}]])
eq("array", Mask.mask_text([[{"tokens":["S3cret",{"a":"]"}],"x":1}]]), [[{"tokens":"<hidden>","x":1}]])
eq("object", Mask.mask_text([[{"auth":{"a":{"b":"S3}cret"}},"x":1}]]), [[{"auth":"<hidden>","x":1}]])
eq("deep field", Mask.mask_text([[{"a":[{"b":{"sid":"S3cret"}}]}]]), [[{"a":[{"b":{"sid":"<hidden>"}}]}]])
eq("true, null and empty stay", Mask.mask_text([[{"auth":true,"token":null,"sign":""}]]), [[{"auth":true,"token":null,"sign":""}]])
eq("a value named as a secret stays", Mask.mask_text([[{"kind":"token","x":"key"}]]), [[{"kind":"token","x":"key"}]])
eq("escaped name", Mask.mask_text([[{"to\u006ben":"S3cret"}]]), [[{"to\u006ben":"<hidden>"}]])
eq("JSON in a string", Mask.mask_text([[{"data":"{\"token\":\"S3cret\",\"n\":\"\\u0416\\n\"}","x":1}]]),
	[[{"data":"{\"token\":\"<hidden>\",\"n\":\"\\u0416\\n\"}","x":1}]])
eq("a string with its own escapes", Mask.mask_text([[{"d":"{\"token\":\"S3cret\",\"n\":\"\u0416\ud83d\ude00\"}"}]]),
	[[{"d":"{\"token\":\"<hidden>\",\"n\":\"Ж😀\"}"}]])
eq("form in a string", Mask.mask_text([[{"launch":"id=7&sign=S3cret"}]]), [[{"launch":"id=7&sign=<hidden>"}]])
no_secret("lines of JSON", Mask.mask_text("{\"token\":\"S3cret\"}\n{\"token\":\"S3cret\"}"))

-- Clipped at any byte: no piece of a secret after its name
local whole = [[{"a":1,"password":"S3cret\"S3cret","list":{"tokens":["S3cret"]},"data":"{\"token\":\"S3cret\"}"}]]
for length = 1, #whole do
	local masked = Mask.mask_text(whole:sub(1, length))

	if masked:find("S3", 1, true) then
		error("clipped at " .. length .. ": " .. masked)
	end
end
eq("clipped value is hidden", Mask.mask_text([[{"password":"S3cr]]), [[{"password":"<hidden>"]])

-- Not JSON at all: comes back as it is, and never fails
for _, text in ipairs({ "", "\"", "\\", "{", "}}]]", "\"a\":", "\"token\":", "\"token\":}", "<html a=\"b\">x</html>", "a\\\"b", "\255\254" }) do
	eq("broken " .. text, Mask.mask_text(text), text)
end

check.done("mask")
