// The protocol against the running example (SPEC.md): state, request events, every command. The engine and a local
// endpoint are started by test/e2e.sh; this script gets the bridge's address.
//
//   node test/e2e.js http://127.0.0.1:<engine service port>/automation-bridge/v2 <changed counter.luac> <the game's counter.luac>
import fs from 'node:fs'
import http from 'node:http'

const [base, changedModule, gameModule] = process.argv.slice(2)
const ns = 'example'
let checks = 0

const fail = (message) => {
  console.error(`FAIL: ${message}`)
  process.exit(1)
}
const ok = (condition, message) => {
  checks++
  if (!condition) fail(message)
}
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms))

async function get(path, query = {}) {
  const url = new URL(base + path)
  for (const [k, v] of Object.entries(query)) url.searchParams.set(k, String(v))
  const res = await fetch(url)
  const body = await res.json()
  if (!body.ok) fail(`${path}: ${JSON.stringify(body.error)}`)
  return body.data
}

async function command(name, data = {}) {
  const res = await fetch(base + '/commands', {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ name: `${ns}.${name}`, data: JSON.stringify(data), timeout_ms: 5000 }),
  })
  const sent = await res.json()
  if (!sent.ok) fail(`${name}: ${JSON.stringify(sent.error)}`)
  for (let i = 0; i < 100; i++) {
    const st = await get('/commands', { id: sent.data.command_id })
    if (st.state === 'completed') return st.result
    if (st.state !== 'pending' && st.state !== 'running') fail(`${name}: ${st.state} ${JSON.stringify(st.error)}`)
    await sleep(50)
  }
  fail(`${name}: no answer`)
}

async function state() {
  const data = await get('/state', { name: `${ns}.app` })
  return data.states[0]?.value
}

async function waitFor(what, test) {
  for (let i = 0; i < 60; i++) {
    const value = await test()
    if (value) return value
    await sleep(100)
  }
  fail(`timed out: ${what}`)
}

const card = (st, label) => st.fields?.find((f) => f.label === label)

// The state: version, the game's cards in order, memory and refs
const first = await waitFor('the first response in the state', async () => {
  const st = await state()
  return st && card(st, 'Last response')?.value === '200' ? st : null
})
ok(first.devtools === '1.1.0', `version ${first.devtools}`)
ok(first.fields.map((f) => f.label).join() === 'Taps,Last response,Scene', `card order ${first.fields.map((f) => f.label)}`)
ok(card(first, 'Scene').value === 'example', `hash card ${card(first, 'Scene').value}`)
ok(card(first, 'Taps').value === '0', 'no taps yet')
ok(/^http:\/\/127\.0\.0\.1:\d+$/.test(card(first, 'Last response').sub), `no token in the card ${card(first, 'Last response').sub}`)
ok(typeof first.memory_kb === 'number' && first.memory_kb > 0, 'memory')

// Request events: start and response of request 1, the token hidden, the caller found
const cursor = await get('/events/cursor')
const events = (await get('/events', { cursor: cursor.oldest_cursor, timeout_ms: 0, limit: 100 })).events.filter((e) => e.name === `${ns}.http`)
const first_request = events.filter((e) => e.data.id === 1)
ok(first_request.length === 2, `two events of request 1, got ${first_request.length}`)
const done = first_request[1].data
ok(done.method === 'POST', 'method')
ok(done.status === 200, `status ${done.status}`)
ok(!done.url.includes('abc') && done.url.includes('token=<hidden>') && done.url.includes('x=1'), `masked url ${done.url}`)
ok(/example\/example\.script:\d+$/.test(done.source), `source ${done.source}`)
ok(typeof done.duration_ms === 'number' && done.size > 0, 'duration and size')

// Bodies: secrets hidden in JSON both ways, headers kept
const request_body = await command('http_body', { id: 1, part: 'request' })
ok(request_body.is_ok && request_body.text.includes('"token":"<hidden>"') && !request_body.text.includes('secret'), `request body ${request_body.text}`)
ok(request_body.headers['Content-Type'] === 'application/json', 'request headers')
const response_body = await command('http_body', { id: 1, part: 'response' })
ok(response_body.status === 200 && response_body.text.includes('"session_token":"<hidden>"'), `response body ${response_body.text}`)
ok((await command('http_body', { id: 999 })).is_ok === false, 'unknown request')

// eval: an expression, a call into the game, errors
ok((await command('eval', { code: '1 + 2' })).values[0].text === '3', 'expression')
ok((await command('eval', { code: 'counter.tap()' })).values[0].text === '1', 'call into the game through a root')
await waitFor('the tap in the state', async () => card(await state(), 'Taps')?.value === '1')
const syntax = await command('eval', { code: '1 +' })
ok(syntax.is_ok === false && syntax.error.length > 0, 'syntax error')
const runtime = await command('eval', { code: "error('boom')" })
ok(runtime.is_ok === false && runtime.error.includes('boom'), 'runtime error')

// roots and expand
const roots = await command('roots')
ok(roots.items.map((i) => i.key).join() === 'counter,script,package.loaded,_G', `roots ${roots.items.map((i) => i.key)}`)
const counter = await command('expand', { ref: roots.items[0].value.ref })
ok(counter.items.map((i) => i.key).join() === 'label,tap,taps', `counter fields ${counter.items.map((i) => i.key)}`)
const loaded = await command('expand', { ref: roots.items[2].value.ref, limit: 5 })
ok(loaded.items.length === 5 && loaded.total > 5, 'a page of package.loaded')

// reload_modules: functions replaced in the same table, data kept
const reloaded = await command('reload_modules', { modules: ['example.counter', 'no.such_module', '../bad'] })
ok(reloaded.items.length === 2, `items ${JSON.stringify(reloaded.items)}`)
ok(reloaded.items[0].result === 'patched' && reloaded.items[0].fields === 2, `patched ${JSON.stringify(reloaded.items[0])}`)
ok(reloaded.items[1].result === 'not_loaded', 'not loaded')
ok((await command('eval', { code: "require('example.counter').taps" })).values[0].text === '1', 'data kept after reload')
ok((await command('eval', { code: "local c = require('example.counter') c.tap() return c.taps" })).values[0].text === '2',
  'a new function writes the old table')

// A real hot reload: the changed file, the engine's reload, then the modules. The count stays, a tap adds 10
fs.copyFileSync(changedModule, gameModule)
const resource = '/example/counter.luac'
const posted = await fetch(new URL('/post/@resource/reload', base), { method: 'POST', body: Buffer.concat([Buffer.from([10, resource.length]), Buffer.from(resource)]) })
ok(posted.ok, `resource reload ${posted.status}`)
await sleep(500)
const changed = await command('reload_modules', { modules: ['example.counter'] })
ok(changed.items[0].result === 'patched', `changed module ${JSON.stringify(changed.items[0])}`)
ok((await command('eval', { code: 'counter.tap()' })).values[0].text === '12', 'the new code adds 10 to the kept count')
ok((await command('reload_modules', { modules: ['example.counter'] })).items[0].result === 'patched', 'one more reload')
ok((await command('eval', { code: 'counter.tap()' })).values[0].text === '22', 'and the count is still there')

// Big answers: the bridge takes 32 KB. The library's own measure is never less than json.encode of the engine
const measured = await command('eval', { code: `(function()
  local wire, all = require('devtools.wire'), {}
  for i = 0, 255 do all[i + 1] = string.char(i) end
  local value = { list = { 1, 2.5, -1e300, true }, text = table.concat(all):rep(20), map = { ['a/"b'] = 'ж' }, hole = { 1, nil, 3 } }
  return wire.string_size(value.text) == #json.encode(value.text), wire.size(value) >= #json.encode(value)
end)()` })
ok(measured.values.map((v) => v.text).join() === 'true,true', `size of JSON ${JSON.stringify(measured)}`)

async function openAll(code) {
  const ref = (await command('eval', { code })).values[0].ref
  const items = []
  for (let pages = 1; pages <= 100; pages++) {
    const page = await command('expand', { ref, offset: items.length })
    items.push(...page.items)
    if (items.length >= page.total) return { items, pages }
  }
  fail('expand never ends')
}
const texts = await openAll("(function() local t = {} for i = 1, 50 do t[i] = ('a'):rep(4000) end return t end)()")
ok(texts.items.length === 50 && texts.pages > 1, `50 long texts in ${texts.pages} pages`)
const russian = await openAll("(function() local t = {} for i = 1, 100 do t['k' .. i] = ('ж'):rep(140) end return t end)()")
ok(russian.items.length === 100, '100 Russian texts')
const binary = await openAll("(function() local t = {} for i = 1, 5 do t[i] = ('\\0'):rep(4000) end return t end)()")
ok(binary.items.length === 5, 'binary texts')
const too_big = await command('eval', { code: "(function() local s = ('a'):rep(4000) return s, s, s, s, s, s, s, s, s end)()" })
ok(too_big.is_ok === false && too_big.error.includes('32 KB'), 'an answer too big says so')

// Bodies page by page, a download with progress, a form with a password
const bodies = {
  '/russian': JSON.stringify(Array.from({ length: 900 }, (_, i) => ({ id: i, name: `Клинок бури №${i}`, text: `Наносит урон ${i * 7} и замедляет врага 😀` }))),
  '/quotes': JSON.stringify(Array(30000).fill('a')),
  '/progress': 'x'.repeat(300000),
}
const server = http.createServer((req, res) => {
  req.resume()
  const data = Buffer.from(bodies[req.url] ?? '{}')
  res.writeHead(200, { 'Content-Length': data.length })
  if (req.url !== '/progress') return res.end(data)
  for (let i = 0; i < 5; i++) setTimeout(() => (i < 4 ? res.write(data.subarray(i * 60000, (i + 1) * 60000)) : res.end(data.subarray(240000))), i * 50)
})
await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve))
const origin = `http://127.0.0.1:${server.address().port}`
const requestEvents = async (path) => (await get('/events', { cursor: (await get('/events/cursor')).oldest_cursor, timeout_ms: 0, limit: 256 }))
  .events.filter((e) => e.name === `${ns}.http` && e.data.url === origin + path).map((e) => e.data)

async function makeRequest(path, rest = '') {
  const sent = await command('eval', { code: `(function() calls = 0 http.request('${origin}${path}', 'POST', function() calls = calls + 1 end${rest}) end)()` })
  ok(sent.is_ok, `request ${path}: ${sent.error}`)
  return waitFor(`the end of ${path}`, async () => (await requestEvents(path)).find((e) => e.status !== undefined))
}
for (const path of ['/russian', '/quotes']) {
  const { id } = await makeRequest(path)
  let text = ''
  let pages = 0
  for (let offset = 0, total = 1; offset < total; pages++) {
    const page = await command('http_body', { id, offset })
    ok(page.is_ok && page.next_offset > offset, `page of ${path} ${page.error}`)
    text += page.text
    offset = page.next_offset
    total = page.total
  }
  ok(text === bodies[path], `the whole ${path} in ${pages} pages`)
}
await makeRequest('/progress', ', nil, nil, { report_progress = true }')
ok((await requestEvents('/progress')).length === 2, 'a download with progress is two events')
ok(Number((await command('eval', { code: 'calls' })).values[0].text) > 1, 'the game got the progress')
const form = await makeRequest('/form', ", nil, 'email=a%40b.ru&password=hunter2'")
const form_body = await command('http_body', { id: form.id, part: 'request' })
ok(form_body.text === 'email=a%40b.ru&password=<hidden>', `form ${form_body.text}`)
const refused = await command('eval', { code: `http.request('${origin}/none', 'GET')` })
ok(refused.is_ok === false && refused.error.includes('function expected'), `no callback ${refused.error}`)
ok((await requestEvents('/none')).length === 0, 'a refused request is not told of')
server.close()

// An idle game does not fill the ring of events with its state
await sleep(1500)
const idle_from = (await get('/events', { cursor: (await get('/events/cursor')).oldest_cursor, timeout_ms: 0, limit: 256 })).next_cursor
await sleep(8000)
const idle = (await get('/events', { cursor: idle_from, timeout_ms: 0, limit: 256 })).events.filter((e) => e.name === 'state.published')
ok(idle.length <= 1, `states in 8 idle seconds: ${idle.length}`)

// release: refs go, an old ref is stale
ok((await command('release')).is_ok, 'release')
const fresh = (await command('eval', { code: '{ other = 1 }' })).values[0]
ok(fresh.ref > roots.items[0].value.ref, 'a new ref after release')
ok((await command('expand', { ref: roots.items[0].value.ref })).is_ok === false, 'stale ref')
ok((await command('release')).is_ok, 'release again')
await waitFor('refs back to zero in the state', async () => (await state()).refs === 0)

// The catalog describes the debugger
const catalog = await get('/application/catalog', { limit: 100 })
const names = catalog.entries.map((e) => `${e.kind}:${e.name}`)
for (const name of ['eval', 'expand', 'roots', 'release', 'http_body', 'reload_modules']) ok(names.includes(`command:${ns}.${name}`), `catalog ${name}`)
ok(names.includes(`state:${ns}.app`) && names.includes(`event:${ns}.http`), 'catalog state and event')

console.log(`e2e: ${checks} checks`)
