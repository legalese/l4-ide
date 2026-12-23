// A worker that runs out of memory on its first call.
import { parentPort } from 'node:worker_threads'

parentPort!.on('message', () => {
  const kept: number[][] = []
  for (;;) kept.push(new Array<number>(1_000_000).fill(1))
})
