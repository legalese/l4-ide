/// <reference types="@sveltejs/kit" />
/// <reference no-default-lib="true"/>
/// <reference lib="esnext" />
/// <reference lib="webworker" />

// Keeps the editor working offline, which also lets it install as an app.
//
// Each build gets its own cache holding everything the editor loads: the page,
// its code, the language server (WASM) and the icons.
// - The page comes from the network first, so a reload online opens the
//   newest release. Offline, or when the network doesn't answer in time, the
//   cached page opens instead.
// - The other cached files have content-hashed or release-versioned URLs, so
//   they come from the cache without asking the network.
// - The editor's web workers are content-hashed too, but missing from
//   $service-worker's list of files, so every file under _app/immutable/ is
//   also cached the first time it loads. On the first visit, before the
//   service worker runs, the workers land in the HTTP cache, which still has
//   them for the first offline start.
// - The solver behind proofs, where this build has one, is large and most
//   visits never ask it, so it too is cached the first time it loads.
// - The Google Fonts the page uses are kept in a cache of their own, which
//   outlives builds: font files (their URLs never change) come from it, and
//   stylesheets come from it while a fresh copy is fetched for next time.
// - Everything else (shared programs, the docs, Turnstile) goes to the
//   network as before.

import { base, build, files, version } from '$service-worker'
import { wasmJsUrl, wasmUrl } from '$lib/wasm-location'

const sw = self as unknown as ServiceWorkerGlobalScope

const CACHE_PREFIX = 'l4-editor-'
const CACHE = `${CACHE_PREFIX}${version}`
const FONTS = `${CACHE_PREFIX}fonts`
const FONT_STYLESHEETS = 'https://fonts.googleapis.com'
const FONT_FILES = 'https://fonts.gstatic.com'
const PAGE = `${base}/`
const IMMUTABLE = `${sw.location.origin}${base}/_app/immutable/`
const SOLVER = `${base}/axeyum/`
const ASSETS = [
  ...build,
  ...files.filter((file) => !file.startsWith(SOLVER)),
  wasmUrl,
  wasmJsUrl,
]
// Matched without the query string, which only some loaders add
const CACHED = new Set(ASSETS.map((asset) => withoutQuery(asset)))

// Online, a page that takes longer than this opens from the cache
const PAGE_TIMEOUT_MS = 4000

sw.addEventListener('install', (event) => {
  event.waitUntil(fillCache().then(() => sw.skipWaiting()))
})

sw.addEventListener('activate', (event) => {
  event.waitUntil(
    caches
      .keys()
      .then((keys) =>
        Promise.all(
          keys
            .filter(
              (key) =>
                key.startsWith(CACHE_PREFIX) && key !== CACHE && key !== FONTS
            )
            .map((key) => caches.delete(key))
        )
      )
      .then(() => sw.clients.claim())
  )
})

sw.addEventListener('fetch', (event) => {
  const { request } = event
  if (request.method !== 'GET') return
  const url = withoutQuery(request.url)
  if (request.mode === 'navigate' && url === withoutQuery(PAGE)) {
    event.respondWith(openPage(request))
  } else if (CACHED.has(url) || keptWhenLoaded(url)) {
    event.respondWith(fromCache(event, keptWhenLoaded(url)))
  } else if (url.startsWith(FONT_STYLESHEETS) || url.startsWith(FONT_FILES)) {
    event.respondWith(fromFontCache(event, url.startsWith(FONT_STYLESHEETS)))
  }
})

// Cached the first time it loads, whether or not the install did that already
function keptWhenLoaded(url: string): boolean {
  return (
    url.startsWith(IMMUTABLE) || url.startsWith(sw.location.origin + SOLVER)
  )
}

function withoutQuery(url: string): string {
  const { origin, pathname } = new URL(url, sw.location.href)
  return origin + pathname
}

async function fillCache(): Promise<void> {
  // Just after a release, the CDN can still serve the previous release's page
  // for a moment. Cached with this build's files, that page wouldn't open
  // offline, so it's refused: the install fails and the browser tries again on
  // a later visit. The page preloads the WASM, whose URL names the release.
  const page = await fetch(PAGE, { cache: 'no-cache' })
  if (!page.ok || !(await page.clone().text()).includes(wasmUrl)) {
    throw new Error(`${PAGE} is not the page of build ${version}`)
  }
  const cache = await caches.open(CACHE)
  await cache.put(PAGE, page)
  await cache.addAll(ASSETS)
}

async function fromCache(
  event: FetchEvent,
  keepAfterFetch: boolean
): Promise<Response> {
  const cache = await caches.open(CACHE)
  const cached = await cache.match(event.request, { ignoreSearch: true })
  if (cached) return cached
  const response = await fetch(event.request)
  if (keepAfterFetch && response.ok) {
    event.waitUntil(cache.put(event.request, response.clone()))
  }
  return response
}

// Stylesheets load without CORS, so their responses are opaque: kept as they
// are, since the page can't tell a failed one from a good one either
async function fromFontCache(
  event: FetchEvent,
  refresh: boolean
): Promise<Response> {
  const cache = await caches.open(FONTS)
  const cached = await cache.match(event.request)
  const fetchAndKeep = () =>
    fetch(event.request).then((response) => {
      if (response.ok || response.type === 'opaque') {
        event.waitUntil(cache.put(event.request, response.clone()))
      }
      return response
    })
  if (!cached) return fetchAndKeep()
  if (refresh) event.waitUntil(fetchAndKeep().catch(() => {}))
  return cached
}

// The cached page is never replaced by a newer one from the network: it has
// to match the files cached with it. The next build's service worker caches
// the next page.
async function openPage(request: Request): Promise<Response> {
  const network = fetch(request)
  const cached = await caches.match(PAGE, { cacheName: CACHE })
  if (!cached) return network
  network.catch(() => {})
  const timeout = new Promise<undefined>((resolve) =>
    setTimeout(resolve, PAGE_TIMEOUT_MS)
  )
  try {
    return (await Promise.race([network, timeout])) ?? cached
  } catch {
    return cached
  }
}
