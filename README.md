<p align="center">
  <img alt="Devtools for Defold" src=".github/media/banner.png" width="100%">
</p>

<p align="center">
  <a href="https://github.com/maningame/defold-devtools/releases"><img alt="Release" src="https://img.shields.io/github/v/release/maningame/defold-devtools?style=flat-square&label=release&color=FFD100"></a>
  <img alt="Defold 1.14.1+" src="https://img.shields.io/badge/Defold-1.14.1%2B-111314?style=flat-square">
  <img alt="Android, Windows, Linux" src="https://img.shields.io/badge/platform-Android%20%7C%20Windows%20%7C%20Linux-111314?style=flat-square">
  <img alt="MIT" src="https://img.shields.io/badge/license-MIT-111314?style=flat-square">
</p>

<p align="center"><b>English</b> · <a href="README.ru.md">Русский</a></p>

The game's side of a live debugger, on top of [extension-automation-bridge](https://github.com/defold/extension-automation-bridge):
run Lua in the running game, open its tables field by field, watch its HTTP requests with secrets hidden, and swap
reloaded Lua modules without a restart. One `init` call; in release builds it does nothing.

| | |
|---|---|
| Library | plain Lua, no native code |
| Defold | 1.14.1 and newer |
| Platforms | debug builds wherever the bridge serves HTTP: desktop and Android · HTML5 and release builds: `init` does nothing |
| Requires | [extension-automation-bridge](https://github.com/defold/extension-automation-bridge) 2.4.1 or newer |

## Install

Add to `game.project` → **Project → Dependencies**, then **Project → Fetch Libraries**:

```ini
https://github.com/defold/extension-automation-bridge/archive/refs/tags/2.4.1.zip
https://github.com/maningame/defold-devtools/archive/refs/tags/1.1.0.zip
```

Defold does not fetch a library's own dependencies, so the bridge goes in too.

## Quick start

In the `init` of a script that lives as long as the game:

```lua
local devtools = require "devtools.devtools"

devtools.init({
  namespace = "my_game",
  state = function() return { { "Level", game.level }, { "Scene", game.scene } } end,
  roots = function() return { game = game } end,
})
```

## Setup

```ini
[automation_bridge]
application_api = 1
```

The bridge's Lua module exists only in debug builds and only with this setting. Without it `devtools.init` returns
`false` and leaves the game alone.

## API

| Call | What it does |
|---|---|
| `devtools.init(options)` | starts the debugger once; `true` when it is on |
| `devtools.is_active()` | `true` after `init` in a build with the bridge |
| `devtools.VERSION` | `"1.1.0"` |

Options of `init`:

| Option | |
|---|---|
| `namespace` | required, `[a-z][a-z0-9_]*`, up to 40 characters: the prefix of everything the debugger registers |
| `state` | `function` returning the game's cards: a list `{ { label, value [, sub] }, … }` in your order, or a map sorted by key. Called about once a second |
| `roots` | a table or a `function` returning one, in the same form: where the inspector starts (`package.loaded` and `_G` are added), and names the console knows without a `require` |
| `http_skip` | files passed over when looking for who made a request, e.g. your API client: `{ "net/api.lua" }` |
| `secret_headers` | more request headers whose values are hidden: `{ "X-Session" }` |
| `secret_fields` | more names whose values are hidden in addresses, forms and JSON: `{ "pin", "code" }` |

What a debugger client sees — the state, the request events and the commands `eval`, `expand`, `roots`, `release`,
`http_body`, `reload_modules` — is in [SPEC.md](SPEC.md). They are listed in the bridge's
`GET /application/catalog` too.

Things to know:

- `init` replaces `http.request` with a wrapper that writes the request down and calls the engine's own. The game
  gets its responses as before; the debugger keeps the latest 500 requests and up to 16 MB of their bodies.
- Passwords, tokens and signatures are hidden by the names of their fields (the list is in SPEC.md). A secret under
  another name goes into `secret_fields`. The cards of `state` are shown as they are.
- `http2.request` and other clients that do not go through `http.request` are not seen.
- `eval` runs any Lua the client sends. The bridge listens on the engine service port of a debug build, so keep
  debug builds to trusted networks.
- The state timer lives in the script that called `init`: delete that script and the state stops.
- `reload_modules` keeps a module's table, its data and the hooks the game put into it from other files; the new
  functions read and write that same table through `M.x`. The module's locals (counters, caches) start anew. So a
  changed constant `M.SPEED` keeps its old value until a restart, and `pairs(M)` inside the module finds nothing.

## Tests

- `test/run.sh` — the library on plain Lua 5.1 and LuaJIT with a fake bridge: 637 checks.
- `test/e2e.sh` — the example built as a debug Linux engine by the Defold build server, run under Xvfb and driven
  over the bridge's HTTP API (`test/e2e.js`, 72 checks against SPEC.md, a real hot reload among them). Checked on Defold 1.14.2.
- `luajit test/bench.lua` — what big tables and long answers cost.

## License

MIT © Maningame. Made by [Maningame](https://github.com/maningame).

<sub>Android robot in the banner is reproduced from work created and shared by Google, CC BY 3.0.</sub>
