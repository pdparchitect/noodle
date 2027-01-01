import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import test from 'node:test'
import vm from 'node:vm'
import worker from '../src/index.ts'
import * as Get from '../src/get.ts'
import { BLOCKED, SCRIPT, STYLE, handleGet } from '../src/get.ts'

const ORIGIN = 'https://get.usenoodle.app'
const RAW = 'https://raw.githubusercontent.com/'
const REFS = 'https://github.com/a/b.git/info/refs?service=git-upload-pack'
const COMMIT = '9cce260e0f7f82b821bac374242e3fb14e810eb8'
const hash = (text) => `'sha256-${createHash('sha256').update(text).digest('base64')}'`

/** The page for `path`, with GitHub holding `files` and nothing sent anywhere. */
async function get(path, files = {}, { method = 'GET', status = 404 } = {}) {
  const asked = []
  const response = await handleGet(new Request(ORIGIN + path, { method }), async (url) => {
    asked.push(url)
    if (url === REFS) return new Response(files.refs ?? '', { status: files.refs === undefined ? status : 200 })
    assert.ok(url.startsWith(RAW), url)
    const file = files[url.slice(RAW.length)]
    return new Response(file ?? '', { status: file === undefined ? status : 200 })
  })
  return { status: response.status, headers: response.headers, body: await response.text(), asked }
}
/** A noodlet at a/b with a clip of `size` bytes, asked for `path`; GitHub answers ranges as it really does. */
async function clip(path, size, { headers = {}, method = 'GET' } = {}) {
  const data = new Uint8Array(size).fill(7)
  return handleGet(new Request(ORIGIN + path, { headers, method }), async (url, init = {}) => {
    const name = url.slice(RAW.length)
    if (name === 'a/b/HEAD/noodlet.json') return new Response(manifest({ summary: 'Leap.' }))
    if (name !== 'a/b/HEAD/.github/preview.mp4') return new Response('', { status: 404 })
    const type = { 'Content-Type': 'application/octet-stream' }
    const [, from, to] = /^bytes=(\d+)-(\d*)$/.exec(new Headers(init.headers).get('range') ?? '') ?? []
    if (from === undefined) return new Response(init.method === 'HEAD' ? null : data, { headers: { ...type, 'Content-Length': `${size}` } })
    const end = to ? Number(to) : size - 1, part = data.slice(Number(from), end + 1)
    return new Response(part, { status: 206, headers: { ...type, 'Content-Length': `${part.length}`, 'Content-Range': `bytes ${from}-${end}/${size}` } })
  })
}
const manifest = (values) => JSON.stringify({ version: 1, title: 'Mossy Path', runtime: 'html', entry: 'index.html', ...values })

test('shows a noodlet with its picture and the link Applet installs from', async () => {
  const { status, body, headers } = await get('/github/mossy-games/mossy.path', {
    'mossy-games/mossy.path/HEAD/noodlet.json': manifest({ summary: 'A co-op platformer.', color: '#123456' }),
    'mossy-games/mossy.path/HEAD/preview.png': 'png',
  })
  assert.equal(status, 200)
  assert.match(body, /<h1>Mossy Path<\/h1>/)
  assert.ok(body.includes('href="noodlet://install?repo=mossy-games/mossy.path"'))
  assert.ok(body.includes(`<meta property="og:image" content="${RAW}mossy-games/mossy.path/HEAD/preview.png">`))
  assert.ok(body.includes('fill="#123456"'))
  assert.ok(body.includes('name="robots" content="noindex"'))
  const policy = headers.get('content-security-policy')
  assert.ok(policy.includes(`script-src ${hash(SCRIPT)};`) && policy.includes(`style-src ${hash(STYLE)};`) && policy.includes("frame-ancestors 'none'"))
  assert.equal(body.match(/<script>/g).length, 1)
  assert.ok(!/ style=| on[a-z]+=/.test(body), 'nothing inline the policy would stop')
})

test('says what a noodlet is and will ask for, and shows its picture as it is', async () => {
  const shown = async (values) => (await get('/github/a/b', { 'a/b/HEAD/noodlet.json': manifest(values), 'a/b/HEAD/preview.png': 'png' })).body
  const plain = await shown({})
  assert.ok(plain.includes('<small>Will ask for</small><b>Nothing</b>') && !plain.includes('<small>Category</small>'))
  assert.ok(plain.includes(`<img class="shot" src="${RAW}a/b/HEAD/preview.png" alt="">`))
  assert.ok(plain.includes('id="summary">A noodlet by a on GitHub.</p>'), 'a line of ours when it has none')
  const game = await shown({ category: 'games', permissions: ['camera', 'local-network', '<b>'] })
  assert.ok(game.includes('aria-label="Camera"') && game.includes('aria-label="Local Network"') && !game.includes('aria-label="Microphone"') && !game.includes('<b><b>') && game.includes('<small>Category</small><b>Games</b>'))
  assert.ok(!(await shown({ category: '<script>', permissions: 'camera' })).includes('<small>Category</small>'))
})

test('shares the card Applet drew, and shows the picture itself on the page', async () => {
  const { body } = await get('/github/a/b', { 'a/b/HEAD/noodlet.json': manifest(), 'a/b/HEAD/preview.png': 'png', 'a/b/HEAD/.github/card.png': 'png' })
  assert.ok(body.includes(`<meta property="og:image" content="${RAW}a/b/HEAD/.github/card.png">`))
  assert.ok(body.includes(`<img class="shot" src="${RAW}a/b/HEAD/preview.png" alt="">`))
})

test('uses its own picture, else the one Applet published', async () => {
  const pictures = async (...names) => (await get('/github/a/b', Object.fromEntries([['a/b/HEAD/noodlet.json', manifest()], ...names.map((name) => [`a/b/HEAD/${name}`, 'png'])]))).body
  assert.ok((await pictures('preview.png', '.github/preview.png')).includes(`<img class="shot" src="${RAW}a/b/HEAD/preview.png" alt="">`))
  assert.ok((await pictures('.github/preview.png')).includes(`<img class="shot" src="${RAW}a/b/HEAD/.github/preview.png" alt="">`))
  assert.ok(!(await pictures()).includes('preview.png'))
})

test('uses its own icon, else the one Applet published', async () => {
  const icons = async (...names) => (await get('/github/a/b', Object.fromEntries([['a/b/HEAD/noodlet.json', manifest()], ...names.map((name) => [`a/b/HEAD/${name}`, 'png'])]))).body
  assert.ok((await icons('icon.png', '.github/icon.png')).includes(`src="${RAW}a/b/HEAD/icon.png"`))
  assert.ok((await icons('.github/icon.png')).includes(`src="${RAW}a/b/HEAD/.github/icon.png"`))
  assert.ok(!(await icons()).includes('icon.png"'))
})

test('offers Applet first to someone without it, then the noodlet again', async () => {
  const { body } = await get('/github/a/b', { 'a/b/HEAD/noodlet.json': manifest() })
  const popup = body.slice(body.indexOf('<dialog'), body.indexOf('</dialog>'))
  assert.ok(popup.includes('Mossy Path needs Noodle Applet') && popup.includes('Noodle-Applet-arm64.dmg'))
  assert.equal(body.match(/class="button install" href="noodlet:\/\/install\?repo=a\/b"/g).length, 2)
  assert.ok(!(await get('/github/a/none')).body.includes('<dialog'))
})

test('a noodlet with a clip plays it on the page, and its link keeps the large picture', async () => {
  const body = await (await clip('/github/a/b', 50_000)).text()
  assert.ok(body.includes('<meta name="twitter:card" content="summary_large_image">') && !body.includes('twitter:player'))
  assert.match(body, /<video class="shot" src="\/video\/github\/a\/b"[^>]* autoplay muted loop playsinline>/)
  assert.ok(body.includes('property="og:image"'), 'other sites still have a picture')
})

test('a noodlet without a clip keeps its picture', async () => {
  // None, a pointer to a file kept in Git LFS, and one too large to pass on.
  for (const size of [undefined, 132, 5 * 1_048_576 + 1]) {
    const response = size === undefined ? await get('/github/a/b', { 'a/b/HEAD/noodlet.json': manifest() }) : await clip('/github/a/b', size)
    const body = size === undefined ? response.body : await response.text()
    assert.ok(body.includes('<meta name="twitter:card" content="summary_large_image">'), `${size}`)
    assert.ok(!body.includes('twitter:player') && !body.includes('<video'), `${size}`)
    if (size !== undefined) for (const path of ['/player/github/a/b', '/video/github/a/b']) assert.equal((await clip(path, size)).status, 404, `${path} ${size}`)
  }
})

test('the player shows the clip and opens the install page, framed by X alone', async () => {
  const response = await clip('/player/github/a/b', 50_000), body = await response.text()
  assert.equal(response.status, 200)
  assert.match(body, /<video src="\/video\/github\/a\/b"[^>]* autoplay muted loop playsinline>/)
  assert.ok(body.includes(`href="${ORIGIN}/github/a/b" target="_blank" rel="noopener"`))
  assert.ok(!body.includes('<script') && !/ style=| on[a-z]+=/.test(body))
  const policy = response.headers.get('content-security-policy')
  assert.ok(policy.includes(`style-src ${hash(Get.PLAYER_STYLE ?? '')};`) && policy.includes("media-src 'self'"))
  assert.ok(policy.endsWith('frame-ancestors https://x.com https://*.x.com https://twitter.com https://*.twitter.com'))
  const page = await clip('/github/a/b', 50_000)
  assert.ok(page.headers.get('content-security-policy').endsWith("frame-ancestors 'none'"), 'the install page is framed by nobody')
})

test('passes the clip on as a video, whole or in parts', async () => {
  const whole = await clip('/video/github/a/b', 50_000)
  assert.equal(whole.status, 200)
  assert.equal(whole.headers.get('content-type'), 'video/mp4')
  assert.equal(whole.headers.get('accept-ranges'), 'bytes')
  assert.equal((await whole.arrayBuffer()).byteLength, 50_000)
  const part = await clip('/video/github/a/b', 50_000, { headers: { Range: 'bytes=0-1' } })
  assert.equal(part.status, 206)
  assert.equal(part.headers.get('content-range'), 'bytes 0-1/50000')
  assert.equal((await part.arrayBuffer()).byteLength, 2)
  const head = await clip('/video/github/a/b', 50_000, { method: 'HEAD' })
  assert.equal(head.status, 200)
  assert.equal((await head.arrayBuffer()).byteLength, 0)
  assert.equal((await get('/video/github/a/b', { 'a/b/HEAD/.github/preview.mp4': 'x'.repeat(50_000) })).status, 404, 'only a noodlet has one')
})

/** What GitHub has of a noodlet at a/b that says it runs on the web. */
const web = (values = {}, files = {}) => ({
  'a/b/HEAD/noodlet.json': manifest({ web: true, ...values }), 'a/b/HEAD/index.html': '<!DOCTYPE html>\n<html lang="en"><p>Hop', 'a/b/HEAD/art/moss 1.svg': '<svg/>', ...files,
})
async function play(path, files, dest = 'iframe', headers = {}) {
  return handleGet(new Request(ORIGIN + path, { headers: { ...(dest && { 'Sec-Fetch-Dest': dest }), ...headers } }), async (url) => {
    const file = files[decodeURIComponent(url.slice(RAW.length))]
    return new Response(file ?? '', { status: file === undefined ? 404 : 200 })
  })
}

test('offers to play a noodlet that says it runs on the web, and only that', async () => {
  const button = /<button class="button play" type="button" data-play="([^"]+)" data-width="(\d+)" data-height="(\d+)"[^>]*>([^<]+)</
  const shown = async (values, files) => button.exec((await get('/github/a/b', web(values, files))).body)?.slice(1)
  assert.deepEqual(await shown({ category: 'games', window: { width: 480, height: 720 } }), ['/play/github/a/b/-/index.html', '480', '720', 'Play'])
  assert.deepEqual(await shown({ entry: 'app/main page.html' }), ['/play/github/a/b/-/app/main%20page.html', '900', '640', 'Try It'])
  assert.deepEqual(await shown({ window: { width: '1"', height: 1e9 } }), ['/play/github/a/b/-/index.html', '900', '4096', 'Try It'])
  for (const not of [{ web: false }, { web: 'true' }, { permissions: ['camera'] }, { permissions: 'camera' }, { entry: '../index.html' }, { entry: 'a.js' }, { runtime: 'other' }]) {
    assert.equal(await shown(not), undefined, JSON.stringify(not))
    assert.equal((await play('/play/github/a/b/-/index.html', web(not))).status, 404, JSON.stringify(not))
  }
  assert.ok((await get('/github/a/b', web())).headers.get('content-security-policy').includes("frame-src 'self'"))
})

test('gives a noodlet that plays in the page the window to itself, with Install at hand', async () => {
  const { body } = await get('/github/a/b', web({}, { 'a/b/HEAD/preview.png': 'png' }))
  const theatre = body.slice(body.indexOf('<section id="theatre"'), body.indexOf('</section>'))
  assert.ok(body.indexOf('</main>') < body.indexOf('<section id="theatre"') && theatre.includes('class="button play"') && theatre.includes('href="noodlet://install?repo=a/b"'))
  assert.equal(body.match(/class="shot"/g).length, 1)
  assert.ok(!/ style=| on[a-z]+=/.test(body), 'nothing inline the policy would stop')
  assert.ok(!(await get('/github/a/b', { 'a/b/HEAD/noodlet.json': manifest() })).body.includes('<section'))
})

test('shows a phone the picture of a noodlet that plays in the page, and no way to play it', () => {
  for (const shot of [{ async play() { this.played = true } }, {}, null]) {
    const added = [], classes = [], theatre = { classList: { contains: () => false }, removed: false, remove() { this.removed = true }, querySelector: (it) => it === '.shot' ? shot : assert.fail(it) }
    const parts = { theatre, summary: {}, more: { addEventListener() {} }, send: { addEventListener() {} } }
    const document = {
      getElementById: (id) => parts[id] ?? assert.fail(id), querySelector: (it) => it === 'main' ? { append: (it) => added.push(it) } : assert.fail(it),
      documentElement: { classList: { add: (it) => classes.push(it) } },
    }
    new Function('document', 'navigator', 'matchMedia', 'addEventListener', Get.SCRIPT)(document, { share() {} }, () => ({ matches: true }), () => {})
    assert.ok(theatre.removed)
    assert.deepEqual(added, shot ? [shot] : [])
    assert.deepEqual(classes, ['phone'])
    if (shot?.play) assert.ok(shot.played)
  }
})

test('leaves a phone the way to play a noodlet that says it works by touch', async () => {
  const theatre = async (values) => /<section id="theatre"[^>]*>/.exec((await get('/github/a/b', web(values))).body)[0]
  assert.ok((await theatre({ touch: true })).includes(' class="touch"'))
  for (const not of [{}, { touch: false }, { touch: 'yes' }]) assert.ok(!(await theatre(not)).includes('class='), JSON.stringify(not))
  assert.ok(Get.SCRIPT.includes("theatre && phone && !theatre.classList.contains('touch')"))
})

test('listens for touches around the frame, without which an iPhone gives the noodlet none', () => {
  assert.ok(Get.SCRIPT.includes("screen.addEventListener('touchstart', () => {}, { passive: false })"))
})

test('keeps a double tap from zooming the page, and leaves pinching to zoom', async () => {
  assert.ok(Get.STYLE.includes('html{touch-action:manipulation}'))
  assert.ok(!/user-scalable|maximum-scale/.test((await get('/github/a/b', web())).body))
})

test('makes the second of two quick taps a click where a noodlet wants no zoom, and nothing else', () => {
  const heard = {}, sent = []
  class Element {
    constructor(touchAction, field = false) { Object.assign(this, { touchAction, field, parentElement: null }) }
    closest() { return this.field ? this : null }
    dispatchEvent(event) { sent.push(event) }
  }
  class MouseEvent { constructor(type, values) { Object.assign(this, { type, ...values }) } }
  const inside = { Element, MouseEvent, fetch: () => {}, getComputedStyle: (part) => part, addEventListener: (type, listener) => { heard[type] = listener }, navigator: {}, document: {}, location: { href: ORIGIN } }
  vm.runInNewContext(Get.STAND_IN, Object.assign(inside, { window: inside, self: inside, globalThis: inside }))
  const tap = (target, timeStamp, { x = 50, to = x, prevented = '' } = {}) => {
    let stopped = false
    sent.length = 0
    const touch = (type, clientX, time) => ({ target, timeStamp: time, cancelable: true, defaultPrevented: prevented === type, touches: type === 'touchstart' ? [{}] : [], changedTouches: [{ clientX, clientY: 60 }], preventDefault: () => { stopped = true } })
    heard.touchstart(touch('touchstart', x, timeStamp))
    heard.touchend(touch('touchend', to, timeStamp + 50))
    return [stopped, ...sent.map((event) => `${event.type} ${event.clientX},${event.clientY}`)]
  }
  const game = new Element('none'), page = new Element('auto'), part = new Element('auto')
  part.parentElement = game
  const click = [true, 'mousedown 50,60', 'mouseup 50,60', 'click 50,60'], left = [false]
  assert.deepEqual(tap(game, 1000), left)
  assert.deepEqual(tap(game, 1200), click)
  assert.deepEqual(tap(part, 1400), click)
  assert.deepEqual(tap(game, 1600, { x: 200 }), left, 'one somewhere else')
  assert.deepEqual(tap(game, 1800, { x: 200, to: 300 }), [true], 'a swipe')
  assert.deepEqual(tap(game, 2000), left, 'the tap after a swipe')
  assert.deepEqual(tap(game, 2200, { prevented: 'touchstart' }), left, 'one the noodlet handled')
  assert.deepEqual(tap(game, 2400, { prevented: 'touchend' }), [true], 'one the noodlet wants no click for')
  assert.deepEqual(tap(game, 3000), left, 'a slow one')
  assert.deepEqual(tap(page, 3200), left, 'where zooming is wanted')
  assert.deepEqual(tap(new Element('none', true), 3400), left, 'a text field')
})

test('keeps storage for a noodlet as a browser and Applet do', async () => {
  const inside = { fetch: () => {}, addEventListener: () => {}, Blob }
  for (const name of ['localStorage', 'sessionStorage']) Object.defineProperty(inside, name, { get() { throw new Error('no origin') }, configurable: true })
  vm.runInNewContext(Get.STAND_IN, Object.assign(inside, { window: inside }))
  const { localStorage: kept, sessionStorage: other, noodle } = inside
  kept.setItem('slot 1', 'level 3')
  kept.best = 9001
  assert.deepEqual([...Object.keys(kept)], ['slot 1', 'best'])
  assert.deepEqual({ ...kept }, { 'slot 1': 'level 3', best: '9001' })
  assert.deepEqual(['best' in kept, 'getItem' in kept, 'none' in kept], [true, true, false])
  assert.deepEqual([kept.hasOwnProperty('best'), kept.hasOwnProperty('getItem')], [true, false])
  assert.deepEqual([kept.length, kept.key(1), kept.getItem('best'), kept.none], [2, 'best', '9001', undefined])
  delete kept.best
  assert.deepEqual([...Object.keys(kept)], ['slot 1'])
  kept.clear()
  assert.deepEqual([Object.keys(kept).length, kept.length, Object.keys(other).length], [0, 0, 0])
  await noodle.storage.set('draft', undefined)
  assert.equal(await noodle.storage.get('draft'), null)
  await noodle.storage.set('draft', { at: 1 })
  assert.equal((await noodle.storage.get('draft')).at, 1)
  // The person's own store is apart from the shared one.
  assert.ok(noodle.features.includes('personal'))
  assert.equal(await noodle.personal.storage.get('draft'), null)
  await noodle.personal.storage.set('draft', 2)
  await noodle.personal.data.write('save.txt', 'mine')
  assert.deepEqual([(await noodle.storage.get('draft')).at, await noodle.personal.storage.get('draft')], [1, 2])
  assert.deepEqual([(await noodle.data.list()).length, (await noodle.personal.data.list()).length], [0, 1])
  assert.equal(await (await noodle.personal.data.read('save.txt')).text(), 'mine')
})

test('lets a noodlet that plays in the page read game controllers', () => {
  // Without the stars WebKit throws from getGamepads() in the sandboxed frame, and a game that asks each frame stays black.
  assert.ok(Get.SCRIPT.includes("frame.allow = 'autoplay *; gamepad *'"))
})

test('plays a noodlet closed off from everything but its own files', async () => {
  const page = await play('/play/github/a/b/-/index.html', web())
  assert.equal(page.status, 200)
  assert.equal(page.headers.get('content-type'), 'text/html; charset=utf-8')
  assert.equal(await page.text(), `<!DOCTYPE html><script>${Get.STAND_IN}</script>\n<html lang="en"><p>Hop`)
  const rules = Object.fromEntries(page.headers.get('content-security-policy').split('; ').map((rule) => [rule.split(' ')[0], rule.split(' ').slice(1)]))
  const own = `${ORIGIN}/play/github/a/b/-/`
  assert.deepEqual(rules.sandbox, ['allow-scripts', 'allow-pointer-lock'])
  assert.deepEqual(rules['default-src'], ["'none'"])
  assert.deepEqual(rules['connect-src'], [own, 'data:', 'blob:'])
  assert.deepEqual(rules['form-action'], ["'none'"])
  assert.deepEqual(rules['frame-ancestors'], [ORIGIN])
  for (const [name, sources] of Object.entries(rules)) if (name !== 'frame-ancestors') assert.ok(!sources.some((source) => /^https?:/.test(source) && source !== own), name)
  assert.match(page.headers.get('permissions-policy'), /camera=\(\)/)

  const art = await play('/play/github/a/b/-/art/moss%201.svg', web(), 'image')
  assert.equal(art.headers.get('content-type'), 'image/svg+xml')
  assert.equal(art.headers.get('access-control-allow-origin'), '*')
  assert.ok(art.headers.get('content-security-policy').startsWith('sandbox'))
  assert.equal(await art.text(), '<svg/>')
})

/** The addresses the page plays from, and the policy it goes with. */
async function played(files) {
  const { body, headers, asked } = await get('/github/a/b', files)
  const [, entry, assets] = /data-play="([^"]+)"[^>]* data-assets="([^"]*)"/.exec(body)
  return { entry, assets: JSON.parse(assets.replace(/&#(\d+);/g, (_, code) => String.fromCharCode(code))), policy: headers.get('content-security-policy'), asked }
}
const refs = `001e# service=git-upload-pack\n000001ab${COMMIT} HEAD\0multi_ack agent=git/github\n003d${'1'.repeat(40)} refs/heads/a\n0000`

test('lists the files a noodlet cannot start without, and none outside it', async () => {
  const base = `${ORIGIN}/play/github/a/b/-/`
  const { assets, policy } = await played(web({ assets: ['data/pak 0.pak', 'b.wasm', 'b.wasm', '../x', '.env', '/etc', 7, 'a"<.js'] }))
  assert.deepEqual(assets, [`${base}data/pak%200.pak`, `${base}b.wasm`, `${base}a%22%3C.js`])
  assert.ok(policy.includes("connect-src 'self'"))
  for (const none of [undefined, 'b.wasm', null, {}]) assert.deepEqual((await played(web({ assets: none }))).assets, [], JSON.stringify(none))
})

test('plays the commit a repo is at, whose files are kept for good', async () => {
  const { entry, assets } = await played(web({ assets: ['b.wasm'] }, { refs }))
  assert.equal(entry, `/play/${COMMIT}/github/a/b/-/index.html`)
  assert.deepEqual(assets, [`${ORIGIN}/play/${COMMIT}/github/a/b/-/b.wasm`])
  // GitHub not saying which, it plays what is there now.
  assert.equal((await played(web({}, { refs: 'moved' }))).entry, '/play/github/a/b/-/index.html')
  assert.ok(!(await get('/github/a/b', { 'a/b/HEAD/noodlet.json': manifest(), refs })).asked.includes(REFS), 'nothing to play')

  const fixed = Object.fromEntries(Object.entries(web({}, { 'a/b/HEAD/b.pak': 'pak' })).map(([name, file]) => [name.replace('HEAD', COMMIT), file]))
  const pak = await play(`/play/${COMMIT}/github/a/b/-/b.pak`, fixed, 'empty')
  assert.equal(await pak.text(), 'pak')
  assert.equal(pak.headers.get('cache-control'), 'public, max-age=31536000, immutable')
  assert.equal((await play('/play/github/a/b/-/b.pak', web({}, { 'a/b/HEAD/b.pak': 'pak' }), 'empty')).headers.get('cache-control'), 'public, max-age=300')
  assert.equal((await play(`/play/${COMMIT}/github/a/b/-/none.pak`, fixed, 'empty')).headers.get('cache-control'), 'no-store')
  // What is put in the page may change with the Worker.
  const page = await play(`/play/${COMMIT}/github/a/b/-/index.html`, fixed)
  assert.equal(page.headers.get('cache-control'), 'public, max-age=300')
  assert.ok(page.headers.get('content-security-policy').includes(`connect-src ${ORIGIN}/play/${COMMIT}/github/a/b/-/ `))
  assert.equal((await play('/play/abc123/github/a/b/-/b.pak', fixed, 'empty')).status, 404)
})

test('has Cloudflare keep every kind of file, a commit\u2019s for good', async () => {
  for (const [version, seconds] of [['', 300], [`/${COMMIT}`, 31_536_000]]) {
    const asked = []
    await handleGet(new Request(`${ORIGIN}/play${version}/github/a/b/-/b.pak`), async (url, init) => {
      asked.push(init.cf)
      return new Response(url.endsWith('.json') ? manifest({ web: true }) : 'pak')
    })
    assert.equal(asked.length, 2)
    for (const cf of asked) assert.deepEqual(cf, { cacheEverything: true, cacheTtlByStatus: { '200-299': seconds, '404': 60 } })
  }
})

test('says the size of a file only when that is what arrives', async () => {
  const size = async (headers) => (await handleGet(new Request(`${ORIGIN}/play/github/a/b/-/b.pak`), async (url) =>
    url.endsWith('.json') ? new Response(manifest({ web: true })) : new Response('pak', { headers }))).headers.get('content-length')
  assert.equal(await size({ 'Content-Length': '3' }), '3')
  assert.equal(await size({ 'Content-Length': '2', 'Content-Encoding': 'gzip' }), null)
})

/** The page's script with a noodlet to play, whose downloads `answer` gives. */
function theatre(assets, answer) {
  const made = () => {
    const heard = {}
    return { heard, hidden: false, dataset: {}, style: { setProperty() {} }, classList: { toggle() {}, add() {} }, addEventListener: (name, then) => { heard[name] = then },
             querySelectorAll: () => [], scrollIntoView() {}, focus() {}, children: [], append(it) { this.children.push(it) } }
  }
  const parts = {}, at = (id) => parts[id] ??= made(), heard = {}
  const play = made(), frame = { ...made(), contentWindow: { sent: [], postMessage(...it) { this.sent.push(it) } } }
  play.dataset = { play: '/play/x/-/index.html', width: '900', height: '640', assets: JSON.stringify(assets) }
  at('theatre').querySelector = (it) => it === '.play' ? play : null
  at('popup').querySelectorAll = () => [made(), made(), made()]
  const document = { title: 'Mossy Path', fullscreenEnabled: true, getElementById: at, querySelector: () => at('main'), querySelectorAll: () => [], createElement: () => frame }
  new Function('document', 'navigator', 'matchMedia', 'addEventListener', 'ResizeObserver', 'scrollY', 'fetch', Get.SCRIPT)(
    document, {}, () => ({ matches: false }), (name, then) => { heard[name] = then }, class { observe() {} }, 0, answer)
  return { at, play, frame, heard, settle: () => new Promise((done) => setTimeout(done, 10)) }
}

test('has the files a noodlet lists before it starts, and gives them to it alone', async () => {
  const waiting = []
  const { at, play, frame, heard, settle } = theatre(['/a.pak', '/gone.pak'], (url) => new Promise((done) => waiting.push([url, done])))
  play.heard.click()
  assert.ok(play.hidden && !at('loading').hidden && at('again').hidden)
  assert.deepEqual(waiting.map(([url]) => url), ['/a.pak', '/gone.pak'])
  assert.deepEqual(at('screen').children, [], 'not started')
  waiting[1][1](new Response('', { status: 404 }))
  waiting[0][1](new Response('pak', { headers: { 'Content-Length': '3', 'Content-Type': 'application/octet-stream' } }))
  await settle()
  assert.equal(at('bar').value, 1)
  assert.deepEqual(at('screen').children, [frame])
  assert.ok(!at('loading').hidden && !frame.className, 'unseen until it has loaded')
  frame.heard.load()
  assert.ok(at('loading').hidden && frame.className === 'on' && !at('full').hidden)

  const stranger = { postMessage: () => assert.fail('given to a stranger') }
  heard.message({ source: stranger, data: 'noodlet-assets' })
  heard.message({ source: frame.contentWindow, data: 'other' })
  assert.equal(frame.contentWindow.sent.length, 0)
  heard.message({ source: frame.contentWindow, data: 'noodlet-assets' })
  const files = frame.contentWindow.sent[0][0].assets
  assert.deepEqual([...files.keys()], ['/a.pak'])
  assert.equal(await files.get('/a.pak').text(), 'pak')
})

test('offers to try again when a file does not arrive, and asks only for what is missing', async () => {
  const asked = []
  let up = false
  const { at, play, frame, settle } = theatre(['/a.pak', '/b.pak'], async (url) => {
    asked.push(url)
    return new Response(url, { status: up || url === '/a.pak' ? 200 : 503 })
  })
  play.heard.click()
  await settle()
  assert.ok(!at('again').hidden && at('bar').hidden)
  assert.deepEqual(at('screen').children, [])
  up = true
  at('again').heard.click()
  await settle()
  assert.deepEqual(at('screen').children, [frame])
  assert.ok(at('again').hidden)
})

test('starts a noodlet that lists nothing at once', async () => {
  const { at, play, frame, settle } = theatre([], () => assert.fail('asked for a file'))
  play.heard.click()
  await settle()
  assert.deepEqual(at('screen').children, [frame])
  assert.equal(at('bar').value, undefined, 'no share of it is known')
})

test('hands a noodlet its listed files when it fetches them', async () => {
  const listed = web({ assets: ['b.pak'] })
  const text = await (await play('/play/github/a/b/-/index.html', listed)).text(), pak = `${ORIGIN}/play/github/a/b/-/b.pak`
  assert.ok(text.startsWith(`<!DOCTYPE html><script>${Get.HANDED}(["${pak}"])</script><script>${Get.STAND_IN}</script>`))
  const heard = [], sent = [], real = [], window = {}
  const fetch = async (url) => { real.push(String(url)); return new Response('real') }
  const parent = { postMessage: (it) => sent.push(it) }
  class XHR { open() {} send() {} abort() {} }
  new Function('window', 'parent', 'document', 'fetch', 'addEventListener', 'removeEventListener', 'XMLHttpRequest', `${Get.HANDED}(["${pak}"])`)(
    window, parent, { baseURI: `${ORIGIN}/play/github/a/b/-/index.html` }, fetch, (_, then) => heard.push(then), () => {}, XHR)
  assert.deepEqual(sent, ['noodlet-assets'])
  const early = window.fetch('b.pak?v=1')
  heard[0]({ source: {}, data: { assets: new Map([[pak, new Blob(['forged'])]]) }, stopImmediatePropagation() {} })
  heard[0]({ source: parent, data: { assets: new Map([[pak, new Blob(['pak'], { type: 'application/wasm' })]]) }, stopImmediatePropagation() {} })
  const response = await early
  assert.equal(await response.text(), 'pak')
  assert.equal(response.headers.get('content-type'), 'application/wasm')
  assert.equal(response.url, pak)
  assert.deepEqual(real, [])
  await window.fetch('other.json')
  await window.fetch('b.pak', { headers: { Range: 'bytes=0-1' } })
  assert.deepEqual(real, ['other.json', 'b.pak'])
})

test('is no place to host a page', async () => {
  const files = web({}, { 'a/b/HEAD/.env': 'KEY', 'a/b/HEAD/other.HTM': '<p>x' })
  for (const [path, dest] of [['index.html', 'document'], ['other.HTM', 'document'], ['art/moss%201.svg', 'document'], ['index.html', null], ['other.HTM', null]]) {
    const direct = await play(`/play/github/a/b/-/${path}`, files, dest)
    assert.equal(direct.status, 302, `${path} ${dest}`)
    assert.equal(direct.headers.get('location'), `${ORIGIN}/github/a/b`)
    assert.equal(direct.headers.get('cache-control'), 'no-store')
  }
  for (const path of ['.env', 'art/.hidden/a.js', 'a%2Fb.js', 'a%5Cb.js', 'none.js', 'a//b.js', '%E0%A4%A']) {
    assert.equal((await play(`/play/github/a/b/-/${path}`, files)).status, 404, path)
  }
  assert.match((await play('/play/github/a/b/-/index.html', files)).headers.get('vary'), /Sec-Fetch-Dest/)
  BLOCKED.add('a/b')
  try { assert.equal((await play('/play/github/a/b/-/index.html', files)).status, 404) } finally { BLOCKED.clear() }
})

test('finds a noodlet in a folder, whatever its name', async () => {
  const { status, body } = await get('/github/a/b/games/Path%20%26%20One/', { 'a/b/HEAD/games/Path%20%26%20One/noodlet.json': manifest() })
  assert.equal(status, 200)
  assert.ok(body.includes('noodlet://install?repo=a/b&#38;folder=games%2FPath%20%26%20One'))
  assert.ok(body.includes('https://github.com/a/b/tree/HEAD/games/Path%20%26%20One'))
  assert.ok(body.includes(`content="${ORIGIN}/github/a/b/games/Path%20%26%20One"`))
  assert.ok(body.includes('social-card-applet.jpg'), 'a picture of ours when it has none')
})

test('never lets a manifest write the page', async () => {
  const bad = `"><script>alert(1)</script><img src=x onerror='x'>`
  const { body } = await get('/github/a/b', { 'a/b/HEAD/noodlet.json': manifest({ title: bad, summary: bad + '\u202e', color: 'red" onload="x' }) })
  assert.equal(body.match(/<script>/g).length, 1)
  assert.ok(!body.includes('<img src=x') && !body.includes('onload=') && !body.includes('\u202e'))
})

test('says there is no noodlet, asking GitHub nothing for an address that is not one', async () => {
  for (const path of ['/a/b', '/gitlab/a/b', '/github', '/github/a', '/github/-a/b', '/github/a/..%2f', '/github/a/b%3Fx', '/github/a/b//c',
    '/github/a/b/%2e%2e%2fc', '/github/a/b/c%5Cd', '/github/a/b/%E0%A4%A']) {
    const { status, asked } = await get(path)
    assert.equal(status, 404, path)
    assert.deepEqual(asked, [], path)
  }
  assert.equal((await get('/github/a/b')).status, 404)
  for (const wrong of ['not json', 'null', '[]', '{"title":" "}', '{"title":7}', ' '.repeat(65_537)]) {
    assert.equal((await get('/github/a/b', { 'a/b/HEAD/noodlet.json': wrong })).status, 404, wrong.slice(0, 20))
  }
  assert.equal((await get('/github/a/b', {}, { method: 'POST' })).status, 404)
})

test('a GitHub that cannot answer is not a missing noodlet, and is not kept', async () => {
  const { status, headers } = await get('/github/a/b', {}, { status: 429 })
  assert.equal(status, 503)
  assert.equal(headers.get('cache-control'), 'no-store')
})

test('shows nothing of a blocked owner or repo', async () => {
  const files = { 'Bad/one/HEAD/noodlet.json': manifest(), 'a/Bad/HEAD/noodlet.json': manifest(), 'a/fine/HEAD/noodlet.json': manifest() }
  BLOCKED.add('bad').add('a/bad')
  try {
    assert.equal((await get('/github/Bad/one', files)).status, 404)
    assert.equal((await get('/github/a/Bad', files)).status, 404)
    assert.equal((await get('/player/github/a/Bad', files)).status, 404)
    assert.equal((await get('/video/github/a/Bad', files)).status, 404)
    assert.equal((await get('/github/a/fine', files)).status, 200)
  } finally { BLOCKED.clear() }
})

test('answers on its own address only, with the button and the way to Applet', async () => {
  for (const [name, label] of [['button', 'Install in Noodle Applet'], ['button-play', 'Play in Browser'], ['button-try', 'Try in Browser']]) {
    const button = await worker.fetch(new Request(`${ORIGIN}/${name}.svg`))
    assert.equal(button.headers.get('content-type'), 'image/svg+xml')
    const drawn = await button.text()
    assert.ok(drawn.includes(`>${label}</text>`) && drawn.includes('fill="#0a7cff"'), drawn)
  }
  const home = await worker.fetch(new Request(`${ORIGIN}/`))
  assert.equal(home.status, 302)
  assert.equal(home.headers.get('location'), 'https://usenoodle.app/applet/')
  assert.equal((await worker.fetch(new Request('https://embed.usenoodle.app/button.svg'))).status, 404)
  assert.equal((await worker.fetch(new Request(`${ORIGIN}/youtube?v=dQw4w9WgXcQ`))).status, 404)
})
