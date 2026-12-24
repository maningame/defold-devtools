# Devtools: the protocol

What a debugger client finds in a game that runs `devtools.init`. Everything goes through the HTTP API of
[extension-automation-bridge](https://github.com/defold/extension-automation-bridge) at
`http://127.0.0.1:<engine service port>/automation-bridge/v2`: published state, events and named commands. The library
adds nothing to the HTTP side; `<ns>` below is the `namespace` the game passed to `init`.

Both the library and `test/e2e.js` follow this document; the end-to-end test checks it on a real engine.

## When it is on

- Debug builds only: release builds have neither the bridge's HTTP API nor its Lua module.
- The game depends on extension-automation-bridge and sets `[automation_bridge] application_api = 1`.
- The game calls `devtools.init` once, from the `init` of a script that lives as long as the game.

Without the bridge `init` returns `false` and changes nothing: `http.request` stays the engine's own, no command is
registered, no timer runs.

## Finding the debugger

A client looks for a published state named `<ns>.app` (`GET /state`, a name matching `^[a-z][a-z0-9_]*\.app$`).
Its namespace is the prefix of every command and event below. `GET /application/catalog` lists them too, each with a
one-line description that starts with `devtools:`.

## State `<ns>.app`

Published at `init` and then when the cards, the refs or the error changed, looked at about once a second. Lua memory
changes all the time, so alone it is published about every ten seconds: each state takes a place in the ring of events.

```json
{
  "devtools": "1.1.0",
  "fields": [
    { "label": "Biome", "value": "yard", "sub": "hour I" },
    { "label": "Scene", "value": "/main" }
  ],
  "memory_kb": 5120,
  "refs": 12
}
```

| Field | Meaning |
|---|---|
| `devtools` | the library's version |
| `fields` | the game's cards in the game's order, from its `state` function; absent when there are none |
| `fields[].label` | text, at most 60 bytes |
| `fields[].value`, `fields[].sub` | text, at most 160 bytes; a hash without its `hash: [ ]` wrapper; `sub` is optional |
| `memory_kb` | Lua memory, `collectgarbage("count")` rounded down |
| `refs` | values the inspector holds (section «Refs») |
| `error` | instead of `fields` when the game's `state` function failed or the cards do not fit the bridge: the message |

## Event `<ns>.http`

Every `http.request` of the game, twice: when it starts and when the response comes. With `report_progress` the calls
in between make no events. A request the engine refuses with an error makes none either.

```json
{ "id": 7, "method": "POST", "url": "https://api.example.com/save?token=<hidden>", "source": "game/net.lua:120",
  "at": 1765370000000, "status": 200, "duration_ms": 312, "size": 2048, "is_binary": null, "error": null }
```

| Field | Meaning |
|---|---|
| `id` | the request's number in this run, from 1 |
| `url` | secret query values hidden, at most 2000 bytes |
| `source` | `file:line` of the Lua code that made the request; files in `http_skip` (the game's API client) are passed over |
| `at` | start, ms since the Unix epoch |
| `status`, `duration_ms`, `size`, `is_binary`, `error` | only in the response event; `size` from the body, else from `Content-Length` |

The library keeps the latest 500 requests with their headers for `http_body`, and their bodies up to 16 MB together:
past that the oldest bodies are dropped, their sizes and headers stay.

## Commands

Submitted as `POST /commands` with `{ "name": "<ns>.<command>", "data": "<JSON string>", "timeout_ms": … }`, the result
read from `GET /commands?id=…`. Every result is an object with `is_ok`; when it is `false`, `error` holds the text.
A command that fails inside answers the same way, it never breaks the bridge. So does an answer that is larger than the
bridge takes, for instance `eval` with many long values.

### Values

A value in a result is described, not sent as is:

```json
{ "type": "table", "text": "{…} (12)", "count": 12, "ref": 41 }
```

| Field | Meaning |
|---|---|
| `type` | Lua type |
| `text` | strings up to 4000 bytes, everything else up to 160: `Array(n)` for a list, `{…} (n)` for a table, its `__tostring` if it has one, `function file:line` for a Lua function |
| `count` | fields of a table, upvalues of a function |
| `ref` | a number to open the table or the function with `expand`; functions without upvalues have none |

All text is valid UTF-8: a broken byte becomes `?`.

### `<ns>.eval` — `{ code }`

Runs Lua in the game: first as an expression (`return <code>`), then as a statement. A name that is not a global
is looked up among the game's `roots`, so a game without globals can write `S.souls`; `_G` wins on a clash, and
assignments go to `_G`. Answers
`{ is_ok, values: [value…] }`; a syntax or runtime error answers `{ is_ok: false, error }` with a traceback. Anything
can be run, so a client should send it only on a person's own action.

### `<ns>.expand` — `{ ref, offset = 0, limit = 100 }`

The fields of a table or the upvalues of a function, page by page:
`{ is_ok, total, offset, items: [{ key, key_type, value }] }`. Keys come numbers first in order, then strings sorted,
then the rest; a table's metatable comes last under the key `[[metatable]]`. An unknown ref answers `is_ok: false`.

A page may be shorter than `limit`, when more does not fit the bridge, but never empty before the end: ask on from
`offset` + the number of `items` until it reaches `total`.

### `<ns>.roots` — `{}`

Where to start: `{ is_ok, items: [{ key, value }] }` — the game's `roots` in the game's order, then `package.loaded`
and `_G`.

### `<ns>.release` — `{}`

Lets every ref go. A client calls it when it no longer shows the values it opened.

### `<ns>.http_body` — `{ id, part = "response" | "request", offset = 0 }`

A page of a request's body, at most 24 576 bytes of text, less when quotes and headers take the bridge's room:
`{ is_ok, headers, status, error, size, is_binary, is_clipped, is_dropped, text, offset, next_offset, total }`.
`offset`, `next_offset` and `total` are bytes of UTF-8, not letters. Ask on from `next_offset` until it reaches `total`;
pages hold whole letters and join into the same text. The library 1.0.0 has no `next_offset`: count the bytes of the
text, and mind a letter broken at the end of a page. A response not yet in answers
`{ is_ok: true, is_pending: true }`; a request out of the 500 kept answers `is_ok: false`. A binary body has no text,
only `size`; text bodies are kept up to 64 KiB (request) and 256 KiB (response), longer ones are clipped and marked
`is_clipped`. A body dropped to save memory has no text and is marked `is_dropped`.

### `<ns>.reload_modules` — `{ modules: ["game.sim", …] }`

For a client that has just made the engine run changed Lua modules again (`POST /post/@resource/reload` of the engine
service). `require` still hands out the old tables, so each module is required afresh, its functions and new fields
move into the old table, and the old table's data stays. Functions the game put into the module from other files
(hooks such as `analytics.play = function() … end` in a script) stay too. The new code's own table is emptied and
reads and writes through to the old one, so the new functions' `M.x` is the old table's data and hooks; a module
table with a metatable of its own is left as it is. The module's locals (counters, caches) start anew. Answers
`{ is_ok, items: [{ name, result, fields?, error? }] }`:

| `result` | Meaning |
|---|---|
| `patched` | the old table got `fields` new functions and fields |
| `replaced` | the module is not a table: `package.loaded` holds the new value |
| `not_loaded` | nobody required the module, it was left alone |
| `error` | the new code failed; the old module stays |

What a reload does not change:

- a value in the module's table, constants too: after `M.SPEED = 5` becomes `M.SPEED = 9` in the code, `M.SPEED` is 5;
  a `local SPEED` is new;
- a function someone keeps in a local or passed as a callback: it is the old one;
- a function removed from the code: it stays in the table;
- the new code's own table is empty, so `pairs(M)`, `next(M)` and `#M` inside the module find nothing; `M.x` works;
- a module table with a metatable: its functions are new, but the `M.x` they write is not the old table's.

Names that are not module names (`a.b-c` is, `a/b` and `a..b` are not) are left out of `items`.

## Secrets

Hidden as `<hidden>` in everything the debugger keeps; the game's own request goes out unchanged.

- Headers: `Authorization`, `Proxy-Authorization`, `Cookie`, `Set-Cookie`, `X-Api-Key`, `X-Auth-Token` and the game's
  `secret_headers`, any case.
- Query parameters, fields of forms (`a=1&password=…`) and of JSON named `key`, `sid`, `sig`, `sign` or containing
  `token`, `secret`, `passw`, `signature`, `auth` (but not `author`), `api_key`, `apikey`, `session_key`, and the game's
  `secret_fields`, any case. `data[sign]` is `sign` too.
- In JSON the value is hidden whole: a string, a number, an array, an object. `true`, `false`, `null` and empty strings
  stay. JSON and forms inside string values are looked into as well.
- A body clipped in the middle of a secret keeps no part of it.

Not hidden: other formats (multipart, XML), secrets under ordinary names, and the game's own cards. `eval` and `expand`
show the game's memory as it is.

## Refs

A described table or function is held under its ref until `release`, so it stays alive while a client looks at it.
At 20 000 refs the library lets them all go before its next answer; a client meets that as a stale ref. The numbers are
never used twice, also after `release` and in the game's next run, so an old ref answers `is_ok: false` and never opens
another value. They are large (up to 12 digits): keep them as numbers of 64 bits.

## Limits from the bridge

Command results and state are at most 32 KiB of JSON and 16 levels deep. The library measures its answers: that is why
pages of bodies and tables differ in length. The event ring holds `[automation_bridge] event_capacity` events (256 by default); a
client that falls behind sees `overflow` and resubscribes.
