# Changelog

## 1.1.0 — 2026-12-24

Compatible with clients of 1.0.0; new in the protocol are `next_offset` and `is_dropped` of `http_body`.

- Secrets: forms (`email=…&password=…`) were kept in the open, now their fields are hidden as those of JSON are. In JSON
  numbers, arrays, objects, values with a quote inside, JSON inside strings and values cut by the limit are hidden too.
  `secret_fields` of `init` — the game's own names. The example no longer shows an address with a token in its card.
- `expand` and `http_body` measure their answers: long strings and bodies full of quotes used to fail with the bridge's
  32 KB error. Any other answer that is too large says so.
- `http_body` cuts pages at whole letters and tells `next_offset` in bytes.
- Refs are never used twice: an old one used to open another table after `release`, at the limit of refs and in the
  game's next run.
- `report_progress`: one event of the start and one of the end. Each piece of a download used to make an event, and one
  long download pushed all other requests out of the bridge's ring.
- The state is no longer published every second for the sake of Lua memory alone.
- Bodies of requests take at most 16 MB together, it could be 156 MB.
- `http.request` without a callback gives the engine's error, as it does without the debugger.
- `init` that the bridge refuses leaves nothing half on: it prints why, returns `false` and may be called again.
- Big tables open several times faster: 50 000 string keys in 26 ms instead of 249 (LuaJIT, `test/bench.lua`).

## 1.0.0 — 2026-12-10

First release.

- `devtools.init(options)` — one call from a long-lived script: `namespace`, the game's `state` cards, inspector
  `roots`, `http_skip`, `secret_headers`. Without the automation bridge (release builds, HTML5) it does nothing.
- Commands over extension-automation-bridge: `eval`, `expand`, `roots`, `release`, `http_body`, `reload_modules`;
  state `<ns>.app` with the game's cards, Lua memory and refs; event `<ns>.http` for every `http.request`. The
  protocol is in SPEC.md, and the bridge's catalog describes each entry.
- `reload_modules` keeps the module's data and the game's hooks: the new functions' `M.x` reads and writes the old
  table.
- Secrets hidden in what the debugger keeps: login headers, token-like query parameters and JSON fields.
- Tests: plain Lua 5.1 and LuaJIT with a fake bridge; the example on a real debug engine under Xvfb.
