// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

// get.usenoodle.app: the page a noodlet's Install button in a GitHub README opens, since GitHub drops links with
// custom schemes. GET or HEAD:
//
//   /github/OWNER/REPO[/FOLDER]  the noodlet at the top of a public GitHub repo, or in one of its folders
//   /player/github/OWNER/REPO[/FOLDER]  its clip with an Install button, for X to frame inside a post; no page names it now
//   /video/github/OWNER/REPO[/FOLDER]   the clip: GitHub serves it as a download, which not every browser plays
//   /play[/COMMIT]/github/OWNER/REPO[/FOLDER]/-/FILE  a file of a noodlet that says it runs on the web, for the page to play it
//   /button.svg                  the button's picture; /button-play.svg and /button-try.svg for a noodlet that runs on the web
//
// What /play serves is a stranger's code. It is shut in three times over: the page's frame is sandboxed, so it is of no
// origin and reads nothing of ours; its own headers sandbox it again and keep it to its own files; and it is only
// served to a frame, so nobody can use this as a host.
//
// With its commit in the address a file never changes, so browsers and Cloudflare keep it. Chrome keeps nothing a
// sandboxed frame loads, so the page itself loads the files a noodlet lists as its assets, before it starts, and hands
// them to the frame.
//
// The clip is .github/preview.mp4, which Applet leaves out when it installs. A noodlet without one has a picture card.
//
// What it says of a noodlet comes from its noodlet.json on GitHub, written by whoever made it: every value is escaped,
// its pictures load only from GitHub, and it is never offered to search engines. Applet checks the noodlet itself and
// asks before installing.

const OWNER = /^[A-Za-z0-9][A-Za-z0-9-]{0,38}$/
const REPO = /^[A-Za-z0-9._-]{1,100}$/
const COLOUR = /^#(?:[0-9a-fA-F]{3}|[0-9a-fA-F]{6})$/
const RAW = 'https://raw.githubusercontent.com'
const APPLET = 'https://usenoodle.app/applet/'
const DOWNLOAD = 'https://github.com/pdparchitect/noodle/releases/download/applet-latest/Noodle-Applet-arm64.dmg'

// Owners ("someone") and repos ("someone/thing") whose noodlets are not shown, in lower case.
export const BLOCKED = new Set<string>([])

// Each permission and category as Applet shows it. Applet refuses a noodlet that names any other.
const PERMISSIONS: Record<string, { name: string, icon: string }> = {
  microphone: { name: 'Microphone', icon: '<rect x="9" y="3" width="6" height="11" rx="3"/><path d="M5.5 11.5a6.5 6.5 0 0 0 13 0M12 18v3"/>' },
  camera: { name: 'Camera', icon: '<rect x="2.5" y="6" width="13" height="12" rx="3"/><path d="M15.5 10.8l6-3.3v9l-6-3.3"/>' },
  'speech-recognition': { name: 'Speech Recognition', icon: '<path d="M4 10v4M8 7v10M12 4v16M16 8v8M20 10.5v3"/>' },
  'screen-capture': { name: 'Screen Recording', icon: '<rect x="2.5" y="4" width="19" height="13" rx="2.5"/><path d="M8.5 20.5h7"/><circle cx="12" cy="10.5" r="2.5" fill="currentColor"/>' },
  'local-network': { name: 'Local Network', icon: '<circle cx="12" cy="5" r="2.5"/><circle cx="5" cy="18.5" r="2.5"/><circle cx="19" cy="18.5" r="2.5"/><path d="M12 7.5V12M5 16v-4h14v4"/>' },
  bluetooth: { name: 'Bluetooth', icon: '<path d="M7 7.5l10 9-5 4.5V3l5 4.5-10 9"/>' },
}
const CATEGORIES = ['Games', 'Productivity', 'Utilities', 'Developer', 'Data', 'Creativity', 'Media', 'Writing', 'Learning', 'Lifestyle']

// On a phone, which cannot install one, the page offers to send its own link to a Mac instead, and shows the noodlet's
// picture rather than a way to play it, unless it says it works by touch: most are made for a keyboard or a mouse. On a Mac no browser
// says whether Applet is there, but opening it takes the focus from the page: when nothing does, it is probably missing.
export const SCRIPT = `(() => {
  const at = (id) => document.getElementById(id);
  const summary = at('summary'), more = at('more');
  const fit = () => { more.hidden = summary.scrollHeight <= summary.clientHeight + 1; };
  fit();
  addEventListener('resize', fit);
  more.addEventListener('click', () => { summary.className += ' whole'; fit(); });
  const phone = navigator.share && matchMedia('(pointer: coarse)').matches, theatre = at('theatre');
  if (theatre && phone && !theatre.classList.contains('touch')) {
    const shot = theatre.querySelector('.shot');
    theatre.remove();
    if (shot) {
      document.querySelector('main').append(shot);
      // Moving a video stops it.
      if (shot.play) shot.play().catch(() => {});
    }
  } else if (theatre) {
    const main = document.querySelector('main'), glow = at('glow'), screen = at('screen'), full = at('full'), play = theatre.querySelector('.play');
    const { width, height } = play.dataset;
    const behavior = matchMedia('(prefers-reduced-motion: reduce)').matches ? 'auto' : 'smooth';
    screen.style.setProperty('--shape', width / height);
    // Safari on an iPhone gives a frame no taps unless the page around it listens for them too, and none it can
    // cancel unless this listener could.
    screen.addEventListener('touchstart', () => {}, { passive: false });
    // At the top of the page it is as wide as the rest; scrolled to, it has the window to itself.
    const grow = () => {
      const near = Math.min(1, Math.max(0, scrollY / theatre.offsetTop)), column = main.clientWidth - 56;
      const small = Math.min(1, column / screen.offsetWidth), scale = small + (1 - small) * near;
      screen.style.transform = 'translateY(' + (16 - screen.offsetTop) * (1 - near) + 'px) scale(' + scale + ')';
      glow.style.opacity = near * near;
      main.style.opacity = 1 - Math.min(1, near * 1.5);
      theatre.classList.toggle('near', near > 0.8);
    };
    grow();
    addEventListener('scroll', grow, { passive: true });
    new ResizeObserver(grow).observe(main);
    new ResizeObserver(grow).observe(screen);
    const loading = at('loading'), bar = at('bar'), again = at('again'), assets = JSON.parse(play.dataset.assets), files = new Map();
    // The files it can't start without, by address. One that is not there is left for the noodlet to miss.
    const load = async () => {
      const parts = assets.filter((url) => !files.has(url)).map((url) => ({ url, size: 1, got: 0 }));
      let shown = 0;
      const show = () => {
        const whole = parts.reduce((sum, part) => sum + part.size, 0);
        shown = Math.max(shown, parts.reduce((sum, part) => sum + Math.min(part.got, part.size), 0) / whole);
        bar.value = shown;
      };
      if (parts.length) bar.value = 0;
      // Every size first, so the bar never has to go back.
      const answers = await Promise.all(parts.map(async (part) => {
        const response = await fetch(part.url);
        if (!response.ok && response.status !== 404) throw new Error(String(response.status));
        // A packed file's length is not what arrives.
        if (response.ok && !response.headers.get('content-encoding')) part.size = Number(response.headers.get('content-length')) || 1;
        return response;
      }));
      await Promise.all(parts.map(async (part, index) => {
        const response = answers[index], chunks = [];
        if (response.ok && response.body) {
          const reader = response.body.getReader();
          for (let next = await reader.read(); !next.done; next = await reader.read()) {
            chunks.push(next.value);
            if (part.size > 1) { part.got += next.value.length; show(); }
          }
        }
        if (response.ok) files.set(part.url, new Blob(chunks, { type: response.headers.get('content-type') || '' }));
        part.got = part.size;
        show();
      }));
    };
    let frame;
    addEventListener('message', (event) => {
      // The frame has no origin to name; what it gets is its own.
      if (frame && event.source === frame.contentWindow && event.data === 'noodlet-assets') event.source.postMessage({ assets: files }, '*');
    });
    const start = async () => {
      play.hidden = again.hidden = true;
      loading.hidden = bar.hidden = false;
      try { await load(); } catch {
        bar.hidden = true;
        again.hidden = false;
        return;
      }
      frame = document.createElement('iframe');
      frame.title = document.title;
      frame.sandbox = 'allow-scripts allow-pointer-lock';
      // The sandbox leaves the frame without an origin of its own, so WebKit grants these only when any origin may have them.
      frame.allow = 'autoplay *; gamepad *';
      // Its keys are its own from the start.
      frame.addEventListener('load', () => {
        frame.className = 'on';
        loading.hidden = true;
        theatre.querySelector('.shot')?.pause?.();
        full.hidden = !document.fullscreenEnabled;
        frame.focus({ preventScroll: true });
      }, { once: true });
      frame.src = play.dataset.play;
      // Over its picture, unseen until it has loaded.
      screen.append(frame);
    };
    play.addEventListener('click', () => {
      theatre.scrollIntoView({ behavior });
      start();
    });
    again.addEventListener('click', start);
    full.addEventListener('click', () => { screen.requestFullscreen().then(() => frame.focus(), () => {}); });
  }
  if (phone) {
    document.documentElement.classList.add('phone');
    at('send').addEventListener('click', () => {
      navigator.share({ title: document.title, url: location.href }).catch(() => {});
    });
    return;
  }
  const popup = at('popup'), steps = popup.querySelectorAll('li');
  let waiting;
  const opened = () => { clearTimeout(waiting); popup.close(); };
  document.querySelectorAll('.install').forEach((link) => link.addEventListener('click', () => {
    clearTimeout(waiting);
    addEventListener('blur', opened, { once: true });
    waiting = setTimeout(() => {
      removeEventListener('blur', opened);
      if (popup.open) at('retry').hidden = false; else popup.showModal();
    }, 2500);
  }));
  at('get').addEventListener('click', (event) => { event.preventDefault(); popup.showModal(); });
  at('download').addEventListener('click', () => { steps[0].className = 'done'; steps[1].className = steps[2].className = 'now'; });
  at('close').addEventListener('click', () => popup.close());
  popup.addEventListener('click', (event) => { if (event.target === popup) popup.close(); });
})();`

export const STYLE = `:root{color-scheme:light dark;--bg:#fbfbfd;--ink:#1d1d1f;--gray:#6e6e73;--line:#e3e3e7;--card:#fff;--soft:#0000000a;--blue:#0a7cff;--shade:#0003}
@media (prefers-color-scheme:dark){:root{--bg:#0e0f12;--ink:#f5f5f7;--gray:#a1a1a8;--line:#2b2c30;--card:#1c1d21;--soft:#ffffff10;--blue:#2b8cff;--shade:#000a}.logo{filter:invert(1)}}
*{box-sizing:border-box}
html{touch-action:manipulation}
body{margin:0;background:var(--bg);color:var(--ink);font:17px/1.47 -apple-system,system-ui,"Helvetica Neue",sans-serif;-webkit-font-smoothing:antialiased}
a{color:var(--blue);text-decoration:none}
p{margin:0;overflow-wrap:anywhere}
header{display:flex;align-items:center;justify-content:space-between;padding:18px 28px;font-size:13px;font-weight:500}
header a{display:flex;align-items:center;gap:9px;color:var(--gray)}
header a:hover{color:var(--ink)}
.logo{display:block;width:20px;height:20px}
main{max-width:1020px;margin:0 auto;padding:46px 28px 90px}
.about{display:flex;gap:34px}
.about>div{min-width:0}
.icon{display:block;flex:none;width:174px;height:174px;border-radius:22.5%;object-fit:cover;box-shadow:0 0 0 1px var(--line),0 14px 34px -10px var(--shade)}
h1{margin:0;font-size:clamp(34px,5vw,50px);line-height:1.06;font-weight:700;letter-spacing:-.025em;overflow-wrap:anywhere;text-wrap:balance}
.summary{max-width:640px;margin-top:8px;font-size:18px;line-height:1.4;color:var(--gray);text-wrap:pretty}
.said{position:relative;max-width:640px}
.said .summary{display:-webkit-box;-webkit-box-orient:vertical;-webkit-line-clamp:2;overflow:hidden}
.said .whole{display:block}
#more{position:absolute;right:0;bottom:0;border:0;padding:0 0 0 56px;background:linear-gradient(90deg,#0000,var(--bg) 44px);color:var(--blue);font:inherit;font-size:18px;line-height:1.4;cursor:pointer}
.note{font-size:13px;color:var(--gray)}
.actions{display:flex;flex-wrap:wrap;gap:12px 18px;align-items:center;margin-top:16px}
.button{display:inline-block;border:0;border-radius:99px;padding:13px 26px;background:var(--blue);color:#fff;font:inherit;font-weight:600;line-height:1.2;cursor:pointer;transition:transform .15s,filter .15s}
.button:hover{filter:brightness(1.08)}.button:active{transform:scale(.97)}
.button:focus-visible,#close:focus-visible{outline:3px solid color-mix(in srgb,var(--blue) 45%,transparent);outline-offset:2px}
.facts{display:flex;flex-wrap:wrap;gap:1px;margin-top:42px;border:solid var(--line);border-width:1px 0;background:var(--line)}
.facts div{flex:1 1 140px;padding:18px 12px;background:var(--bg);text-align:center;overflow-wrap:anywhere}
.facts small{display:block;margin-bottom:3px;font-size:12px;color:var(--gray)}
.facts b{display:block;font-size:16px;line-height:1.3;font-weight:600}
.facts b:has(.ask){white-space:nowrap}
.ask{position:relative;display:inline-block;margin:0 7px;vertical-align:top;outline:0}
.ask svg{display:block;width:24px;height:24px;fill:none;stroke:currentColor;stroke-width:1.7;stroke-linecap:round;stroke-linejoin:round}
.ask::after{content:attr(aria-label);position:absolute;z-index:2;left:50%;top:calc(100% + 9px);padding:5px 10px;border-radius:8px;background:var(--ink);color:var(--bg);font-size:13px;font-weight:500;white-space:nowrap;pointer-events:none;opacity:0;transform:translate(-50%,-4px);transition:opacity .12s,transform .12s}
.ask:hover,.ask:focus-visible{color:var(--blue)}
.ask:hover::after,.ask:focus::after{opacity:1;transform:translate(-50%,0)}
.play{position:absolute;inset:0;width:fit-content;height:fit-content;margin:auto;padding:17px 40px;font-size:21px;box-shadow:0 14px 40px -8px #000a}
main:has(+#theatre){padding-bottom:18px}
#theatre{position:relative;display:flex;align-items:center;justify-content:center;height:100vh;height:100svh;padding:96px 16px;overflow:clip}
#screen{position:relative;flex:none;--wide:round(down,min(100vw - 32px,(100svh - 192px)*var(--shape,1.4)),2px);width:var(--wide);height:round(down,var(--wide)/var(--shape,1.4),2px);border-radius:16px;overflow:hidden;background:#000;transform-origin:top;box-shadow:0 0 0 1px #ffffff1a,0 40px 120px -20px #000c}
#screen .shot{height:100%;margin:0;border-radius:0;object-fit:contain;box-shadow:none}
#screen iframe{position:absolute;inset:0;display:block;width:100%;height:100%;border:0;background:#fff;color-scheme:light;opacity:0;pointer-events:none;transition:opacity .3s}
#screen iframe.on{opacity:1;pointer-events:auto}
#loading{position:absolute;inset:0;display:grid;place-items:center;background:#0006}
#bar{width:min(260px,60%);height:8px;accent-color:var(--blue);color-scheme:dark}
#screen:fullscreen{width:100%;height:100%;border-radius:0;transform:none!important}
#glow{position:fixed;z-index:-1;inset:0;overflow:hidden;background:#08090b;opacity:0;pointer-events:none}
#glow img{position:absolute;inset:-10%;width:120%;height:120%;object-fit:cover;filter:blur(70px) saturate(1.5) brightness(.5)}
#pill{position:absolute;bottom:23px;left:50%;display:flex;align-items:center;gap:10px;max-width:calc(100vw - 32px);padding:8px;border-radius:99px;background:#1a1b1f;color:#f5f5f7;box-shadow:0 0 0 1px #ffffff1f,0 14px 40px #0009;transform:translate(-50%,24px);opacity:0;visibility:hidden;transition:opacity .3s,transform .45s cubic-bezier(.2,1.1,.3,1),visibility .3s}
.near #pill{transform:translate(-50%,0);opacity:1;visibility:visible}
#pill .icon{width:34px;height:34px;margin-left:4px;box-shadow:none}
#pill b{min-width:0;margin-right:8px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;font-size:14px;font-weight:600}
#pill .install{flex:none;padding:8px 17px;font-size:14px}
.round{flex:none;display:grid;place-items:center;width:34px;height:34px;padding:0;border:0;border-radius:50%;background:#ffffff1c;color:#ddd;cursor:pointer}
.round:hover{background:#ffffff30;color:#fff}.round:focus-visible{outline:3px solid var(--blue);outline-offset:2px}
.round svg{width:16px;height:16px;fill:none;stroke:currentColor;stroke-width:1.8;stroke-linecap:round;stroke-linejoin:round}
[hidden]{display:none!important}
.phone #pill .install{display:none}
.phone #theatre{align-items:flex-start;padding:16px 16px 96px}
.phone #screen{--wide:round(down,min(100vw - 32px,(100svh - 112px)*var(--shape,1.4)),2px)}
.shot{display:block;width:100%;margin-top:34px;border-radius:14px;box-shadow:0 0 0 1px var(--line),0 50px 90px -30px var(--shade),0 18px 40px -20px var(--shade)}
.sorry{text-align:center}.sorry .summary{margin-inline:auto}
dialog{width:min(440px,calc(100vw - 32px));padding:34px 30px 26px;border:0;border-radius:26px;background:var(--card);color:var(--ink);text-align:center;box-shadow:0 0 0 1px var(--line),0 50px 120px -20px #000b}
dialog::backdrop{background:#0007;-webkit-backdrop-filter:blur(14px);backdrop-filter:blur(14px)}
#close{position:absolute;right:14px;top:14px;width:30px;height:30px;padding:0;border:0;border-radius:50%;background:var(--soft);color:var(--gray);font:17px/30px system-ui;cursor:pointer}
.pair{display:flex;justify-content:center;align-items:center;margin-bottom:22px}
.pair .applet{position:relative;z-index:1;width:88px;height:88px;margin-right:-14px;border-radius:22.5%;transform:rotate(-5deg);box-shadow:0 10px 24px -8px #0008}
.pair .icon{width:80px;height:80px;transform:rotate(7deg);box-shadow:0 10px 24px -8px #0008}
h2{margin:0 0 8px;font-size:25px;line-height:1.15;letter-spacing:-.015em;overflow-wrap:anywhere}
.why{font-size:15px;line-height:1.42;color:var(--gray)}
ol{margin:24px 0 18px;padding:0;list-style:none;counter-reset:step;border-radius:16px;background:var(--soft);text-align:left}
li{display:flex;align-items:center;gap:13px;min-height:60px;padding:11px 14px;font-size:15px;line-height:1.3;color:var(--gray)}
li+li{border-top:1px solid #8883}
li::before{counter-increment:step;content:counter(step);flex:none;width:25px;border-radius:50%;background:var(--soft);font-size:13px;font-weight:600;line-height:25px;text-align:center}
li div{flex:1;min-width:0;overflow-wrap:anywhere}
li small{display:block;font-size:13px;color:var(--gray)}
li .button{flex:none;padding:8px 15px;font-size:14px}
li:not(.now) .button{background:var(--soft);color:var(--ink)}
li.now{color:var(--ink)}li.now::before{background:var(--blue);color:#fff}
li.done::before{content:"\\2713";background:#30b158;color:#fff}
#retry{margin-bottom:8px;color:var(--ink)}
.on-phone,.phone .on-mac{display:none}.phone .on-phone{display:flex}
@media (max-width:700px){main{padding-top:24px}.about{flex-direction:column;gap:22px}.about .icon{width:112px;height:112px}.said .summary{-webkit-line-clamp:4}}
@media (prefers-reduced-motion:no-preference){dialog[open]{animation:rise .42s cubic-bezier(.2,1.1,.3,1)}@keyframes rise{from{opacity:0;transform:translateY(26px) scale(.96)}}}`

// What X frames: the clip over its blurred picture, and what it is below. No script.
export const PLAYER_STYLE = `*{box-sizing:border-box}
html,body{margin:0;height:100%}
body{display:flex;flex-direction:column;overflow:hidden;background:#0e0f12;color:#f5f5f7;font:15px/1.35 -apple-system,system-ui,"Helvetica Neue",sans-serif;-webkit-font-smoothing:antialiased}
.stage{position:relative;flex:1;min-height:0;overflow:hidden}
.stage>*{position:absolute;inset:0;width:100%;height:100%}
.stage img{object-fit:cover;filter:blur(24px) brightness(.55);transform:scale(1.15)}
video{object-fit:contain}
footer{display:flex;align-items:center;gap:12px;padding:12px 14px}
footer div{flex:1;min-width:0}
.icon{flex:none;width:44px;height:44px;border-radius:22.5%}
b,small{display:block;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
small{font-size:13px;color:#a1a1a8}
.button{flex:none;border-radius:99px;padding:9px 18px;background:#0a7cff;color:#fff;font-weight:600;text-decoration:none}
.button:focus-visible{outline:3px solid #fff;outline-offset:2px}`

// X alone may frame the player; nothing may frame the install page.
const X = 'https://x.com https://*.x.com https://twitter.com https://*.twitter.com'

type Noodlet = { owner: string, repo: string, folder: string }
type Manifest = { title: string, summary: string, color: string, category: string | undefined, permissions: string[], web: Web | undefined }
/** What the page plays, the size of its window, whether it says it works by touch, and the files it can't start without. */
type Web = { entry: string, width: number, height: number, touch: boolean, assets: string[] }
type Fetch = (url: string, init?: RequestInit) => Promise<Response>

const escape = (text: string) => text.replace(/[&<>"']/g, (c) => `&#${c.charCodeAt(0)};`)
const line = (value: unknown, limit: number) =>
  typeof value === 'string' ? value.replace(/[\u0000-\u001f\u007f\u2028-\u202e\u2066-\u2069]+/g, ' ').trim().slice(0, limit) : ''
const path = (...parts: string[]) => parts.filter(Boolean).flatMap((part) => part.split('/')).map(encodeURIComponent).join('/')

/** The noodlet an address names, by the rules Applet's own link has; undefined for anything else. */
function parse(pathname: string): Noodlet | undefined {
  let parts: string[]
  try { parts = pathname.replace(/^\//, '').replace(/\/$/, '').split('/').map(decodeURIComponent) } catch { return undefined }
  const [site, owner = '', repo = '', ...folder] = parts
  if (site !== 'github' || !OWNER.test(owner) || !REPO.test(repo) || repo === '.' || repo === '..') return undefined
  if (folder.some((part) => !part || part === '.' || part === '..' || /[\/\\\u0000]/.test(part)) || folder.join('/').length > 1024) return undefined
  return { owner, repo, folder: folder.join('/') }
}

/** Whether a name is of a file in the package: never a hidden one, nor one outside it. */
const isInside = (parts: string[]) => parts.every((part) => part && !part.startsWith('.') && !/[\/\\\u0000]/.test(part))

// A noodlet has at most this many files.
const MOST_ASSETS = 2000

/** How a noodlet runs on the web, when it says it does and asks for nothing a browser cannot give. */
function web(manifest: Record<string, unknown>): Web | undefined {
  const { web, runtime, entry, permissions, window, touch, assets } = manifest
  if (web !== true || runtime !== 'html' || typeof entry !== 'string' || !entry.endsWith('.html') || !isInside(entry.split('/'))) return undefined
  if (permissions != null && !(Array.isArray(permissions) && permissions.length === 0)) return undefined
  const listed = [...new Set(Array.isArray(assets) ? assets : [])].filter((name): name is string => typeof name === 'string' && isInside(name.split('/'))).slice(0, MOST_ASSETS)
  const size = (window ?? {}) as Record<string, unknown>
  const length = (value: unknown, usual: number) => typeof value === 'number' ? Math.round(Math.min(Math.max(value, 200), 4096)) : usual
  return { entry, width: length(size.width, 900), height: length(size.height, 640), touch: touch === true, assets: listed }
}

/** Its manifest as GitHub has it now; undefined when there is no noodlet there. Throws when GitHub cannot say. */
async function manifest(base: string, fetcher: Fetch): Promise<Manifest | undefined> {
  const response = await fetcher(`${base}/noodlet.json`, kept(base))
  if (response.status === 404) return undefined
  if (!response.ok) throw new Error(`GitHub answered ${response.status}`)
  const text = await response.text()
  if (text.length > 65_536) return undefined
  let value: unknown
  try { value = JSON.parse(text) } catch { return undefined }
  if (typeof value !== 'object' || value === null) return undefined
  const { title, summary, color, category, permissions } = value as Record<string, unknown>
  const name = line(title, 200)
  if (!name) return undefined
  return {
    title: name, summary: line(summary, 300), color: typeof color === 'string' && COLOUR.test(color) ? color : '#2f6d4c',
    category: CATEGORIES.find((known) => known.toLowerCase() === category),
    permissions: Object.keys(PERMISSIONS).filter((known) => Array.isArray(permissions) && permissions.includes(known)),
    web: web(value as Record<string, unknown>),
  }
}

const YEAR = 31_536_000
/** Whether an address on GitHub names a commit, whose files never change. */
const isFixed = (url: string) => /^\/[^/]+\/[^/]+\/[0-9a-f]{40}(?:\/|$)/.test(url.slice(RAW.length))

/** Cloudflare keeps GitHub's answers, whatever the file, so what many people open asks GitHub seldom. */
const kept = (url: string) => ({ cf: { cacheEverything: true, cacheTtlByStatus: { '200-299': isFixed(url) ? YEAR : 300, '404': 60 } } }) as RequestInit

/** The commit a repo is at; undefined when GitHub does not say. Asked as git asks, which has no hourly limit as GitHub's API does. */
async function commit(owner: string, repo: string, fetcher: Fetch): Promise<string | undefined> {
  const url = `https://github.com/${path(owner, repo)}.git/info/refs?service=git-upload-pack`
  try {
    const response = await fetcher(url, { headers: { 'User-Agent': 'noodle-embed' }, ...kept(url) })
    return response.ok ? /^[0-9a-f]{4}# service=git-upload-pack\n0000[0-9a-f]{4}([0-9a-f]{40}) HEAD\0/.exec(await response.text())?.[1] : undefined
  } catch { return undefined }
}

async function exists(url: string, fetcher: Fetch): Promise<boolean> {
  try { return (await fetcher(url, { method: 'HEAD', ...kept(url) })).ok } catch { return false }
}

// Enough for a few seconds; an address here is not a place to keep films.
const LARGEST_CLIP = 5 * 1_048_576

/** Whether there is a clip to show: a file kept in Git LFS is only a pointer of some hundred bytes. */
async function hasClip(url: string, fetcher: Fetch): Promise<boolean> {
  try {
    const response = await fetcher(url, { method: 'HEAD', ...kept(url) })
    const size = Number(response.headers.get('content-length'))
    return response.ok && size > 1024 && size <= LARGEST_CLIP
  } catch { return false }
}

/** A file from GitHub as what it is, or the part of it asked for: Safari plays nothing it cannot ask for in parts. */
async function file(request: Request, url: string, type: string, rules: Record<string, string>, fetcher: Fetch): Promise<Response> {
  const range = request.headers.get('range')
  const from = await fetcher(url, { method: request.method, headers: { 'Accept-Encoding': 'identity', ...(range && { Range: range }) }, ...kept(url) })
  const headers = new Headers({
    ...rules, 'Content-Type': type, 'Accept-Ranges': 'bytes', 'X-Content-Type-Options': 'nosniff',
    'Cache-Control': !from.ok ? 'no-store' : isFixed(url) ? `public, max-age=${YEAR}, immutable` : 'public, max-age=300',
  })
  for (const name of ['content-length', 'content-range']) {
    const value = from.headers.get(name)
    // Packed on the way here, its length is not the file's.
    if (name === 'content-length' && from.headers.has('content-encoding')) continue
    if (value && (from.ok || name === 'content-range')) headers.set(name, value)
  }
  if (from.ok) return new Response(request.method === 'HEAD' ? null : from.body, { status: from.status, headers })
  return new Response(null, { status: [404, 416].includes(from.status) ? from.status : 503, headers })
}

const TYPES: Record<string, string> = {
  html: 'text/html; charset=utf-8', htm: 'text/html; charset=utf-8', css: 'text/css; charset=utf-8', js: 'text/javascript; charset=utf-8',
  mjs: 'text/javascript; charset=utf-8', json: 'application/json', txt: 'text/plain; charset=utf-8', xml: 'text/xml; charset=utf-8',
  wasm: 'application/wasm', svg: 'image/svg+xml', png: 'image/png', jpg: 'image/jpeg', jpeg: 'image/jpeg', gif: 'image/gif', webp: 'image/webp',
  avif: 'image/avif', ico: 'image/x-icon', mp3: 'audio/mpeg', m4a: 'audio/mp4', aac: 'audio/aac', wav: 'audio/wav', ogg: 'audio/ogg', oga: 'audio/ogg',
  opus: 'audio/ogg', flac: 'audio/flac', mp4: 'video/mp4', m4v: 'video/mp4', webm: 'video/webm', mov: 'video/quicktime', woff: 'font/woff',
  woff2: 'font/woff2', ttf: 'font/ttf', otf: 'font/otf', glb: 'model/gltf-binary', gltf: 'model/gltf+json',
}

// Runs before anything of the noodlet's. A page of no origin has no storage and throws when it looks for some, and
// `noodle` is Applet's: these last until the page closes, which is what a try needs.
export const STAND_IN = `(() => {
  const keep = () => {
    const kept = new Map();
    const all = {
      getItem: (key) => kept.has(String(key)) ? kept.get(String(key)) : null,
      setItem: (key, value) => { kept.set(String(key), String(value)); },
      removeItem: (key) => { kept.delete(String(key)); },
      clear: () => kept.clear(),
      key: (index) => [...kept.keys()][index] ?? null,
      get length() { return kept.size; },
    };
    // As in a browser, what is kept is the storage's own and the methods are inherited.
    return new Proxy(Object.create(all), {
      get: (_, key) => key in all ? all[key] : kept.get(key),
      set: (_, key, value) => { kept.set(String(key), String(value)); return true; },
      deleteProperty: (_, key) => { kept.delete(key); return true; },
      has: (_, key) => key in all || kept.has(key),
      ownKeys: () => [...kept.keys()],
      getOwnPropertyDescriptor: (_, key) => kept.has(key) ? { value: kept.get(key), writable: true, enumerable: true, configurable: true } : undefined,
    });
  };
  for (const name of ['localStorage', 'sessionStorage']) {
    try { window[name].length; } catch { Object.defineProperty(window, name, { value: keep(), configurable: true }); }
  }
  const no = async () => { throw new Error('This needs Noodle Applet.'); };
  const stores = () => {
    const values = new Map(), files = new Map();
    return Object.freeze({
      storage: Object.freeze({
        get: async (name) => values.has(String(name)) ? JSON.parse(values.get(String(name))) : null,
        set: async (name, value) => { values.set(String(name), JSON.stringify(value) ?? 'null'); },
        list: async () => [...values.keys()],
      }),
      data: Object.freeze({
        read: async (path) => files.get(String(path))?.blob ?? null,
        write: async (path, data) => { files.set(String(path), { blob: new Blob([data]), modified: Date.now() }); },
        list: async (prefix = '') => [...files].filter(([path]) => path.startsWith(prefix)).map(([path, file]) => ({ path, size: file.blob.size, modified: file.modified })),
      }),
    });
  };
  // What everyone shares and what only this person sees, as in Applet, both for this page alone.
  window.noodle = Object.freeze({
    version: 1, features: Object.freeze(['storage', 'data', 'personal']), fetch: window.fetch.bind(window),
    ...stores(), personal: stores(),
    secrets: Object.freeze({ get: async () => null, set: no, delete: no, names: async () => [] }),
    menu: Object.freeze({ set: async () => false }),
    window: Object.freeze(Object.fromEntries(['close', 'minimize', 'zoom', 'toggleFullScreen', 'mini', 'expand'].map((name) => [name, async () => {}]))),
  });
  // Safari zooms the page on a double tap in a frame, whatever the noodlet's touch-action says, and what fills the frame
  // then takes the pinch that would zoom back out. Where the noodlet wants no such zoom the second tap is only a click.
  let last, down;
  addEventListener('touchstart', (event) => {
    const { clientX: x, clientY: y } = event.changedTouches[0], at = event.target;
    const again = last && event.timeStamp - last.time < 350 && Math.hypot(x - last.x, y - last.y) < 40;
    last = undefined;
    down = event.touches.length === 1 ? { x, y } : undefined;
    if (!down || !again || event.defaultPrevented || !event.cancelable || !(at instanceof Element) || at.closest('input, textarea, select, [contenteditable]')) return;
    for (let part = at; part; part = part.parentElement) {
      if (getComputedStyle(part).touchAction === 'auto') continue;
      event.preventDefault();
      down.only = true;
      return;
    }
  }, { passive: false });
  addEventListener('touchend', (event) => {
    const { clientX, clientY, screenX, screenY } = event.changedTouches[0], from = down;
    down = undefined;
    if (!from || Math.hypot(clientX - from.x, clientY - from.y) > 10) return;
    last = { x: clientX, y: clientY, time: event.timeStamp };
    if (!from.only || event.defaultPrevented) return;
    for (const type of ['mousedown', 'mouseup', 'click']) event.target.dispatchEvent(new MouseEvent(type, { bubbles: true, cancelable: true, composed: true, view: window, detail: 1, clientX, clientY, screenX, screenY }));
  });
})();`

// Runs before the stand-in, for a noodlet that lists its assets: what it fetches of them comes from the page, which has
// them already. Given their addresses.
export const HANDED = `((listed) => {
  const names = new Set(listed), asked = new WeakMap();
  const files = new Promise((resolve) => {
    addEventListener('message', function take(event) {
      if (event.source !== parent || !(event.data?.assets instanceof Map)) return;
      event.stopImmediatePropagation();
      removeEventListener('message', take);
      resolve(event.data.assets);
    });
  });
  parent.postMessage('noodlet-assets', '*');
  const find = (method, url) => {
    try { url = new URL(url, document.baseURI); } catch { return; }
    url.hash = url.search = '';
    return String(method).toUpperCase() === 'GET' && names.has(url.href) ? url.href : undefined;
  };
  const real = fetch.bind(window);
  window.fetch = async (input, init) => {
    const request = input instanceof Request ? input : undefined, name = find(init?.method ?? request?.method ?? 'GET', request?.url ?? input);
    if (!name || new Headers(init?.headers ?? request?.headers).has('range')) return real(input, init);
    const file = (await files).get(name);
    if (!file) return real(input, init);
    (init?.signal ?? request?.signal)?.throwIfAborted();
    const response = new Response(file, { headers: { 'Content-Type': file.type, 'Content-Length': file.size } });
    return Object.defineProperty(response, 'url', { value: name });
  };
  const { open, send, abort } = XMLHttpRequest.prototype;
  XMLHttpRequest.prototype.open = function (method, url, wait = true, ...rest) {
    asked.set(this, wait ? find(method, url) : undefined);
    return open.call(this, method, url, wait, ...rest);
  };
  XMLHttpRequest.prototype.send = function (body) {
    const name = asked.get(this);
    if (!name) return send.call(this, body);
    files.then((all) => {
      if (asked.get(this) !== name) return;
      const file = all.get(name), url = file && URL.createObjectURL(file);
      if (url) {
        open.call(this, 'GET', url, true);
        this.addEventListener('loadend', () => URL.revokeObjectURL(url), { once: true });
      }
      send.call(this, body);
    });
  };
  XMLHttpRequest.prototype.abort = function () {
    asked.delete(this);
    return abort.call(this);
  };
})`

const LARGEST_PAGE = 20 * 1_048_576

/** A file of a noodlet that runs on the web, for the frame that plays it. `own` is where all of its files are. */
async function part(request: Request, url: string, name: string, own: string, origin: string, assets: string[], fetcher: Fetch): Promise<Response> {
  const type = TYPES[/\.([^.]+)$/.exec(name)?.[1]?.toLowerCase() ?? ''] ?? 'application/octet-stream'
  const rules = {
    'Content-Security-Policy': [
      'sandbox allow-scripts allow-pointer-lock', "default-src 'none'", `script-src ${own} 'unsafe-inline' 'unsafe-eval' blob:`, `style-src ${own} 'unsafe-inline'`,
      `img-src ${own} data: blob:`, `media-src ${own} data: blob:`, `font-src ${own} data:`, `connect-src ${own} data: blob:`, `worker-src ${own} blob:`,
      "object-src 'none'", "frame-src 'none'", "base-uri 'none'", "form-action 'none'", `frame-ancestors ${origin}`,
    ].join('; '),
    'Permissions-Policy': ['camera', 'microphone', 'geolocation', 'display-capture', 'payment', 'usb', 'serial', 'hid', 'bluetooth', 'midi'].map((it) => `${it}=()`).join(', '),
    'Referrer-Policy': 'no-referrer',
    // A page of no origin is a stranger even to its own files.
    'Access-Control-Allow-Origin': '*',
    'Vary': 'Sec-Fetch-Dest',
  }
  if (!type.startsWith('text/html')) return file(request, url, type, rules, fetcher)
  const from = await fetcher(url, kept(url))
  if (!from.ok || Number(from.headers.get('content-length')) > LARGEST_PAGE) {
    return new Response(null, { status: from.ok || from.status === 404 ? 404 : 503, headers: { ...rules, 'Cache-Control': 'no-store' } })
  }
  // After its doctype, without which a browser lays it out as pages were long ago.
  const handed = assets.length ? `<script>${HANDED}(${JSON.stringify(assets.map((asset) => own + path(asset)))})</script>` : ''
  const script = `${handed}<script>${STAND_IN}</script>`, text = (await from.text()).replace(/^\uFEFF/, '')
  const top = /^\s*(?:<!--[\s\S]*?-->\s*)*<!doctype[^>]*>/i.exec(text)?.[0] ?? ''
  return new Response(request.method === 'HEAD' ? null : top + script + text.slice(top.length), {
    headers: { ...rules, 'Content-Type': type, 'X-Content-Type-Options': 'nosniff', 'Cache-Control': 'public, max-age=300' },
  })
}

function document(title: string, head: string, body: string, below = ''): string {
  return `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex">
<title>${title}</title>
<link rel="icon" type="image/png" href="https://usenoodle.app/assets/favicon-32.png">
${head}<style>${STYLE}</style>
</head>
<body>
<header><a href="https://usenoodle.app/" aria-label="Noodle"><img class="logo" src="https://usenoodle.app/assets/symbol-noodle.svg" alt="">Noodle</a><a id="get" href="${APPLET}">Get Noodle Applet</a></header>
<main>
${body}
</main>
${below}</body>
</html>
`
}

/** Its icon, or the first letter of its name on its colour. */
function badge(about: Manifest, icon: string | undefined): string {
  if (icon) return `<img class="icon" src="${escape(icon)}" alt="">`
  return `<svg class="icon" viewBox="0 0 84 84" aria-hidden="true"><rect width="84" height="84" fill="${about.color}"/>`
    + `<text x="42" y="57" fill="#fff" font-size="44" font-weight="600" text-anchor="middle">${escape([...about.title][0]!.toUpperCase())}</text></svg>`
}

/** The clip, silent and over again, as browsers let one start by itself. */
const film = (clip: string, preview: string | undefined, name = '') =>
  `<video${name && ` class="${name}"`} src="${escape(clip)}"${preview ? ` poster="${escape(preview)}"` : ''} autoplay muted loop playsinline></video>`

function player(noodlet: Noodlet, about: Manifest, icon: string | undefined, preview: string | undefined, clip: string, address: string): string {
  const title = escape(about.title)
  return `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex">
<title>${title}</title>
<style>${PLAYER_STYLE}</style>
</head>
<body>
<div class="stage">${preview ? `<img src="${escape(preview)}" alt="">` : ''}${film(clip, preview)}</div>
<footer>${badge(about, icon)}<div><b>${title}</b><small>${escape(about.summary) || `By ${noodlet.owner}`}</small></div><a class="button" href="${escape(address)}" target="_blank" rel="noopener">Install</a></footer>
</body>
</html>
`
}

// Off: X shows a player card as a small thumbnail with a play button, where the large picture says more and opens the
// page. To have X play the clip inside the post, put these in the page's head in place of its twitter:card.
//   <meta name="twitter:card" content="player">
//   <meta name="twitter:player" content="${escape(address.replace('/github/', '/player/github/'))}">
//   <meta name="twitter:player:width" content="480">
//   <meta name="twitter:player:height" content="480">
function page(noodlet: Noodlet, about: Manifest, icon: string | undefined, preview: string | undefined, card: string | undefined, clip: string | undefined, address: string, version: string | undefined): string {
  const { owner, repo, folder } = noodlet
  const title = escape(about.title), summary = escape(about.summary)
  const description = summary || `A noodlet by ${owner} on GitHub.`
  const picture = escape(card ?? preview ?? 'https://usenoodle.app/assets/social-card-applet.jpg')
  const query = `repo=${encodeURIComponent(owner)}/${encodeURIComponent(repo)}` + (folder ? `&folder=${encodeURIComponent(folder)}` : '')
  const source = `https://github.com/${owner}/${repo}` + (folder ? `/tree/HEAD/${path(folder)}` : '')
  const picked = badge(about, icon)
  const install = (label: string) => `<a class="button install" href="${escape(`noodlet://install?${query}`)}">${label}</a>`
  const shot = clip ? film(clip, preview, 'shot') : preview ? `<img class="shot" src="${escape(preview)}" alt="">` : ''
  const files = `/play${version ? `/${version}` : ''}/github/${path(owner, repo, folder)}/-/`
  const play = (web: Web) => `<button class="button play" type="button" data-play="${escape(files + path(web.entry))}" data-width="${web.width}" data-height="${web.height}" data-assets="${escape(JSON.stringify(web.assets.map((asset) => address.slice(0, address.indexOf('/github/')) + files + path(asset))))}">${about.category === 'Games' ? 'Play' : 'Try It'}</button>`
  // Where it plays, the last thing on the page and as tall as the window.
  const theatre = (web: Web) => `<section id="theatre"${web.touch ? ' class="touch"' : ''} aria-label="${title}"><div id="glow">${preview ?? icon ? `<img src="${escape((preview ?? icon)!)}" alt="">` : ''}</div>
<div id="screen">${shot}${play(web)}<div id="loading" hidden><progress id="bar" aria-label="Loading"></progress><button class="button" id="again" type="button" hidden>Try Again</button></div></div>
<div id="pill">${picked}<b>${title}</b>${install('Install')}<button class="round" id="full" type="button" aria-label="Full Screen" title="Full Screen" hidden><svg viewBox="0 0 16 16" aria-hidden="true"><path d="M9.5 2.5h4v4M13.5 2.5l-4.5 4.5M6.5 13.5h-4v-4M2.5 13.5l4.5-4.5"/></svg></button></div>
</section>
`
  const fact = (name: string, value: string) => `<div><small>${name}</small><b>${value}</b></div>`
  // Named when pointed at, or reached with the keyboard.
  const ask = (permission: string) => `<span class="ask" role="img" tabindex="0" aria-label="${PERMISSIONS[permission]!.name}"><svg viewBox="0 0 24 24" aria-hidden="true">${PERMISSIONS[permission]!.icon}</svg></span>`
  return document(`${title} - Noodle Applet`, `<meta name="description" content="${description}">
<meta property="og:type" content="website">
<meta property="og:site_name" content="Noodle Applet">
<meta property="og:url" content="${escape(address)}">
<meta property="og:title" content="${title}">
<meta property="og:description" content="${description}">
<meta property="og:image" content="${picture}">
<meta name="twitter:card" content="summary_large_image">
`, `<div class="about">${picked}<div>
<h1>${title}</h1>
<div class="said"><p class="summary" id="summary">${description}</p><button id="more" type="button" hidden>More</button></div>
<div class="actions on-mac">${install('Install in Noodle Applet')}<span class="note">Free, for Mac</span></div>
<div class="actions on-phone"><button class="button" id="send" type="button">Send Link to My Mac</button><span class="note">Noodlets from GitHub install on a Mac.</span></div>
</div></div>
<div class="facts">${fact('Made by', `<a href="${escape(source)}" rel="nofollow">${owner}</a>`)}${about.category ? fact('Category', about.category) : ''}${fact('Will ask for', about.permissions.map(ask).join('') || 'Nothing')}</div>
${about.web ? '' : shot}`, `${about.web ? theatre(about.web) : ''}<dialog id="popup" aria-labelledby="needs">
<button id="close" type="button" aria-label="Close">×</button>
<div class="pair"><svg class="applet" viewBox="0 0 88 88" aria-hidden="true"><rect width="88" height="88" fill="#08f"/><svg x="13" y="13" width="62" height="62" viewBox="204 193 846 846"><path fill="#fdfbd6" fill-rule="evenodd" d="${SYMBOL}"/></svg></svg>${picked}</div>
<h2 id="needs">${title} needs Noodle Applet</h2>
<p class="why">It’s the free app noodlets run in. Get it once and any noodlet installs with a click.</p>
<ol>
<li class="now"><div>Download Noodle Applet</div><a class="button" id="download" href="${DOWNLOAD}" autofocus>Download</a></li>
<li><div>Open it<small>Drag it to Applications first</small></div></li>
<li><div>Install <b>${title}</b></div>${install('Install')}</li>
</ol>
<p class="note" id="retry" hidden>Nothing opened. Check that Noodle Applet is in Applications and open it once, then try again.</p>
<p class="note">Free. Needs a Mac with Apple silicon and macOS 15 or later.</p>
</dialog>
<script>${SCRIPT}</script>
`)
}

const SYMBOL = 'M337.40,277.40 C350.12,276.24 363.21,277.00 376.00,277.00 C398.33,277.00 420.67,277.00 443.00,277.00 C511.00,277.00 579.00,277.00 647.00,277.00 C707.33,277.00 767.67,277.00 828.00,277.00 C860.95,277.00 895.20,274.42 927.90,278.10 C965.52,282.34 1001.73,310.64 1016.99,345.01 C1023.45,359.55 1026.90,375.23 1027.99,391.01 C1029.99,420.03 1028.00,449.91 1028.00,479.00 C1028.00,537.67 1028.00,596.33 1028.00,655.00 C1028.00,698.67 1028.00,742.33 1028.00,786.00 C1028.00,810.72 1029.81,836.28 1026.78,860.78 C1020.07,914.85 971.08,957.00 917.00,957.00 C745.67,957.01 574.33,957.00 403.00,957.00 C385.67,957.00 368.33,957.00 351.00,957.00 C339.40,957.00 327.67,957.66 316.22,955.78 C264.06,947.21 229.49,899.38 226.01,848.99 C225.28,838.44 226.00,827.58 226.00,817.00 C226.00,795.33 226.00,773.67 226.00,752.00 C226.00,687.33 226.00,622.67 226.00,558.00 C226.00,519.33 226.00,480.67 226.00,442.00 C226.00,419.32 224.01,395.55 228.22,373.22 C238.23,320.12 284.68,282.19 337.40,277.40 Z M290.40,850.60 C294.72,878.52 318.54,898.46 346.10,900.90 C362.15,902.31 378.89,901.00 395.00,901.00 C427.00,901.00 459.00,901.00 491.00,901.00 C588.33,901.00 685.67,901.00 783.00,901.00 C817.00,901.00 851.00,901.00 885.00,901.00 C904.63,901.00 925.84,902.32 942.18,889.18 C952.90,880.55 961.90,867.68 963.78,853.78 C964.94,845.11 964.00,835.75 964.00,827.00 C964.00,813.67 964.00,800.33 964.00,787.00 C964.00,712.67 964.00,638.33 964.00,564.00 C964.00,541.67 964.00,519.33 964.00,497.00 C964.00,490.33 964.00,483.67 964.00,477.00 C964.00,474.45 964.77,470.46 963.95,468.05 C963.71,467.35 963.44,466.48 963.22,465.78 C957.19,463.85 949.40,465.00 943.00,465.00 C930.00,465.00 917.00,465.00 904.00,465.00 C860.00,465.00 816.00,465.00 772.00,465.00 C661.67,465.00 551.33,465.00 441.00,465.00 C407.33,465.00 373.67,465.00 340.00,465.00 C330.00,465.00 320.00,465.00 310.00,465.00 C303.28,465.00 296.41,464.59 290.38,466.38 C290.39,552.84 290.00,639.47 290.00,726.00 C290.00,753.33 290.00,780.67 290.00,808.00 C290.00,821.82 288.29,836.95 290.40,850.60 Z M290.78,434.22 C514.40,434.67 738.80,434.92 962.62,434.62 C964.71,429.06 964.00,422.28 964.00,416.00 C964.00,405.89 964.91,395.27 963.78,385.22 C961.55,365.50 946.66,348.66 928.99,341.01 C913.94,334.49 896.03,337.00 880.00,337.00 C849.33,337.00 818.67,337.00 788.00,337.00 C679.00,337.00 570.00,337.00 461.00,337.00 C430.33,337.00 399.67,337.00 369.00,337.00 C349.14,337.00 329.06,335.56 312.40,348.40 C284.99,369.53 290.27,404.01 290.78,434.22 Z M606.40,504.40 C613.14,503.79 619.37,504.39 626.04,504.96 C638.07,505.99 649.87,507.02 661.60,510.40 C699.79,521.39 733.15,545.39 752.97,580.03 C766.98,604.50 772.63,632.36 774.96,660.04 C775.73,669.22 775.00,678.78 775.00,688.00 C775.00,707.00 775.00,726.00 775.00,745.00 C775.00,756.40 772.29,771.93 780.83,781.17 C796.56,798.19 818.65,784.84 837.10,783.10 C867.57,780.23 884.22,817.14 862.69,838.69 C848.17,853.23 824.48,857.16 805.04,859.04 C787.73,860.71 770.15,860.09 753.43,854.57 C724.29,844.97 705.47,818.23 700.22,788.78 C697.48,773.37 698.00,757.64 698.00,742.00 C698.00,721.67 698.00,701.33 698.00,681.00 C698.00,671.53 698.82,661.63 697.78,652.22 C694.51,622.79 676.27,597.12 650.00,584.00 C640.83,579.42 631.32,577.13 621.22,575.78 C607.98,573.99 594.24,575.56 581.40,579.40 C551.37,588.37 528.62,612.94 521.22,643.22 C516.64,661.95 519.00,682.82 519.00,702.00 C519.00,726.33 519.00,750.67 519.00,775.00 C519.00,797.88 524.57,828.78 506.57,846.57 C486.03,866.87 449.69,856.13 442.41,828.59 C439.59,817.93 441.00,805.95 441.00,795.00 C441.00,775.00 441.00,755.00 441.00,735.00 C441.00,717.33 441.00,699.67 441.00,682.00 C441.00,665.87 440.77,650.03 444.21,634.21 C451.08,602.64 467.21,570.41 492.28,549.28 C510.63,533.81 530.66,522.53 553.13,514.13 C570.20,507.75 588.52,506.02 606.40,504.40 Z M355.41,361.41 C369.74,358.53 383.73,366.37 387.19,380.81 C390.21,393.46 381.25,409.56 367.77,411.77 C354.23,414.00 339.33,407.11 336.41,392.59 C333.76,379.37 341.47,364.22 355.41,361.41 Z M440.41,361.41 C454.56,358.57 468.54,367.39 471.39,381.61 C473.47,392.03 468.38,403.78 458.97,408.97 C447.05,415.56 431.79,412.43 424.41,400.59 C415.37,386.10 422.98,364.92 440.41,361.41 Z'

const button = (label: string, words: number, mark: string) => `<svg xmlns="http://www.w3.org/2000/svg" width="${words + 59}" height="40" viewBox="0 0 ${words + 59} 40" role="img" aria-label="${label}">
<rect width="${words + 59}" height="40" rx="9" fill="#0a7cff"/>
${mark}
<text x="43" y="25" textLength="${words}" fill="#fff" font-family="-apple-system,system-ui,'Segoe UI','Helvetica Neue',Arial,sans-serif" font-size="15" font-weight="600">${label}</text>
</svg>
`
const PLAY = '<path d="M18 12.5v15l12.5-7.5z" fill="#fff"/>'

// Its words have a set width, as the font they are drawn in differs from one computer to the next.
// The README of a noodlet that runs on the web offers that first.
export const BUTTONS: Record<string, string> = {
  '/button.svg': button('Install in Noodle Applet', 173, `<svg x="14" y="10" width="20" height="20" viewBox="204 193 846 846"><path fill="#fff" fill-rule="evenodd" d="${SYMBOL}"/></svg>`),
  '/button-play.svg': button('Play in Browser', 111, PLAY),
  '/button-try.svg': button('Try in Browser', 103, PLAY),
}

async function sha256(text: string): Promise<string> {
  const digest = new Uint8Array(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(text)))
  return `'sha256-${btoa(String.fromCharCode(...digest))}'`
}

async function answer(method: string, status: number, body: string, cache: string, type = 'text/html; charset=utf-8', style = STYLE, framedBy = "'none'"): Promise<Response> {
  return new Response(method === 'HEAD' ? null : body, {
    status,
    headers: {
      'Content-Type': type,
      'Cache-Control': cache,
      'Content-Security-Policy': [
        "default-src 'none'", `script-src ${await sha256(SCRIPT)}`, `style-src ${type.startsWith('image/') ? "'none'" : await sha256(style)}`,
        `img-src ${RAW} https://usenoodle.app`, "media-src 'self'", "connect-src 'self'", "frame-src 'self'", "base-uri 'none'", "form-action 'none'", `frame-ancestors ${framedBy}`,
      ].join('; '),
      'Referrer-Policy': 'no-referrer',
      'X-Content-Type-Options': 'nosniff',
    },
  })
}

function sorry(method: string, status: number, title: string, text: string): Promise<Response> {
  return answer(method, status, document(title, '', `<div class="sorry"><h1>${title}</h1>\n<p class="summary">${text}</p></div>`), status === 404 ? 'public, max-age=60' : 'no-store')
}

export async function handleGet(request: Request, fetcher: Fetch = (url, init) => fetch(url, init)): Promise<Response> {
  const url = new URL(request.url), method = request.method
  const missing = () => sorry(method, 404, 'No Noodlet Here', 'There is no noodlet at this address. Its repo may be private, or it may have moved.')
  if (method !== 'GET' && method !== 'HEAD') return missing()
  if (url.pathname === '/') return Response.redirect(APPLET, 302)
  const drawn = BUTTONS[url.pathname]
  if (drawn) return answer(method, 200, drawn, 'public, max-age=86400', 'image/svg+xml')

  const playing = /^\/play(?:\/([0-9a-f]{40}))?(\/github\/.+?)\/-\/(.+)$/.exec(url.pathname)
  const inner = /^\/(player|video)(\/github\/.*)$/.exec(url.pathname), view = inner?.[1]
  const noodlet = parse(playing?.[2] ?? inner?.[2] ?? url.pathname)
  if (!noodlet) return missing()
  const { owner, repo, folder } = noodlet
  if (BLOCKED.has(owner.toLowerCase()) || BLOCKED.has(`${owner}/${repo}`.toLowerCase())) return missing()
  const base = `${RAW}/${path(owner, repo, playing?.[1] ?? 'HEAD', folder)}`
  let about: Manifest | undefined
  try { about = await manifest(base, fetcher) } catch {
    return sorry(method, 503, 'GitHub Isn’t Answering', 'Try again in a few minutes.')
  }
  if (!about) return missing()
  const recording = `${base}/.github/preview.mp4`, place = `/github/${path(owner, repo, folder)}`
  if (playing) {
    let parts: string[]
    try { parts = playing[3]!.split('/').map(decodeURIComponent) } catch { return missing() }
    if (!about.web || !isInside(parts)) return missing()
    const name = parts.join('/'), dest = request.headers.get('sec-fetch-dest')
    // Browsers say what they want a file for. A page that is not for a frame, or for nobody who says so, is not served.
    if (dest === 'document' || (!dest && /\.html?$/i.test(name))) {
      return new Response(null, { status: 302, headers: { 'Location': url.origin + place, 'Cache-Control': 'no-store', 'Vary': 'Sec-Fetch-Dest' } })
    }
    return part(request, `${base}/${path(name)}`, name, `${url.origin}/play${playing[1] ? `/${playing[1]}` : ''}${place}/-/`, url.origin, about.web.assets, fetcher)
  }
  if (view === 'video') return await hasClip(recording, fetcher) ? file(request, recording, 'video/mp4', {}, fetcher) : missing()
  // Applet publishes what it draws under .github: an icon and a picture, for a noodlet without its own, and its link's card.
  const filmed = hasClip(recording, fetcher), version = about.web && view !== 'player' ? commit(owner, repo, fetcher) : undefined
  const [own, published, picture, taken, card] = await Promise.all(['icon.png', '.github/icon.png', 'preview.png', '.github/preview.png', '.github/card.png'].map(async (name) =>
    await exists(`${base}/${name}`, fetcher) ? `${base}/${name}` : undefined))
  const icon = own ?? published, preview = picture ?? taken, clip = await filmed ? `/video${place}` : undefined, address = url.origin + place
  if (view === 'player') {
    if (!clip) return missing()
    return answer(method, 200, player(noodlet, about, icon, preview, clip, address), 'public, max-age=300', undefined, PLAYER_STYLE, X)
  }
  return answer(method, 200, page(noodlet, about, icon, preview, card, clip, address, await version), 'public, max-age=300')
}
