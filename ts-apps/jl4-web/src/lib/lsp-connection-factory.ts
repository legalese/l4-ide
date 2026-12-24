/**
 * Factory for the L4 LSP connection.
 *
 * The language server runs in the browser: jl4-core compiled to WebAssembly,
 * wrapped in MessageTransports so MonacoLanguageClient talks to it like any
 * other server.
 */

import type { MessageTransports } from 'vscode-languageclient'
import { axeyumJsUrl } from './axeyum-location'
import type { AssertionProver } from './wasm/assertion-prover'
import { wasmJsUrl, wasmUrl, wasmVersion } from './wasm-location'

/** Configuration for the LSP connection */
export interface LspConnectionConfig {
  /** URL to fetch the WASM binary */
  wasmUrl: string
  /** URL to fetch the WASM JS FFI glue code */
  wasmJsUrl: string
  /** The release the WASM came from, shown in load errors */
  wasmVersion: string
  /** URL of the solver's JS; empty for an editor that proves nothing */
  axeyumJsUrl: string
}

/** An open LSP connection */
export interface LspConnectionResult {
  /** Message transports for the language client */
  transports: MessageTransports
  /** Proves the #ASSERT at a place, in a build that has a solver */
  prover?: AssertionProver
  /** Cleanup function */
  dispose: () => Promise<void>
}

/**
 * Check if WASM is available and can be used
 */
export function isWasmAvailable(): boolean {
  return (
    typeof WebAssembly !== 'undefined' &&
    typeof WebAssembly.instantiateStreaming === 'function'
  )
}

/**
 * Create the WASM-based LSP connection
 */
export async function createLspConnection(
  config: LspConnectionConfig
): Promise<LspConnectionResult> {
  if (!isWasmAvailable()) {
    throw new Error('WebAssembly is not supported in this browser')
  }

  // Import WASM bridge modules
  const wasm = await import('./wasm/index')
  const { Axeyum, L4WasmBridge, createWasmMessageTransports } = wasm

  // Create and initialize the WASM bridge
  const bridge = new L4WasmBridge(
    config.wasmUrl,
    config.wasmJsUrl,
    config.wasmVersion
  )
  await bridge.initialize()

  // Nothing of the solver is fetched before a reader first rests the pointer
  // on an #ASSERT that needs a proof
  const prover = config.axeyumJsUrl
    ? new wasm.AssertionProver(
        bridge.proves,
        new Axeyum(
          new URL(config.axeyumJsUrl, window.location.href).href,
          () =>
            new Worker(new URL('./wasm/axeyum.worker.ts', import.meta.url), {
              type: 'module',
            })
        )
      )
    : undefined

  // Create MessageTransports that route to the WASM bridge
  const transports = createWasmMessageTransports(bridge)

  console.log('[L4 LSP] WASM connection established')

  return {
    transports,
    prover,
    dispose: async () => {
      transports.reader.dispose()
      transports.writer.dispose()
      prover?.dispose()
      bridge.dispose()
    },
  }
}

/**
 * Get the configuration from the environment
 */
export function getDefaultConfig(): LspConnectionConfig {
  return { wasmUrl, wasmJsUrl, wasmVersion, axeyumJsUrl }
}
