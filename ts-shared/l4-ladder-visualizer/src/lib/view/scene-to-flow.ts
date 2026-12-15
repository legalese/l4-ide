/**
 * The adapter from `ladder-core`'s Scene to what Svelte Flow draws.
 *
 * `ladder-core` has already placed everything; this only sorts the scene into two layers:
 *
 *  - NODES, for what the reader works with: every box (leaf, case chip, folded group) and
 *    every call panel. Each node takes its position and size from the layout, so Svelte
 *    Flow never measures anything.
 *  - One WIRE LAYER, drawn behind the nodes: rails, rungs and fan curves, the NOT frames and
 *    bubbles, the lamps, and the free text (headings, connectives, notes).
 *
 * Pure, so it is tested without a browser. Every kind of prim is handled in one exhaustive
 * switch: a kind added to the Scene is a type error here, as it is in `ladder-svg`.
 */
import type {
  ClickAct,
  Flow,
  NodeId,
  Scene,
  ScenePrim,
  State,
  UBoolValue,
} from '@repo/ladder-core'

export type BoxRole = 'leaf' | 'placeholder' | 'head' | 'chip'

export interface BoxData {
  [key: string]: unknown
  id: NodeId
  role: BoxRole
  state: State
  label: string
  /** Set when the layout wrapped the label: its lines, top to bottom. */
  lines?: readonly string[]
  tentative: boolean
  negated: boolean
  act?: ClickAct
}

export interface PanelData {
  [key: string]: unknown
  id: NodeId
  label: string
  /** 0 for the outermost panel; shaded against `levels`. */
  depth: number
  levels: number
  act?: ClickAct
}

export interface FlowNodeOf<T extends string, D> {
  id: string
  type: T
  position: { x: number; y: number }
  width: number
  height: number
  data: D
  draggable: false
  selectable: false
  connectable: false
  zIndex: number
}

export type LadderFlowNode =
  | FlowNodeOf<'box', BoxData>
  | FlowNodeOf<'panel', PanelData>

export interface WirePath {
  d: string
  /** CSS classes: `wire`, the flow (`flow-closed` / `flow-streamer` / `flow-open`), the
   *  state, `rail`, `unfed`, and `made` when the circuit is complete. */
  cls: string
  act?: ClickAct
}

export interface LayerText {
  x: number
  y: number
  text: string
  anchor: 'start' | 'middle'
  tag: string
  size: number
  id?: NodeId
  act?: ClickAct
}

export interface LayerGlyph {
  x: number
  y: number
  kind: 'terminal' | 'inverter' | 'changeover'
  value?: UBoolValue
}

export interface LayerCoil {
  x: number
  y: number
  role: 'green' | 'red'
  lit: boolean
  label: string
}

export interface LayerFrame {
  x: number
  y: number
  w: number
  h: number
  label: string
}

export interface WireLayer {
  paths: WirePath[]
  texts: LayerText[]
  glyphs: LayerGlyph[]
  coils: LayerCoil[]
  frames: LayerFrame[]
}

export interface FlowScene {
  nodes: LadderFlowNode[]
  layer: WireLayer
  width: number
  height: number
  /** The circuit conducts end to end (`Scene.complete`). */
  complete: boolean
  /** Some closure rests on something nobody said (`Scene.provisional`). */
  provisional: boolean
}

export const boxNodeId = (id: NodeId) => `b${id}`
export const panelNodeId = (id: NodeId) => `p${id}`

const r1 = (n: number) => Math.round(n * 10) / 10

function flowClass(flow: Flow | undefined): string {
  return flow ? `flow-${flow}` : ''
}

function exhaustive(x: never): never {
  throw new Error(`scene-to-flow: unhandled prim ${JSON.stringify(x)}`)
}

export function sceneToFlow(scene: Scene): FlowScene {
  const boxes = new Map<NodeId, FlowNodeOf<'box', BoxData>>()
  const order: LadderFlowNode[] = []
  const layer: WireLayer = {
    paths: [],
    texts: [],
    glyphs: [],
    coils: [],
    frames: [],
  }
  const made = scene.complete === true
  // A box's own label is a text prim with its id and no tag; it is emitted after the box.
  const labels: Extract<ScenePrim, { kind: 'text' }>[] = []

  for (const p of scene.prims) {
    switch (p.kind) {
      case 'box': {
        const node: FlowNodeOf<'box', BoxData> = {
          id: boxNodeId(p.id),
          type: 'box',
          position: { x: r1(p.rect.x), y: r1(p.rect.y) },
          width: r1(p.rect.w),
          height: r1(p.rect.h),
          data: {
            id: p.id,
            role: p.role,
            state: p.state,
            label: '',
            tentative: p.tentative === true,
            negated: p.negated === true,
            ...(p.act ? { act: p.act } : {}),
          },
          draggable: false,
          selectable: false,
          connectable: false,
          zIndex: 2,
        }
        boxes.set(p.id, node)
        order.push(node)
        break
      }
      case 'panel':
        order.push({
          id: panelNodeId(p.id),
          type: 'panel',
          position: { x: r1(p.at.x), y: r1(p.at.y) },
          width: r1(p.w),
          height: r1(p.h),
          data: {
            id: p.id,
            label: p.label,
            depth: p.depth,
            levels: scene.panelDepth ?? 1,
          },
          draggable: false,
          selectable: false,
          connectable: false,
          zIndex: 1,
        })
        break
      case 'wire': {
        const d = p.path
          .map((pt, i) => `${i ? 'L' : 'M'}${r1(pt.x)} ${r1(pt.y)}`)
          .join(' ')
        layer.paths.push({
          d,
          cls: [
            'wire',
            flowClass(p.flow),
            `state-${p.state}`,
            p.role === 'rail' ? 'rail' : '',
            p.unfed ? 'unfed' : '',
            made && p.flow === 'closed' ? 'made' : '',
          ]
            .filter(Boolean)
            .join(' '),
          ...(p.act ? { act: p.act } : {}),
        })
        break
      }
      case 'curve':
        layer.paths.push({
          d: `M${r1(p.from.x)} ${r1(p.from.y)} C${r1(p.c1.x)} ${r1(p.c1.y)} ${r1(p.c2.x)} ${r1(p.c2.y)} ${r1(p.to.x)} ${r1(p.to.y)}`,
          cls: [
            'wire',
            flowClass(p.flow),
            `state-${p.state}`,
            made && p.flow === 'closed' ? 'made' : '',
          ]
            .filter(Boolean)
            .join(' '),
          ...(p.act ? { act: p.act } : {}),
        })
        break
      case 'glyph':
        layer.glyphs.push({
          x: r1(p.at.x),
          y: r1(p.at.y),
          kind:
            p.role === 'power-terminal'
              ? 'terminal'
              : p.role === 'inverter'
                ? 'inverter'
                : 'changeover',
          ...(p.value ? { value: p.value } : {}),
        })
        break
      case 'coil':
        layer.coils.push({
          x: r1(p.at.x),
          y: r1(p.at.y),
          role: p.role,
          lit: p.lit,
          label: p.label,
        })
        break
      case 'frame':
        layer.frames.push({
          x: r1(p.rect.x),
          y: r1(p.rect.y),
          w: r1(p.rect.w),
          h: r1(p.rect.h),
          label: p.label,
        })
        break
      case 'text':
        if (p.tag === undefined && p.id !== undefined) labels.push(p)
        else if (p.tag === 'caret') {
          // the ▸ of a folded group is part of its box
        } else
          layer.texts.push({
            x: r1(p.at.x),
            y: r1(p.at.y),
            text: p.text,
            anchor: p.anchor,
            tag: p.tag ?? 'plain',
            size: p.size ?? 14,
            ...(p.id !== undefined ? { id: p.id } : {}),
            ...(p.act ? { act: p.act } : {}),
          })
        break
      default:
        exhaustive(p)
    }
  }

  for (const t of labels) {
    const box = boxes.get(t.id!)
    if (box) {
      box.data.label = t.text
      if (t.lines) box.data.lines = t.lines
    } else
      layer.texts.push({
        x: r1(t.at.x),
        y: r1(t.at.y),
        text: t.text,
        anchor: t.anchor,
        tag: 'plain',
        size: t.size ?? 14,
        id: t.id!,
      })
  }

  return {
    nodes: order,
    layer,
    width: scene.size.w,
    height: scene.size.h,
    complete: made,
    provisional: scene.provisional === true,
  }
}
