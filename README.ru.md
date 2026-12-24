<p align="center">
  <img alt="Devtools для Defold" src=".github/media/banner.png" width="100%">
</p>

<p align="center">
  <a href="https://github.com/maningame/defold-devtools/releases"><img alt="Release" src="https://img.shields.io/github/v/release/maningame/defold-devtools?style=flat-square&label=release&color=FFD100"></a>
  <img alt="Defold 1.14.1+" src="https://img.shields.io/badge/Defold-1.14.1%2B-111314?style=flat-square">
  <img alt="Android, Windows, Linux" src="https://img.shields.io/badge/platform-Android%20%7C%20Windows%20%7C%20Linux-111314?style=flat-square">
  <img alt="MIT" src="https://img.shields.io/badge/license-MIT-111314?style=flat-square">
</p>

<p align="center"><a href="README.md">English</a> · <b>Русский</b></p>

Сторона игры для живого отладчика поверх [extension-automation-bridge](https://github.com/defold/extension-automation-bridge):
Lua в запущенной игре, её таблицы по полям, HTTP-запросы со скрытыми секретами и подмена перезагруженных Lua-модулей
без перезапуска. Один вызов `init`; в выпуске библиотека ничего не делает.

| | |
|---|---|
| Библиотека | чистый Lua, нативного кода нет |
| Defold | 1.14.1 и новее |
| Платформы | debug-сборки там, где мост отвечает по HTTP: ПК и Android · HTML5 и выпуск: `init` ничего не делает |
| Зависимости | [extension-automation-bridge](https://github.com/defold/extension-automation-bridge) 2.4.1 и новее |

## Подключение

В `game.project` → **Project → Dependencies**, затем **Project → Fetch Libraries**:

```ini
https://github.com/defold/extension-automation-bridge/archive/refs/tags/2.4.1.zip
https://github.com/maningame/defold-devtools/archive/refs/tags/1.1.0.zip
```

Зависимости библиотек Defold сам не подтягивает, поэтому мост подключается тоже.

## Быстрый старт

В `init` скрипта, который живёт всю игру:

```lua
local devtools = require "devtools.devtools"

devtools.init({
  namespace = "my_game",
  state = function() return { { "Уровень", game.level }, { "Сцена", game.scene } } end,
  roots = function() return { game = game } end,
})
```

## Настройка

```ini
[automation_bridge]
application_api = 1
```

Lua-модуль моста есть только в debug-сборке и только с этой настройкой. Без него `devtools.init` возвращает `false`
и игру не трогает.

## API

| Вызов | Что делает |
|---|---|
| `devtools.init(options)` | включает отладчик один раз; `true`, если он включился |
| `devtools.is_active()` | `true` после `init` в сборке с мостом |
| `devtools.VERSION` | `"1.1.0"` |

Настройки `init`:

| Настройка | |
|---|---|
| `namespace` | обязательно, `[a-z][a-z0-9_]*`, до 40 знаков: приставка всего, что регистрирует отладчик |
| `state` | `function`, которая отдаёт карточки игры: список `{ { подпись, значение [, подстрока] }, … }` в вашем порядке или таблицу, тогда по алфавиту ключей. Зовётся примерно раз в секунду |
| `roots` | таблица или `function`, которая её отдаёт, в том же виде: откуда начинает инспектор (`package.loaded` и `_G` добавляются сами) и какие имена консоль знает без `require` |
| `http_skip` | файлы, которые пропускаются, когда ищется, кто сделал запрос, например ваш клиент API: `{ "net/api.lua" }` |
| `secret_headers` | ещё заголовки, значения которых скрываются: `{ "X-Session" }` |
| `secret_fields` | ещё имена, значения которых скрываются в адресах, формах и JSON: `{ "pin", "code" }` |

Что видит клиент отладчика — состояние, события запросов и команды `eval`, `expand`, `roots`, `release`,
`http_body`, `reload_modules`, — описано в [SPEC.md](SPEC.md). Они же есть в `GET /application/catalog` моста.

Что важно знать:

- `init` подменяет `http.request` обёрткой: она записывает запрос и зовёт настоящий. Игра получает ответы как раньше;
  отладчик помнит последние 500 запросов и до 16 МБ их тел.
- Пароли, токены и подписи скрываются по именам полей (список — в SPEC.md). Секрет под другим именем добавьте в
  `secret_fields`. Карточки `state` показываются как есть.
- `http2.request` и другие клиенты, которые не зовут `http.request`, отладчику не видны.
- `eval` выполняет любой Lua, который пришлёт клиент. Мост слушает порт службы движка debug-сборки, поэтому
  debug-сборки держите в доверенной сети.
- Таймер состояния живёт в скрипте, который вызвал `init`: удалите скрипт — состояние перестанет обновляться.
- `reload_modules` оставляет таблицу модуля, её данные и хуки, которые игра поставила в модуль из других файлов; новые
  функции через `M.x` читают и пишут ту же таблицу. Локальные переменные модуля (счётчики, кеши) начинаются заново.
  Поэтому изменённая константа `M.SPEED` до перезапуска остаётся прежней, а `pairs(M)` внутри модуля пуст.

## Тесты

- `test/run.sh` — библиотека на голых Lua 5.1 и LuaJIT с поддельным мостом: 637 проверок.
- `test/e2e.sh` — пример собирается debug-движком под Linux облачным сборщиком Defold, запускается под Xvfb и
  проверяется через HTTP API моста (`test/e2e.js`, 72 проверки по SPEC.md, среди них настоящая горячая перезагрузка). Проверено на Defold 1.14.2.
- `luajit test/bench.lua` — сколько стоят большие таблицы и длинные ответы.

## Лицензия

MIT © Maningame. Сделано в [Maningame](https://github.com/maningame).

<sub>Робот Android на шапке воспроизведён по работе Google, CC BY 3.0.</sub>
