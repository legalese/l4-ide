<!-- A page for trying the ladder by hand (`npm run dev`): a sample rule with a CONSIDER. -->
<script lang="ts">
  import type { FunDecl } from '@repo/viz-expr'
  import { mockLadderBackendApi } from 'jl4-client-rpc'
  import { L4Connection, LadderModel, LadderView } from '$lib/index.js'

  const leaf = (id: number, unique: number, label: string) => ({
    $type: 'UBoolVar' as const,
    id: { id },
    name: { unique, label },
    value: 'UnknownV' as const,
    canInline: false,
    atomId: `atom-${unique}`,
  })

  const sample: FunDecl = {
    $type: 'FunDecl',
    id: { id: 1 },
    name: { unique: 1, label: 'is entitled to paid sick leave' },
    params: [{ unique: 2, label: 'worker' }],
    body: {
      $type: 'And',
      id: { id: 2 },
      args: [
        leaf(3, 10, 'the worker has served at least 3 months'),
        {
          $type: 'Consider',
          id: { id: 4 },
          scrutinee: "the worker's employment type",
          missing: [],
          arms: [
            {
              id: { id: 5 },
              name: { unique: 20, label: 'employment type is full-time' },
              atomId: 'atom-20',
              guard: { $type: 'Pattern', pattern: 'full-time' },
              binds: [],
              covers: [],
              body: {
                $type: 'TrueE',
                id: { id: 6 },
                name: { unique: 3, label: 'TRUE' },
              },
            },
            {
              id: { id: 7 },
              name: { unique: 21, label: 'employment type is part-time' },
              atomId: 'atom-21',
              guard: { $type: 'Pattern', pattern: 'part-time' },
              binds: [],
              covers: [],
              body: leaf(8, 11, 'the worker works at least 2 days a week'),
            },
            {
              id: { id: 9 },
              name: { unique: 22, label: 'employment type is OTHERWISE' },
              atomId: 'atom-22',
              guard: { $type: 'Otherwise', keyword: 'OTHERWISE' },
              binds: [],
              covers: ['casual', 'intern'],
              body: {
                $type: 'FalseE',
                id: { id: 10 },
                name: { unique: 4, label: 'FALSE' },
              },
            },
          ],
        },
        {
          $type: 'Or',
          id: { id: 11 },
          args: [
            leaf(12, 12, 'the worker has a medical certificate'),
            leaf(13, 13, 'the absence is at most 2 days'),
          ],
        },
      ],
    },
  } as FunDecl

  const model = new LadderModel(sample, {
    l4Connection: new L4Connection(mockLadderBackendApi),
    verDocId: { uri: 'file:///sample.l4', version: 1 },
  })
</script>

<div class="page">
  <LadderView {model} />
</div>

<style>
  .page {
    height: 100vh;
  }
</style>
