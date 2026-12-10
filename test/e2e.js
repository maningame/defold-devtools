// The protocol against the running example (SPEC.md): state, request events, every command. The engine and a local
// endpoint are started by test/e2e.sh; this script gets the bridge's address.
//
//   node test/e2e.js http://127.0.0.1:<engine service port>/automation-bridge/v2
const base = process.argv[2]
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
ok(first.devtools === '1.0.0', `version ${first.devtools}`)
ok(first.fields.map((f) => f.label).join() === 'Taps,Last response,Scene', `card order ${first.fields.map((f) => f.label)}`)
ok(card(first, 'Scene').value === 'example', `hash card ${card(first, 'Scene').value}`)
ok(card(first, 'Taps').value === '0', 'no taps yet')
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

// release: refs go, an old ref is stale
ok((await command('release')).is_ok, 'release')
ok((await command('expand', { ref: roots.items[0].value.ref })).is_ok === false, 'stale ref')
await waitFor('refs back to zero in the state', async () => (await state()).refs === 0)

// The catalog describes the debugger
const catalog = await get('/application/catalog', { limit: 100 })
const names = catalog.entries.map((e) => `${e.kind}:${e.name}`)
for (const name of ['eval', 'expand', 'roots', 'release', 'http_body', 'reload_modules']) ok(names.includes(`command:${ns}.${name}`), `catalog ${name}`)
ok(names.includes(`state:${ns}.app`) && names.includes(`event:${ns}.http`), 'catalog state and event')

console.log(`e2e: ${checks} checks`)
