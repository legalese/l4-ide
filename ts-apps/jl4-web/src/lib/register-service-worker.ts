import { dev } from '$app/environment'

// Registers src/service-worker.ts, which keeps the editor working offline.
// That waits until the page has loaded, so the service worker finds the
// editor's code and the WASM in the HTTP cache instead of downloading them
// again. An editor embedded in another site's page doesn't register it: the
// visitor is reading that page, not using the editor.
export function registerServiceWorker(): void {
  if (dev || !('serviceWorker' in navigator) || window.self !== window.top) {
    return
  }
  const register = () => {
    if (!navigator.serviceWorker.controller) {
      navigator.serviceWorker.addEventListener(
        'controllerchange',
        keepFontStylesheets,
        { once: true }
      )
    }
    navigator.serviceWorker
      .register('/service-worker.js')
      .catch((error) => console.warn(`The editor won't work offline: ${error}`))
  }
  if (document.readyState === 'complete') {
    register()
  } else {
    window.addEventListener('load', register, { once: true })
  }
}

// On a first visit the page loads before the service worker runs, so once it
// takes over, the page asks for its Google Fonts stylesheets again, through
// the service worker, which keeps them. The HTTP cache can't stand in for them
// offline: Google's stylesheets vary with how they're requested, and a service
// worker requests them differently. The font files don't vary, so the HTTP
// cache does serve those.
function keepFontStylesheets() {
  for (const { name } of performance.getEntriesByType('resource')) {
    if (name.startsWith('https://fonts.googleapis.com/')) {
      fetch(name, { mode: 'no-cors' }).catch(() => {})
    }
  }
}
