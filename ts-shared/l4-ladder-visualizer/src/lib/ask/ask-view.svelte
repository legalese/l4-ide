<!--
  The Ask tab: one question at a time, in the order that needs the fewest, until the rule is
  decided. The answers so far are listed, each with Change. Y and N answer a yes-or-no
  question; 1 to 9 pick a case.
-->
<script lang="ts">
  import { onMount, tick } from 'svelte'
  import type { UBoolValue } from '@repo/ladder-core'
  import {
    AskModel,
    answerText,
    choiceOptions,
    type AskAnswer,
  } from './ask-model.js'
  import { followAsk } from './follow.svelte.js'

  interface Props {
    model: AskModel
    /** The rule, as its `@export` text describes it, or its name. */
    title: string
    /** The parameters' `@desc`, saying who or what the questions are about. */
    params?: { name: string; desc: string }[]
    /** Open the ladder with these answers. */
    onshowladder?: (answers: Map<string, UBoolValue>) => void
  }
  let { model, title, params = [], onshowladder }: Props = $props()

  let card: HTMLElement | undefined = $state()

  const ask = followAsk(() => model)
  const s = $derived(ask.state)
  const steps = $derived(ask.steps)

  onMount(() => focusCard())

  async function focusCard() {
    await tick()
    card
      ?.querySelector<HTMLButtonElement>('button')
      ?.focus({ preventScroll: true })
  }

  async function give(a: AskAnswer) {
    await model.answer(a)
    void focusCard()
  }

  function onkeydown(e: KeyboardEvent) {
    if (s.kind !== 'asking' || e.metaKey || e.ctrlKey || e.altKey) return
    if ((e.target as HTMLElement).closest('.answered')) return
    const k = e.key.toLowerCase()
    const q = s.question
    if (q.kind === 'atom' && (k === 'y' || k === 'n')) {
      e.preventDefault()
      void give(k === 'y')
    } else if (q.kind === 'choice' && /^[1-9]$/.test(k)) {
      const i = Number(k) - 1
      if (i < choiceOptions(q).length) {
        e.preventDefault()
        void give(i)
      }
    }
  }

  const plural = (n: number, one: string, many: string) =>
    `${n} ${n === 1 ? one : many}`
</script>

<!-- svelte-ignore a11y_no_static_element_interactions -->
<div class="l4-ask" {onkeydown}>
  <div class="column">
    <header>
      <div class="heading">
        <h1>{title}</h1>
        {#each params as p (p.name)}
          <p class="param"><i>{p.name}</i>: {p.desc}</p>
        {/each}
      </div>
      <span
        class="pill"
        class:yes={s.kind === 'decided' && s.holds}
        class:no={s.kind === 'decided' && !s.holds}
        role="status"
        aria-live="polite"
      >
        {#if s.kind === 'decided'}
          {s.holds ? 'Holds' : 'Does not hold'}
        {:else if s.kind === 'declined'}
          No answer
        {:else}
          Not decided
          {#if s.kind === 'asking' && s.count}
            <small
              >{s.count.exact ? 'at most' : 'about'}
              {plural(s.count.atMost, 'question', 'questions')} left</small
            >
          {/if}
        {/if}
      </span>
    </header>

    {#if s.kind === 'loading' && steps.length === 0}
      <p class="quiet">Working out the first question…</p>
    {:else if s.kind === 'asking'}
      {@const q = s.question}
      <section class="card" bind:this={card} aria-label="Question {s.number}">
        <p class="number">
          Question {s.number}{#if s.count}
            {' '}of {s.count.exact ? 'at most' : 'about'}
            {steps.length + s.count.atMost}{/if}
        </p>
        <p class="question">{q.label}</p>
        <div class="row">
          {#if q.kind === 'atom'}
            <button type="button" onclick={() => give(true)}
              >Yes <kbd>Y</kbd></button
            >
            <button type="button" onclick={() => give(false)}
              >No <kbd>N</kbd></button
            >
          {:else}
            {#each choiceOptions(q) as option, i (i)}
              <button type="button" onclick={() => give(i)}
                >{option}{#if i < 9}
                  <kbd>{i + 1}</kbd>{/if}</button
              >
            {/each}
          {/if}
          <button type="button" class="link" onclick={() => model.skip()}
            >Skip for now</button
          >
        </div>
        <p class="why">
          {#if s.wasSkipped}
            You skipped this earlier; nothing else is left to ask.
          {:else if s.count}
            {#if s.count.atMost === 1}
              Any answer settles it.
            {:else}
              {s.count.canEndHere
                ? 'One answer here settles the rule. '
                : ''}Whatever the answer, {s.count.exact ? 'at most' : 'about'}
              {plural(
                s.count.atMost - 1,
                'more question follows',
                'more questions follow'
              )}.
            {/if}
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
        <p class="why">
          Decided after {plural(steps.length, 'answer', 'answers')}.
        </p>
        <div class="row">
          {#if onshowladder}
            <button
              type="button"
              class="primary"
              onclick={() => onshowladder(model.answersForLadder())}
              >Show on the ladder</button
            >
          {/if}
          <button type="button" onclick={() => model.restart()}
            >Start again</button
          >
        </div>
      </section>
    {:else if s.kind === 'declined'}
      <section class="card">
        <p class="question">This rule is not answered here</p>
        <p class="why">{s.sentence}</p>
      </section>
    {:else if s.kind === 'stuck'}
      <section class="card">
        <p class="question">Not decided</p>
        <p class="why">
          What is left does not come down to yes or no. Show it on the ladder to
          see which parts are still open.
        </p>
        {#if onshowladder}
          <div class="row">
            <button
              type="button"
              onclick={() => onshowladder(model.answersForLadder())}
              >Show on the ladder</button
            >
          </div>
        {/if}
      </section>
    {:else if s.kind === 'error'}
      <section class="card">
        <p class="question">The next question could not be worked out</p>
        <p class="why">{s.message}</p>
        <div class="row">
          <button type="button" onclick={() => model.refresh()}
            >Try again</button
          >
        </div>
      </section>
    {/if}

    {#if steps.length}
      <h2>Answered · {steps.length}</h2>
      <ul class="answered">
        {#each steps as step (step.question.key)}
          <li>
            <span>{step.question.label} · <b>{answerText(step)}</b></span>
            <button
              type="button"
              onclick={async () => {
                await model.change(step.question.key)
                void focusCard()
              }}>Change</button
            >
          </li>
        {/each}
      </ul>
    {/if}
  </div>
</div>

<style>
  .l4-ask {
    --ask-bg: var(--vscode-editor-background, #ffffff);
    --ask-ink: var(--vscode-editor-foreground, #1f2328);
    --ask-muted: var(--vscode-descriptionForeground, #6e7781);
    --ask-line: color-mix(in srgb, var(--ask-ink) 18%, var(--ask-bg));
    --ask-yes: var(--vscode-testing-iconPassed, #1a7f37);
    --ask-no: var(--vscode-testing-iconFailed, #c0392b);
    --ask-focus: var(--vscode-focusBorder, #0969da);

    height: 100%;
    overflow: auto;
    padding: 18px 16px 24px;
    box-sizing: border-box;
    font-family: var(--vscode-font-family, system-ui, sans-serif);
    font-size: 13px;
    color: var(--ask-ink);
    background: var(--ask-bg);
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
  }
  .param {
    margin: 2px 0 0;
    color: var(--ask-muted);
  }
  h2 {
    margin: 4px 0 0;
    font-size: 13px;
    font-weight: 600;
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
  .pill small {
    font-weight: 400;
    opacity: 0.85;
  }
  .pill.yes {
    color: var(--ask-yes);
    background: color-mix(in srgb, var(--ask-yes) 14%, var(--ask-bg));
  }
  .pill.no {
    color: var(--ask-no);
    background: color-mix(in srgb, var(--ask-no) 12%, var(--ask-bg));
  }
  .quiet {
    color: var(--ask-muted);
  }
  .card {
    border: 1px solid var(--ask-line);
    border-radius: 8px;
    padding: 14px 16px;
  }
  .card.yes {
    border-color: var(--ask-yes);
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
  button {
    font: inherit;
    color: var(--vscode-button-secondaryForeground, var(--ask-ink));
    background: var(--vscode-button-secondaryBackground, transparent);
    border: 1px solid var(--ask-line);
    border-radius: 4px;
    min-height: 30px;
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
    color: var(--vscode-button-foreground, #ffffff);
    background: var(--vscode-button-background, var(--ask-focus));
    border-color: transparent;
  }
  button.link {
    border: none;
    background: none;
    color: var(--vscode-textLink-foreground, var(--ask-focus));
    padding: 0 6px;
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
  .answered li {
    display: flex;
    flex-wrap: wrap;
    gap: 6px 10px;
    align-items: center;
    justify-content: space-between;
    border: 1px solid var(--ask-line);
    border-radius: 6px;
    padding: 6px 10px;
  }
  .answered button {
    min-height: 26px;
    font-size: 12px;
  }
</style>
