// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

// get.usenoodle.app: the page a noodlet's Install button in a GitHub README opens, since GitHub drops links with
// custom schemes. GET or HEAD:
//
//   /github/OWNER/REPO[/FOLDER]  the noodlet at the top of a public GitHub repo, or in one of its folders
//   /button.svg                  the button's picture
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

// On a phone, which cannot install one, the page offers to send its own link to a Mac instead.
export const SCRIPT = `(() => {
  if (!navigator.share || !matchMedia('(pointer: coarse)').matches) return;
  document.documentElement.classList.add('phone');
  document.getElementById('send').addEventListener('click', () => {
    navigator.share({ title: document.title, url: location.href }).catch(() => {});
  });
})();`

export const STYLE = `:root{color-scheme:light dark;--bg:#fcfcfd;--ink:#1c1e22;--gray:#676c75;--line:#0001;--blue:#08f}
@media (prefers-color-scheme:dark){:root{--bg:#131519;--ink:#f3f4f6;--gray:#a3a8b2;--line:#fff2}.logo{filter:invert(1)}}
*{box-sizing:border-box}
body{margin:0;background:var(--bg);color:var(--ink);font:17px/1.47 -apple-system,system-ui,"Helvetica Neue",sans-serif;-webkit-font-smoothing:antialiased}
a{color:var(--blue);text-decoration:none}
header{display:flex;align-items:center;justify-content:space-between;height:48px;padding:0 24px;border-bottom:1px solid var(--line);font-size:12px}
header a{color:var(--gray)}
.logo{display:block;width:22px;height:22px}
main{max-width:868px;margin:0 auto;padding:44px 24px;text-align:center}
.icon{display:block;width:84px;height:84px;margin:0 auto 18px;border-radius:23%}
h1{margin:0;font-size:clamp(32px,6vw,48px);line-height:1.1;font-weight:600;overflow-wrap:anywhere}
p{margin:0;overflow-wrap:anywhere}
.summary{margin-top:12px;font-size:21px;line-height:1.38}
.by,.note{margin-top:8px;font-size:14px;color:var(--gray)}
.actions{display:flex;flex-wrap:wrap;gap:16px 26px;align-items:center;justify-content:center;margin:26px 0 12px}
.button{border:0;border-radius:99px;padding:11px 24px;background:var(--blue);color:#fff;font:inherit;line-height:1.18;cursor:pointer}
.shot{display:block;width:100%;margin-top:38px;border-radius:14px;box-shadow:0 0 0 1px var(--line),0 30px 70px -20px #0006}
.on-phone,.phone .on-mac{display:none}.phone .on-phone{display:flex}.phone p.on-phone{display:block}`

type Noodlet = { owner: string, repo: string, folder: string }
type Manifest = { title: string, summary: string, color: string }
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

/** Its manifest as GitHub has it now; undefined when there is no noodlet there. Throws when GitHub cannot say. */
async function manifest(base: string, fetcher: Fetch): Promise<Manifest | undefined> {
  const response = await fetcher(`${base}/noodlet.json`, KEPT)
  if (response.status === 404) return undefined
  if (!response.ok) throw new Error(`GitHub answered ${response.status}`)
  const text = await response.text()
  if (text.length > 65_536) return undefined
  let value: unknown
  try { value = JSON.parse(text) } catch { return undefined }
  if (typeof value !== 'object' || value === null) return undefined
  const { title, summary, color } = value as Record<string, unknown>
  const name = line(title, 200)
  if (!name) return undefined
  return { title: name, summary: line(summary, 300), color: typeof color === 'string' && COLOUR.test(color) ? color : '#2f6d4c' }
}

// Cloudflare keeps GitHub's answers a few minutes, so a page many people open asks GitHub seldom.
const KEPT = { cf: { cacheTtlByStatus: { '200-299': 300, '404': 60 } } } as RequestInit

async function exists(url: string, fetcher: Fetch): Promise<boolean> {
  try { return (await fetcher(url, { method: 'HEAD', ...KEPT })).ok } catch { return false }
}

function document(title: string, head: string, body: string): string {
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
<header><a href="https://usenoodle.app/" aria-label="Noodle"><img class="logo" src="https://usenoodle.app/assets/symbol-noodle.svg" alt=""></a><a href="${APPLET}">Noodle Applet</a></header>
<main>
${body}
</main>
</body>
</html>
`
}

function page(noodlet: Noodlet, about: Manifest, icon: string | undefined, preview: string | undefined, address: string): string {
  const { owner, repo, folder } = noodlet
  const title = escape(about.title), summary = escape(about.summary)
  const description = summary || `A noodlet by ${owner} on GitHub.`
  const picture = escape(preview ?? 'https://usenoodle.app/assets/social-card-applet.jpg')
  const query = `repo=${encodeURIComponent(owner)}/${encodeURIComponent(repo)}` + (folder ? `&folder=${encodeURIComponent(folder)}` : '')
  const source = `https://github.com/${owner}/${repo}` + (folder ? `/tree/HEAD/${path(folder)}` : '')
  const letter = escape([...about.title][0]!.toUpperCase())
  const drawn = `<svg class="icon" viewBox="0 0 84 84" aria-hidden="true"><rect width="84" height="84" fill="${about.color}"/>`
    + `<text x="42" y="57" fill="#fff" font-size="44" font-weight="600" text-anchor="middle">${letter}</text></svg>`
  return document(`${title} - Noodle Applet`, `<meta name="description" content="${description}">
<meta property="og:type" content="website">
<meta property="og:site_name" content="Noodle Applet">
<meta property="og:url" content="${escape(address)}">
<meta property="og:title" content="${title}">
<meta property="og:description" content="${description}">
<meta property="og:image" content="${picture}">
<meta name="twitter:card" content="summary_large_image">
`, `${icon ? `<img class="icon" src="${escape(icon)}" alt="">` : drawn}
<h1>${title}</h1>
${summary ? `<p class="summary">${summary}</p>\n` : ''}<p class="by">By <a href="${escape(source)}" rel="nofollow">${owner}</a> on GitHub</p>
<div class="actions on-mac"><a class="button" href="${escape(`noodlet://install?${query}`)}">Install in Noodle Applet</a><a href="${DOWNLOAD}">Get Noodle Applet</a></div>
<p class="note on-mac">Free. Needs a Mac with macOS 15 or later.</p>
<div class="actions on-phone"><button class="button" id="send" type="button">Send Link to My Mac</button></div>
<p class="note on-phone">Noodlets from GitHub install on a Mac.</p>
${preview ? `<img class="shot" src="${escape(preview)}" alt="">\n` : ''}<script>${SCRIPT}</script>`)
}

const SYMBOL = 'M337.40,277.40 C350.12,276.24 363.21,277.00 376.00,277.00 C398.33,277.00 420.67,277.00 443.00,277.00 C511.00,277.00 579.00,277.00 647.00,277.00 C707.33,277.00 767.67,277.00 828.00,277.00 C860.95,277.00 895.20,274.42 927.90,278.10 C965.52,282.34 1001.73,310.64 1016.99,345.01 C1023.45,359.55 1026.90,375.23 1027.99,391.01 C1029.99,420.03 1028.00,449.91 1028.00,479.00 C1028.00,537.67 1028.00,596.33 1028.00,655.00 C1028.00,698.67 1028.00,742.33 1028.00,786.00 C1028.00,810.72 1029.81,836.28 1026.78,860.78 C1020.07,914.85 971.08,957.00 917.00,957.00 C745.67,957.01 574.33,957.00 403.00,957.00 C385.67,957.00 368.33,957.00 351.00,957.00 C339.40,957.00 327.67,957.66 316.22,955.78 C264.06,947.21 229.49,899.38 226.01,848.99 C225.28,838.44 226.00,827.58 226.00,817.00 C226.00,795.33 226.00,773.67 226.00,752.00 C226.00,687.33 226.00,622.67 226.00,558.00 C226.00,519.33 226.00,480.67 226.00,442.00 C226.00,419.32 224.01,395.55 228.22,373.22 C238.23,320.12 284.68,282.19 337.40,277.40 Z M290.40,850.60 C294.72,878.52 318.54,898.46 346.10,900.90 C362.15,902.31 378.89,901.00 395.00,901.00 C427.00,901.00 459.00,901.00 491.00,901.00 C588.33,901.00 685.67,901.00 783.00,901.00 C817.00,901.00 851.00,901.00 885.00,901.00 C904.63,901.00 925.84,902.32 942.18,889.18 C952.90,880.55 961.90,867.68 963.78,853.78 C964.94,845.11 964.00,835.75 964.00,827.00 C964.00,813.67 964.00,800.33 964.00,787.00 C964.00,712.67 964.00,638.33 964.00,564.00 C964.00,541.67 964.00,519.33 964.00,497.00 C964.00,490.33 964.00,483.67 964.00,477.00 C964.00,474.45 964.77,470.46 963.95,468.05 C963.71,467.35 963.44,466.48 963.22,465.78 C957.19,463.85 949.40,465.00 943.00,465.00 C930.00,465.00 917.00,465.00 904.00,465.00 C860.00,465.00 816.00,465.00 772.00,465.00 C661.67,465.00 551.33,465.00 441.00,465.00 C407.33,465.00 373.67,465.00 340.00,465.00 C330.00,465.00 320.00,465.00 310.00,465.00 C303.28,465.00 296.41,464.59 290.38,466.38 C290.39,552.84 290.00,639.47 290.00,726.00 C290.00,753.33 290.00,780.67 290.00,808.00 C290.00,821.82 288.29,836.95 290.40,850.60 Z M290.78,434.22 C514.40,434.67 738.80,434.92 962.62,434.62 C964.71,429.06 964.00,422.28 964.00,416.00 C964.00,405.89 964.91,395.27 963.78,385.22 C961.55,365.50 946.66,348.66 928.99,341.01 C913.94,334.49 896.03,337.00 880.00,337.00 C849.33,337.00 818.67,337.00 788.00,337.00 C679.00,337.00 570.00,337.00 461.00,337.00 C430.33,337.00 399.67,337.00 369.00,337.00 C349.14,337.00 329.06,335.56 312.40,348.40 C284.99,369.53 290.27,404.01 290.78,434.22 Z M606.40,504.40 C613.14,503.79 619.37,504.39 626.04,504.96 C638.07,505.99 649.87,507.02 661.60,510.40 C699.79,521.39 733.15,545.39 752.97,580.03 C766.98,604.50 772.63,632.36 774.96,660.04 C775.73,669.22 775.00,678.78 775.00,688.00 C775.00,707.00 775.00,726.00 775.00,745.00 C775.00,756.40 772.29,771.93 780.83,781.17 C796.56,798.19 818.65,784.84 837.10,783.10 C867.57,780.23 884.22,817.14 862.69,838.69 C848.17,853.23 824.48,857.16 805.04,859.04 C787.73,860.71 770.15,860.09 753.43,854.57 C724.29,844.97 705.47,818.23 700.22,788.78 C697.48,773.37 698.00,757.64 698.00,742.00 C698.00,721.67 698.00,701.33 698.00,681.00 C698.00,671.53 698.82,661.63 697.78,652.22 C694.51,622.79 676.27,597.12 650.00,584.00 C640.83,579.42 631.32,577.13 621.22,575.78 C607.98,573.99 594.24,575.56 581.40,579.40 C551.37,588.37 528.62,612.94 521.22,643.22 C516.64,661.95 519.00,682.82 519.00,702.00 C519.00,726.33 519.00,750.67 519.00,775.00 C519.00,797.88 524.57,828.78 506.57,846.57 C486.03,866.87 449.69,856.13 442.41,828.59 C439.59,817.93 441.00,805.95 441.00,795.00 C441.00,775.00 441.00,755.00 441.00,735.00 C441.00,717.33 441.00,699.67 441.00,682.00 C441.00,665.87 440.77,650.03 444.21,634.21 C451.08,602.64 467.21,570.41 492.28,549.28 C510.63,533.81 530.66,522.53 553.13,514.13 C570.20,507.75 588.52,506.02 606.40,504.40 Z M355.41,361.41 C369.74,358.53 383.73,366.37 387.19,380.81 C390.21,393.46 381.25,409.56 367.77,411.77 C354.23,414.00 339.33,407.11 336.41,392.59 C333.76,379.37 341.47,364.22 355.41,361.41 Z M440.41,361.41 C454.56,358.57 468.54,367.39 471.39,381.61 C473.47,392.03 468.38,403.78 458.97,408.97 C447.05,415.56 431.79,412.43 424.41,400.59 C415.37,386.10 422.98,364.92 440.41,361.41 Z'

// Its words have a set width, as the font they are drawn in differs from one computer to the next.
export const BUTTON = `<svg xmlns="http://www.w3.org/2000/svg" width="232" height="40" viewBox="0 0 232 40" role="img" aria-label="Install in Noodle Applet">
<rect width="232" height="40" rx="9" fill="#1c1e22"/><rect x=".5" y=".5" width="231" height="39" rx="8.5" fill="none" stroke="#fff" stroke-opacity=".18"/>
<svg x="14" y="10" width="20" height="20" viewBox="204 193 846 846"><path fill="#fff" fill-rule="evenodd" d="${SYMBOL}"/></svg>
<text x="43" y="25" textLength="173" fill="#fff" font-family="-apple-system,system-ui,'Segoe UI','Helvetica Neue',Arial,sans-serif" font-size="15" font-weight="600">Install in Noodle Applet</text>
</svg>
`

async function sha256(text: string): Promise<string> {
  const digest = new Uint8Array(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(text)))
  return `'sha256-${btoa(String.fromCharCode(...digest))}'`
}

async function answer(method: string, status: number, body: string, cache: string, type = 'text/html; charset=utf-8'): Promise<Response> {
  return new Response(method === 'HEAD' ? null : body, {
    status,
    headers: {
      'Content-Type': type,
      'Cache-Control': cache,
      'Content-Security-Policy': [
        "default-src 'none'", `script-src ${await sha256(SCRIPT)}`, `style-src ${type.startsWith('image/') ? "'none'" : await sha256(STYLE)}`,
        `img-src ${RAW} https://usenoodle.app`, "base-uri 'none'", "form-action 'none'", "frame-ancestors 'none'",
      ].join('; '),
      'Referrer-Policy': 'no-referrer',
      'X-Content-Type-Options': 'nosniff',
    },
  })
}

function sorry(method: string, status: number, title: string, text: string): Promise<Response> {
  return answer(method, status, document(title, '', `<h1>${title}</h1>\n<p class="summary">${text}</p>`), status === 404 ? 'public, max-age=60' : 'no-store')
}

export async function handleGet(request: Request, fetcher: Fetch = (url, init) => fetch(url, init)): Promise<Response> {
  const url = new URL(request.url), method = request.method
  const missing = () => sorry(method, 404, 'No Noodlet Here', 'There is no noodlet at this address. Its repo may be private, or it may have moved.')
  if (method !== 'GET' && method !== 'HEAD') return missing()
  if (url.pathname === '/') return Response.redirect(APPLET, 302)
  if (url.pathname === '/button.svg') return answer(method, 200, BUTTON, 'public, max-age=86400', 'image/svg+xml')

  const noodlet = parse(url.pathname)
  if (!noodlet) return missing()
  const { owner, repo, folder } = noodlet
  if (BLOCKED.has(owner.toLowerCase()) || BLOCKED.has(`${owner}/${repo}`.toLowerCase())) return missing()
  const base = `${RAW}/${path(owner, repo, 'HEAD', folder)}`
  let about: Manifest | undefined
  try { about = await manifest(base, fetcher) } catch {
    return sorry(method, 503, 'GitHub Isn’t Answering', 'Try again in a few minutes.')
  }
  if (!about) return missing()
  const [icon, preview] = await Promise.all(['icon.png', 'preview.png'].map(async (name) =>
    await exists(`${base}/${name}`, fetcher) ? `${base}/${name}` : undefined))
  return answer(method, 200, page(noodlet, about, icon, preview, `${url.origin}/github/${path(owner, repo, folder)}`), 'public, max-age=300')
}
