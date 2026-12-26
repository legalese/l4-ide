// Where the language server (WASM) comes from. Release builds set these to
// paths versioned by release; dev builds use the files in static/wasm/.
// index.html preloads wasmUrl, the page loads both, and the service worker
// keeps both for offline use, so all three read them from here.

export const wasmUrl = import.meta.env.VITE_WASM_URL || '/wasm/jl4-core.wasm'
export const wasmJsUrl =
  import.meta.env.VITE_WASM_JS_URL || '/wasm/jl4-core.mjs'
export const wasmVersion = import.meta.env.VITE_WASM_VERSION || 'dev'
