import { sveltekit } from '@sveltejs/kit/vite'
import tailwindcss from '@tailwindcss/vite'
import { defineConfig } from 'vitest/config'

export default defineConfig({
  plugins: [tailwindcss(), sveltekit()],
  ssr: {
    noExternal: ['@xyflow/svelte'],
  },
  // Rune tests (*.svelte.test.ts) need Svelte's client build, where $effect runs.
  resolve: process.env.VITEST ? { conditions: ['browser'] } : undefined,
  test: {
    include: ['src/**/*.test.ts'],
    // An absolute glob: a relative `**` does not cross a folder whose name starts with a dot.
    testTransformMode: {
      web: [`${import.meta.dirname}/src/**/*.svelte.test.ts`],
    },
  },
})
