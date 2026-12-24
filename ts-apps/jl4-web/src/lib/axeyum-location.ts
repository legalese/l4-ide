// Where the solver that proves an #ASSERT comes from: Axeyum, compiled to
// WebAssembly (experiments/axeyum builds it). Unset, as in every release
// build so far, the editor proves nothing and downloads nothing for it.
//
// This is the JS that wasm-bindgen writes; the module is beside it, under the
// name it has there, l4_axeyum_bg.wasm. Both belong in static/axeyum/, which
// the service worker does not download before it is asked for.

export const axeyumJsUrl = import.meta.env.VITE_AXEYUM_JS_URL || ''
