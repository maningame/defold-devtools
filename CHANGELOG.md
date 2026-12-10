# Changelog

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
