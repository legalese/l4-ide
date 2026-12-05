import type { Handle } from '@sveltejs/kit'
import { wasmUrl } from '$lib/wasm-location'

// Runs when the page shell is prerendered (and in `vite dev`): fills in the
// WASM URL app.html preloads, the same one lsp-connection-factory.ts fetches.
export const handle: Handle = ({ event, resolve }) =>
  resolve(event, {
    transformPageChunk: ({ html }) => html.replace('%l4.wasmUrl%', wasmUrl),
  })
