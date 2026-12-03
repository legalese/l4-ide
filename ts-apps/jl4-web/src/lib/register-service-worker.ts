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
  const register = () =>
    navigator.serviceWorker
      .register('/service-worker.js')
      .catch((error) => console.warn(`The editor won't work offline: ${error}`))
  if (document.readyState === 'complete') {
    register()
  } else {
    window.addEventListener('load', register, { once: true })
  }
}
