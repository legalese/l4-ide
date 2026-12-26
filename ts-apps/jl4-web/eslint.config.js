import { config } from '@repo/eslint-config/svelte'

export default [
  ...config,
  {
    ignores: [
      'static/wasm/**/*.mjs', // Exclude auto-generated WASM FFI glue code (from GHC WASM build), also under static/wasm/<release>/
      'static/axeyum/**', // The solver behind proofs, built by wasm-bindgen
    ],
  },
]
