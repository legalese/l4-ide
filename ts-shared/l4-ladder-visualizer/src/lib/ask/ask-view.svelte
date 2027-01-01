<!--
  The Ask tab: the rule's inputs, one at a time, in the order that settles the rule
  soonest, until it is decided. Each is asked by its type (`value-editor.svelte`), as a
  form that grows downwards: the answered questions stand above the one asked, each with
  Change, and the result comes where the next question would have. A changed answer's
  question is asked where that answer stood. Below, empty boxes stand for the other
  questions that still matter, five at most. A box is answered Yes or No (Y and N), and a
  CONSIDER no input decides by its cases (1 to 9; with ten or more, no keys). An input
  that is a yes or no is answered the same way, with Unsure (U) too for a MAYBE of one,
  and so is one that is a case (1 to 9), where a case with fields opens them to be filled
  in first. A rule that works out a value, not yes or no, ends with the value; it has no
  decision graph to show the answers on. A question about an input says what the input is,
  as its `@desc` does. While the next step is worked out, what is shown stays, its form
  and buttons disabled, with a bar moving along the card's top edge. One press answers one
  question: a repeating key answers nothing, and neither does Enter or a click in the
  moment after a new card appears.
-->
<script lang="ts">
  import { tick } from 'svelte'
  import { slide } from 'svelte/transition'
  import type { UBoolValue } from '@repo/ladder-core'
  import {
    AskModel,
    answerText,
    caseOptions,
    choiceOptions,
    comingBoxes,
    noneText,
    numberKey,
    valueText,
    yesNoOptions,
    type AskAnswer,
    type AskQuestion,
    type AskState,
    type AskStep,
    type CaseOption,
  } from './ask-model.js'
  import { followAsk } from './follow.svelte.js'
  import ValueEditor from './value-editor.svelte'

  interface Props {
    model: AskModel
    /** The rule, as its `@export` text describes it, or its name. */
    title: string
    /** The parameters' `@desc`, saying who or what the questions are about: each shown with
     *  the questions about its input. */
    params?: { name: string; desc: string }[]
    /** Open the ladder with these answers. */
    onshowladder?: (answers: Map<string, UBoolValue>) => void
  }
  let { model, title, params = [], onshowladder }: Props = $props()

  /** The `@desc` of the input a question is about: of the input itself, or, for one of its
   *  fields, of the input it is read from. */
  function about(q: AskQuestion) {
    if (q.kind !== 'input') return undefined
    const bare = (n: string) => n.replaceAll('`', '').trim()
    const p = params.find((x) => bare(x.name) === bare(q.path[0] ?? ''))
    return p && { name: bare(p.name), desc: p.desc, field: q.path.length > 1 }
  }

  let card: HTMLElement | undefined = $state()

  const ask = followAsk(() => model)
  /** Whether the next step is being worked out. */
  const busy = $derived(ask.state.kind === 'loading')
  /** The last state worked out, of this model, with the answers it was worked out for. */
  let seen:
    | { model: AskModel; state: AskState; steps: readonly AskStep[] }
    | undefined
  /** What is shown: while the next step is worked out, what was there before, so that the
   *  card stays, disabled, and its question moves up to the answers only when the next one
   *  is there; before anything is worked out, the loading state. */
  const view = $derived.by(() => {
    const live = { model, state: ask.state, steps: ask.steps }
    if (live.state.kind !== 'loading') return (seen = live)
    return seen?.model === model ? seen : live
  })
  const s = $derived(view.state)
  const steps = $derived(view.steps)
  /** How many answers stand above the card: all but those given after the answer whose
   *  question is asked again. */
  const above = $derived(s.kind === 'asking' ? s.number - 1 : steps.length)

  /** The questions still to come, after the one asked. */
  const coming = $derived(comingBoxes(s.kind === 'asking' ? s.others : 0))

  /** How long a box takes to go. */
  const leaving = () =>
    window.matchMedia('(prefers-reduced-motion: reduce)').matches ? 0 : 200

  /** The case picked whose fields are being filled in, of which question. */
  let opened: { key: string; name: string } | undefined = $state.raw()

  /** How long after a new card appears a press that does not say which answer it means
   *  answers nothing: Enter, Space on a button, or a click of the mouse, which press whatever
   *  has the focus or lies under the pointer. A second Enter or a double click was meant for
   *  the card before, and replies come faster than a finger lifts. A question's key names its
   *  answer, so it has no pause, and typing into the card ends it. It is not shown. */
  const NEW_CARD_PAUSE_MS = 300
  /** Which card is shown; the fields of a case, once opened, are a new one. */
  const shownCard = $derived(
    s.kind === 'asking'
      ? `${s.number} ${s.question.key} ${opened?.name ?? ''}`
      : s.kind
  )
  let shownAt = 0
  $effect(() => {
    void shownCard
    shownAt = performance.now()
  })
  /** By the time of the event itself, so that a press made before the card was drawn, and
   *  handled after, as when the page freezes, is not let through. */
  const justShown = (e: Event) => e.timeStamp - shownAt < NEW_CARD_PAUSE_MS
  const oninput = () => (shownAt = -Infinity)

  /** A mouse's click on a button, before the button has it. A click made by a key has no
   *  `detail`: `onkeydown` has seen to it. */
  function onclickcapture(e: MouseEvent) {
    if (e.detail === 0 || !justShown(e)) return
    if (!(e.target as Element).closest('button')) return
    e.preventDefault()
    e.stopPropagation()
  }

  /** The key that last pressed a button for the card, so that holding it does not go on to
   *  type into the field it opens. */
  let shortcut: string | undefined

  /** Whether a field may take the focus as it is drawn: not from somebody typing elsewhere,
   *  as in the editor beside the Interview, when an edit draws the question again. */
  const focusIsFree = () =>
    // not where somebody is typing in another frame, as VS Code's editor is
    document.hasFocus() &&
    (document.activeElement === null ||
      document.activeElement === document.body ||
      !!root?.contains(document.activeElement))

  /** The first question has the focus once it is worked out, as each next one does. */
  let started = false
  $effect(() => {
    if (started || busy) return
    started = true
    void focusCard(true)
  })

  /** Focus what the card is answered or ended with: the button marked for it (an ending's
   *  Start again), else its first field or button. Somebody who has gone to type elsewhere
   *  keeps the focus, except as the Interview is opened. */
  async function focusCard(opening = false) {
    await tick()
    const first =
      card?.querySelector<HTMLElement>('[data-focus]') ??
      card?.querySelector<HTMLElement>('input, select, textarea, button')
    if (opening || focusIsFree()) first?.focus({ preventScroll: true })
    reveal()
  }

  let stage: HTMLElement | undefined = $state()

  /** Bring the card into view in the Interview's own scrolling box. Not `scrollIntoView`,
   *  which would move the page around it too. A card taller than the box shows its top. */
  function reveal() {
    if (!root || !stage) return
    const box = root.getBoundingClientRect()
    const at = stage.getBoundingClientRect()
    const top = at.top - box.top - 12
    const bottom = at.bottom - box.bottom + 16
    const by = top < 0 ? top : Math.max(0, Math.min(top, bottom))
    if (by === 0) return
    const still = window.matchMedia('(prefers-reduced-motion: reduce)').matches
    root.scrollBy({ top: by, behavior: still ? 'auto' : 'smooth' })
  }

  async function give(a: AskAnswer) {
    opened = undefined
    await model.answer(a)
    void focusCard()
  }

  function skip() {
    opened = undefined
    model.skip()
    void focusCard()
  }

  type Button = {
    text: string
    value: unknown
    key?: string
    opens?: CaseOption['opens']
  }

  /** Answer with a button's value, or open the fields of its case. */
  async function press(q: AskQuestion, b: Button) {
    if (!b.opens) return give(b.value)
    if (opened?.key !== q.key || opened.name !== b.text) draft = undefined
    opened = { key: q.key, name: b.text }
    await tick()
    card
      ?.querySelector<HTMLElement>('form :is(input, select, textarea, button)')
      ?.focus({ preventScroll: true })
    reveal()
  }

  /** Start again, or try again: the focus goes on to the question that comes. */
  async function begin(again: () => Promise<void>) {
    await again()
    void focusCard()
  }

  /** The value typed into a question's fields, while it is asked. */
  // raw: $state would wrap a list or a record in a proxy, which VS Code cannot post to the
  // extension ("could not be cloned")
  let draft: unknown = $state.raw(undefined)

  /** The answers a box, a CONSIDER's cases, or an input that is a yes or no or a case are
   *  given with, in order, with their keys. Any other input is answered in a form, by its
   *  type. */
  function buttons(q: AskQuestion): Button[] | undefined {
    if (q.kind === 'box')
      return [
        { text: 'Yes', value: true, key: 'y' },
        { text: 'No', value: false, key: 'n' },
      ]
    if (q.kind === 'choice')
      return choiceOptions(q).map((text, i, all) => ({
        text,
        value: i,
        key: numberKey(i, all.length),
      }))
    const cases = caseOptions(q.type)
    if (cases)
      return cases.map((c, i) => ({ ...c, key: numberKey(i, cases.length) }))
    return yesNoOptions(q.type)?.map((o) => ({
      ...o,
      key: o.text[0].toLowerCase(),
    }))
  }

  let root: HTMLElement | undefined = $state()

  /** A question's key (Y, N, U, or a choice's number) answers it: pressed in the Interview, or
   *  where nothing has the focus, as after a click on the page, but not in a field, and not in
   *  anything else on the page, such as an editor beside it. */
  function onkeydown(e: KeyboardEvent) {
    if (e.defaultPrevented || e.metaKey || e.ctrlKey || e.altKey) return
    if (!e.repeat) shortcut = undefined
    const target = e.target as HTMLElement
    if (target !== document.body && !root?.contains(target)) return
    // hidden, as the web editor keeps it while another view shows
    if (!root?.getClientRects().length) return
    // Enter, and Space on a button, would press what has the focus: not from a key held down,
    // nor in the moment after a new card appears
    const presses =
      (e.key === 'Enter' && !(target instanceof HTMLTextAreaElement)) ||
      (e.key === ' ' && target instanceof HTMLButtonElement)
    if (
      (presses && (e.repeat || justShown(e))) ||
      (e.repeat && e.key === shortcut)
    ) {
      e.preventDefault()
      return
    }
    if (e.repeat || busy || s.kind !== 'asking') return
    // a dropdown does not send its form on Enter, as a field does
    if (e.key === 'Enter' && target instanceof HTMLSelectElement) {
      if (target.form && draft !== undefined) {
        e.preventDefault()
        void give(draft)
      }
      return
    }
    // a form holds fields, and buttons of theirs, as an opened case's does
    if (
      target.closest(
        '.answered, form, input, select, textarea, [contenteditable]'
      )
    )
      return
    const q = s.question
    const k = e.key.toLowerCase()
    const hit = buttons(q)?.find((b) => b.key === k)
    if (hit) {
      e.preventDefault()
      shortcut = e.key
      void press(q, hit)
    }
  }

  const plural = (n: number, one: string, many: string) =>
    `${n} ${n === 1 ? one : many}`

  /** A record, or a case with fields: an object of values by name. */
  const isFields = (v: unknown): v is Record<string, unknown> =>
    typeof v === 'object' && v !== null && !Array.isArray(v)

  /** A value with parts: shown field by field, or item by item, not on one line. */
  const hasParts = (v: unknown): boolean =>
    isFields(v) || (Array.isArray(v) && v.some(isFields))

  /** A value short enough to read as a heading. */
  const isShort = (text: string): boolean =>
    text.length <= 60 && !text.includes('\n')
</script>

<!-- The end of an Interview: what decided it, and beside it what to do next. The decision graph
     only for a rule that has one: one that answers yes or no. -->
{#snippet ending(why: string, graph: boolean, restart = true)}
  <div class="ending">
    <p class="why">{why}</p>
    <div class="row">
      {#if graph && onshowladder}
        <!-- as the Exports tab shows it (the webview's tool-card.svelte): an icon and a word,
             without a border -->
        <button
          type="button"
          class="lens"
          onclick={() => onshowladder(model.answersForLadder())}
        >
          <svg viewBox="0 0 12 12" width="14" height="14" aria-hidden="true">
            <path
              d="M2 6h3.5M10 3.8H7.3a1.8 1.8 0 0 0-1.8 1.8v.8a1.8 1.8 0 0 0 1.8 1.8H10"
            />
            <g class="dots">
              <circle cx="2" cy="6" r="1.4" />
              <circle cx="10" cy="3.8" r="1.4" />
              <circle cx="10" cy="8.2" r="1.4" />
            </g>
          </svg>
          Decision graph
        </button>
      {/if}
      {#if restart}
        <button
          type="button"
          data-focus
          onclick={() => begin(() => model.restart())}>Start again</button
        >
      {/if}
    </div>
  </div>
{/snippet}

{#snippet shown(v: unknown)}
  {#if isFields(v)}
    <dl class="fields">
      {#each Object.entries(v) as [name, x] (name)}
        <dt>{name}</dt>
        <dd>{@render shown(x)}</dd>
      {/each}
    </dl>
  {:else if Array.isArray(v) && v.some(isFields)}
    <ol class="items">
      {#each v as x, i (i)}
        <li>{@render shown(x)}</li>
      {/each}
    </ol>
  {:else}
    {valueText(v)}
  {/if}
{/snippet}

<!-- The answered questions, quieter than the card -->
{#snippet answers(list: readonly AskStep[], name: string)}
  {#if list.length}
    <ul class="answered" aria-label={name}>
      {#each list as step (step.question.key)}
        <li>
          <span>{step.question.label} · <b>{answerText(step)}</b></span>
          <button
            type="button"
            class="edit"
            title="Change"
            aria-label="Change {step.question.label}"
            onclick={async () => {
              opened = undefined
              await model.change(step.question.key)
              void focusCard()
            }}
          >
            <!-- a pencil, drawn as the list's bin is (value-editor.svelte) -->
            <svg viewBox="0 0 16 16" width="16" height="16" aria-hidden="true">
              <path d="M10.5 2.5l3 3L6 13H3v-3zM9 4l3 3" />
            </svg>
          </button>
        </li>
      {/each}
    </ul>
  {/if}
{/snippet}

<!-- svelte-ignore a11y_no_static_element_interactions -->
<svelte:window {onkeydown} />

<div class="l4-ask" bind:this={root} {onclickcapture}>
  <div class="column">
    <header>
      <div class="heading">
        <h1>{title}</h1>
      </div>
      <span
        class="pill"
        class:yes={(s.kind === 'decided' && s.holds) || s.kind === 'result'}
        class:no={s.kind === 'decided' && !s.holds}
        role="status"
        aria-live="polite"
      >
        {#if s.kind === 'decided'}
          {s.holds ? 'Holds' : 'Does not hold'}
        {:else if s.kind === 'result'}
          Decided
        {:else if s.kind === 'refused'}
          Refused
        {:else if s.kind === 'declined' || s.kind === 'stops' || s.kind === 'fails'}
          No answer
        {:else}
          Not decided
        {/if}
      </span>
    </header>

    {@render answers(steps.slice(0, above), 'Answered')}

    <!-- while the next step is worked out the card stays, its form and buttons disabled, and
         a bar moves along its top edge; both only once it takes a moment, so that a quick
         reply does not flash them -->
    <div class="stage" class:busy aria-busy={busy} bind:this={stage} {oninput}>
      {#if busy}<span class="bar" aria-hidden="true"></span>{/if}
      <fieldset disabled={busy}>
        {#if s.kind === 'loading'}
          <section class="card" bind:this={card} role="status">
            <p class="working">Working out the first question…</p>
          </section>
        {:else if s.kind === 'asking'}
          {@const q = s.question}
          {@const bs = buttons(q)}
          {@const d = about(q)}
          <section
            class="card"
            bind:this={card}
            aria-label="Question {s.number}"
          >
            <p class="number">Question {s.number}</p>
            <p class="question">{q.label}</p>
            {#if d}
              <!-- a field's question: the input it is a field of -->
              <p class="desc">
                {#if d.field}<i>{d.name}</i>:{' '}{/if}{d.desc}
              </p>
            {/if}
            {#key q.key}
              {#if bs}
                <div class="row" role="group" aria-label={q.label}>
                  {#each bs as b, i (i)}
                    <button
                      type="button"
                      aria-pressed={b.opens
                        ? opened?.key === q.key && opened.name === b.text
                        : undefined}
                      onclick={() => press(q, b)}
                      >{b.text}{#if b.key}
                        <kbd>{b.key.toUpperCase()}</kbd>{/if}</button
                    >
                  {/each}
                  <button type="button" class="link" onclick={skip}
                    >Skip for now</button
                  >
                </div>
                {@const picked = bs.find(
                  (b) => opened?.key === q.key && b.text === opened.name
                )}
                {#if picked?.opens}
                  <!-- a case with fields: there is something to fill in before Answer -->
                  <form
                    class="row case"
                    onsubmit={(e) => {
                      e.preventDefault()
                      if (draft !== undefined) void give(draft)
                    }}
                  >
                    {#key picked.text}
                      <ValueEditor
                        type={picked.opens}
                        label={picked.text}
                        autofocus={focusIsFree()}
                        nested
                        onvalue={(v) =>
                          (draft =
                            v === undefined ? undefined : { [picked.text]: v })}
                      />
                    {/key}
                    <button
                      type="submit"
                      class="primary"
                      disabled={draft === undefined}>Answer</button
                    >
                  </form>
                {/if}
              {:else if q.kind === 'input'}
                <!-- a MAYBE has a None button beside its value -->
                {@const t = q.type}
                {@const none = t.kind === 'maybe'}
                <form
                  class="row"
                  onsubmit={(e) => {
                    e.preventDefault()
                    if (draft !== undefined) void give(draft)
                  }}
                >
                  <ValueEditor
                    type={none && t.kind === 'maybe' ? t.of : t}
                    label={q.label}
                    autofocus={focusIsFree()}
                    onvalue={(v) => (draft = v)}
                  />
                  <button
                    type="submit"
                    class="primary"
                    disabled={draft === undefined}>Answer</button
                  >
                  {#if none}
                    <button type="button" onclick={() => give(null)}
                      >{noneText(t)}</button
                    >
                  {/if}
                  <button type="button" class="link" onclick={skip}
                    >Skip for now</button
                  >
                </form>
              {/if}
            {/key}
            <p class="why">
              {#if s.wasSkipped}
                You skipped this earlier; nothing else is left to ask.
              {:else if s.others === 0}
                Nothing else is left to ask.
              {:else if s.estimate}
                {plural(
                  s.others,
                  'other question may still matter',
                  'other questions may still matter'
                )}.
              {:else}
                {plural(
                  s.others,
                  'other question still matters',
                  'other questions still matter'
                )}.
              {/if}
            </p>
          </section>
        {:else if s.kind === 'decided'}
          <section
            class="card"
            class:yes={s.holds}
            class:no={!s.holds}
            bind:this={card}
          >
            <p class="question">
              {s.holds ? 'The rule holds' : 'The rule does not hold'}
            </p>
            <!-- only a rule that answers yes or no is decided so, and has a decision graph -->
            {@render ending(
              `Decided after ${plural(steps.length, 'answer', 'answers')}.`,
              true
            )}
          </section>
        {:else if s.kind === 'result'}
          {@const text = valueText(s.value)}
          <!-- a value worked out is green, like a rule that holds -->
          <section class="card yes" bind:this={card}>
            <p class="number">The answer</p>
            {#if hasParts(s.value)}
              <div class="answer">{@render shown(s.value)}</div>
            {:else if isShort(text)}
              <p class="question">{text}</p>
            {:else}
              <p class="answer long">{text}</p>
            {/if}
            {@render ending(
              `Decided after ${plural(steps.length, 'answer', 'answers')}.`,
              false
            )}
          </section>
        {:else if s.kind === 'fails'}
          <section class="card" bind:this={card}>
            <p class="question">
              The rule cannot be worked out with these answers
            </p>
            {@render ending(s.message, false)}
          </section>
        {:else if s.kind === 'refused'}
          <section class="card" bind:this={card}>
            <p class="number">The rule refuses to answer</p>
            {#if isShort(s.reason)}
              <p class="question">{s.reason}</p>
            {:else}
              <p class="answer long">{s.reason}</p>
            {/if}
            {@render ending(
              `Reached after ${plural(steps.length, 'answer', 'answers')}.`,
              false
            )}
          </section>
        {:else if s.kind === 'stops'}
          <section class="card" bind:this={card}>
            <p class="question">The rule has no answer for this case</p>
            <!-- a rule that works out a value says why it fails instead -->
            {@render ending(
              `Evaluation stops where the rule considers ${s.label}: it has no branch for ${s.missing.join(' or ')}.`,
              true
            )}
          </section>
        {:else if s.kind === 'declined'}
          <section class="card">
            <p class="question">This rule is not answered here</p>
            <p class="why">{s.sentence}</p>
          </section>
        {:else if s.kind === 'stuck'}
          <section class="card">
            <p class="question">Not decided</p>
            {@render ending(
              s.graph
                ? 'What is left cannot be asked here. Show the decision graph to see which parts are still open.'
                : 'The rule reads something that no input gives, so it cannot be worked out here.',
              s.graph
            )}
          </section>
        {:else if s.kind === 'error'}
          <section class="card">
            <p class="question">The next question could not be worked out</p>
            <p class="why">{s.message}</p>
            <div class="row retry">
              <button type="button" onclick={() => begin(() => model.refresh())}
                >Try again</button
              >
            </div>
          </section>
        {/if}
      </fieldset>
    </div>

    {@render answers(steps.slice(above), 'Answered later')}

    <!-- the questions still to come, for the eye only: the card says how many in words. Still,
         not shimmering, as nothing is being fetched; each fainter than the one above -->
    <div class="coming" aria-hidden="true">
      {#each Array.from({ length: coming.boxes }, (_, i) => i) as i (i)}
        <div
          class="box"
          class:estimate={s.kind === 'asking' && s.estimate}
          style:opacity={1 - i * 0.2}
          out:slide={{ duration: leaving() }}
        >
          <span></span><span></span>
        </div>
      {/each}
      {#if coming.more}<p>and {coming.more} more</p>{/if}
    </div>
  </div>
</div>

<style>
  .l4-ask {
    /* the theme's light or dark, so native controls (a date field's calendar icon and
       picker, a list's menu) match it, as in the decision graph */
    color-scheme: light;
    --ask-bg: var(--vscode-editor-background, #ffffff);
    --ask-ink: var(--vscode-editor-foreground, #1f2328);
    --ask-muted: var(--vscode-descriptionForeground, #6e7781);
    --ask-line: color-mix(in srgb, var(--ask-ink) 18%, var(--ask-bg));
    --ask-yes: var(--vscode-testing-iconPassed, #1a7f37);
    --ask-no: var(--vscode-testing-iconFailed, #c0392b);
    /* a focused control is marked in the text's colour, as the sidebar's fields are */
    --ask-focus: var(--vscode-foreground, currentColor);
    /* Legalese's primary, as the webview's Deploy and Submit: crimson, whatever the theme */
    --ask-primary: #c8376a;
    --ask-primary-hover: #d94d7e;

    height: 100%;
    overflow: auto;
    padding: 18px 16px 24px;
    box-sizing: border-box;
    font-family: var(--vscode-font-family, system-ui, sans-serif);
    font-size: 13px;
    /* room between lines, for reading; headings keep theirs closer */
    line-height: 1.5;
    color: var(--ask-ink);
    background: var(--ask-bg);
  }
  :global(body.vscode-dark) .l4-ask,
  :global(body.vscode-high-contrast:not(.vscode-high-contrast-light)) .l4-ask {
    color-scheme: dark;
  }
  :global(body.vscode-high-contrast) .l4-ask {
    --ask-bar: color-mix(in srgb, var(--ask-ink) 40%, var(--ask-bg));
  }
  .column {
    max-width: 580px;
    margin: 0 auto;
    display: grid;
    gap: 14px;
  }
  header {
    display: flex;
    flex-wrap: wrap;
    gap: 10px 16px;
    align-items: center;
    justify-content: space-between;
  }
  h1 {
    margin: 0;
    font-size: 16px;
    font-weight: 600;
    line-height: 1.35;
  }
  .desc {
    margin: -8px 0 12px !important;
    color: var(--ask-muted);
  }
  .pill {
    display: inline-flex;
    gap: 8px;
    align-items: baseline;
    border-radius: 99px;
    padding: 6px 12px;
    font-weight: 600;
    background: color-mix(in srgb, var(--ask-ink) 8%, var(--ask-bg));
  }
  .pill.yes {
    color: var(--ask-yes);
    background: color-mix(in srgb, var(--ask-yes) 14%, var(--ask-bg));
  }
  .pill.no {
    color: var(--ask-no);
    background: color-mix(in srgb, var(--ask-no) 12%, var(--ask-bg));
  }
  .card {
    border: 1px solid var(--ask-line);
    border-radius: 8px;
    padding: 14px 16px;
  }
  .card.yes {
    border-color: var(--ask-yes);
  }
  /* while the next step is worked out: the card dims and a bar sweeps along its top edge,
     as VS Code's progress bar does; both after a moment */
  .stage {
    position: relative;
    border-radius: 8px;
    overflow: hidden;
  }
  fieldset {
    margin: 0;
    padding: 0;
    border: 0;
    min-width: 0;
  }
  .busy .card {
    opacity: 0.6;
    transition: opacity 0.2s ease-out 0.15s;
  }
  /* the card is dimmed as a whole: its buttons are not dimmed again */
  .busy button:disabled {
    opacity: 1;
  }
  .bar {
    position: absolute;
    inset: 0 0 auto;
    height: 2px;
    z-index: 1;
    animation: appear 0.2s ease-out 0.15s both;
  }
  .bar::after {
    content: '';
    position: absolute;
    top: 0;
    bottom: 0;
    left: -40%;
    width: 40%;
    background: var(--vscode-progressBar-background, var(--ask-primary));
    animation: sweep 1.2s ease-in-out infinite;
  }
  @keyframes sweep {
    to {
      left: 100%;
    }
  }
  .working {
    color: var(--ask-muted);
    animation: appear 0.2s ease-out 0.15s both;
  }
  @keyframes appear {
    from {
      opacity: 0;
    }
  }
  @media (prefers-reduced-motion: reduce) {
    .answered li {
      animation: none !important;
    }
    .bar::after {
      animation: none;
      left: 0;
      width: 100%;
      opacity: 0.5;
    }
  }
  .card.no {
    border-color: var(--ask-no);
  }
  .card p {
    margin: 0;
  }
  .number {
    margin-bottom: 6px !important;
    font-size: 12px;
    color: var(--ask-muted);
  }
  .question {
    margin-bottom: 12px !important;
    font-size: 16px;
    font-weight: 600;
    line-height: 1.35;
  }
  .why {
    margin-top: 10px !important;
    color: var(--ask-muted);
  }
  .row {
    display: flex;
    flex-wrap: wrap;
    gap: 6px;
    align-items: center;
  }
  /* Try again: apart from the message above it */
  .row.retry {
    margin-top: 12px;
  }
  /* the end of an Interview: the buttons on the right, beside the text, under it when the card
     is too narrow for both */
  .ending {
    display: flex;
    flex-wrap: wrap;
    gap: 10px 16px;
    align-items: center;
    justify-content: space-between;
    margin-top: 10px;
  }
  .ending .why {
    margin-top: 0 !important;
    flex: 1 1 16em;
  }
  .ending .row {
    margin-left: auto;
  }
  /* the decision graph: an icon and a word, without a border, as in the Exports tab */
  button.lens {
    display: inline-flex;
    align-items: center;
    gap: 5px;
    padding: 0 4px;
    border: none;
    background: none;
    color: var(--vscode-descriptionForeground, var(--ask-muted));
  }
  button.lens:hover {
    color: var(--vscode-foreground, var(--ask-ink));
  }
  button.lens svg {
    flex-shrink: 0;
    fill: none;
    stroke: currentColor;
    stroke-width: 1.1;
    stroke-linecap: round;
    stroke-linejoin: round;
  }
  button.lens .dots {
    fill: currentColor;
    stroke: none;
  }
  button {
    font: inherit;
    color: var(--vscode-button-secondaryForeground, var(--ask-ink));
    background: var(--vscode-button-secondaryBackground, transparent);
    border: 1px solid var(--ask-line);
    border-radius: 4px;
    /* as tall as a field beside it (value-editor.svelte), as VS Code's are */
    min-height: 26px;
    padding: 0 12px;
    cursor: pointer;
  }
  button:hover {
    border-color: var(--ask-muted);
  }
  button:focus-visible {
    outline: 2px solid var(--ask-focus);
    outline-offset: 2px;
  }
  button.primary {
    color: #ffffff;
    background: var(--ask-primary);
    border-color: transparent;
  }
  button.primary:hover:not(:disabled) {
    background: var(--ask-primary-hover);
  }
  button.link {
    border: none;
    background: none;
    color: var(--ask-primary);
    padding: 0 6px;
  }
  button.link:hover {
    color: var(--ask-primary-hover);
  }
  kbd {
    margin-left: 6px;
    font: inherit;
    font-size: 11px;
    color: var(--ask-muted);
  }
  .answered {
    list-style: none;
    margin: 0;
    padding: 0;
    display: grid;
    gap: 6px;
  }
  /* quieter than the card: a fainter border, the question muted. It comes in where the card
     stood, so it fades in */
  .answered li {
    border: 1px solid color-mix(in srgb, var(--ask-ink) 10%, var(--ask-bg));
    color: var(--ask-muted);
    animation: appear 0.2s ease-out both;
  }
  .answered b {
    color: var(--ask-ink);
    font-weight: 600;
  }
  /* an entry of the answers not yet filled in: a bar for the question, a shorter one for the
     answer, as tall as an entry. Margins, not a gap, so that a box that goes takes its space
     with it */
  .coming:not(:has(*)) {
    display: none;
  }
  .coming .box {
    display: flex;
    gap: 12px;
    align-items: center;
    height: 36px;
    box-sizing: border-box;
    padding: 0 10px;
    border: 1px solid var(--ask-line);
    border-radius: 6px;
  }
  .coming .box + .box {
    margin-top: 6px;
  }
  .coming .box.estimate {
    border-style: dashed;
  }
  .coming span {
    width: 42%;
    height: 8px;
    border-radius: 4px;
    background: var(--ask-bar, var(--ask-line));
  }
  .coming span + span {
    width: 14%;
  }
  .coming p {
    margin: 6px 0 0;
    color: var(--ask-muted);
  }
  /* the answer on the left, however long, and its edit button always in the top right */
  .answered li {
    display: grid;
    grid-template-columns: minmax(0, 1fr) auto;
    gap: 10px;
    align-items: start;
    border-radius: 6px;
    padding: 4px 4px 4px 10px;
  }
  .answered li > span {
    /* a line as tall as the button, so that a one-line answer sits level with it */
    padding: 3px 0;
    line-height: 20px;
    overflow-wrap: anywhere;
  }
  /* the case whose fields are open below */
  button[aria-pressed='true'] {
    color: #ffffff;
    background: var(--ask-primary);
    border-color: transparent;
  }
  button[aria-pressed='true'] kbd {
    color: inherit;
  }
  .row.case {
    margin-top: 10px;
  }
  button:disabled {
    opacity: 0.5;
    cursor: default;
  }
  form.row {
    align-items: flex-start;
  }
  /* an icon without a border, as the list's bin is (value-editor.svelte) */
  button.edit {
    display: grid;
    place-items: center;
    width: 26px;
    height: 26px;
    padding: 0;
    color: var(--vscode-icon-foreground, var(--ask-muted, currentColor));
    background: none;
    border: none;
    opacity: 0.75;
  }
  button.edit:hover {
    opacity: 1;
    background: var(
      --vscode-toolbar-hoverBackground,
      color-mix(in srgb, currentColor 12%, transparent)
    );
  }
  button.edit svg {
    fill: none;
    stroke: currentColor;
    stroke-width: 1.2;
    stroke-linecap: round;
    stroke-linejoin: round;
  }
  /* the value a rule works out: a long text as it is written, a record field by field */
  .answer {
    margin-bottom: 12px !important;
  }
  .answer.long {
    white-space: pre-wrap;
  }
  .fields {
    display: grid;
    grid-template-columns: max-content 1fr;
    gap: 4px 12px;
    margin: 0;
  }
  .fields dt {
    color: var(--ask-muted);
  }
  .fields dd {
    margin: 0;
    font-weight: 600;
  }
  .items {
    margin: 0;
    padding-left: 18px;
    display: grid;
    gap: 8px;
  }
</style>
