<!--
  An input's value, by its type: Yes or No for yes or no, and Yes, No or Unsure for a MAYBE of
  one (buttons, the one picked pressed: a question that is one asks it with buttons that
  answer, in ask-view.svelte, so these are the fields of a record), a field for a number or a
  text, a date picker, a time picker, a list to pick a case
  from, a None button that stays pressed for any other MAYBE, a field for each of a record's fields, a case and then its
  fields for a type whose cases have fields, and JSON for a list or any other type. It reports
  the value as JSON whenever it changes, or undefined while it is not complete.
-->
<script lang="ts">
  import { onMount } from 'svelte'
  import { yesNoOptions, type AskType } from './ask-model.js'
  import ValueEditor from './value-editor.svelte'

  interface Props {
    type: AskType
    onvalue: (v: unknown) => void
    /** The field's name, for a screen reader. */
    label: string
    autofocus?: boolean
    /** Inside a record or a case: a record's fields are indented under its name. */
    nested?: boolean
  }
  let {
    type,
    onvalue,
    label,
    autofocus = false,
    nested = false,
  }: Props = $props()

  let raw = $state('')
  let none = $state(false)
  let inner: unknown = undefined
  const fields: Record<string, unknown> = {}
  let el: HTMLElement | undefined = $state()
  /** Yes and No, and Unsure for a MAYBE: one of the buttons pressed, none at first. */
  const choices = $derived(yesNoOptions(type))

  onMount(() => {
    report()
    // the first of the buttons
    if (autofocus)
      (el?.querySelector<HTMLElement>('button') ?? el)?.focus({
        preventScroll: true,
      })
  })

  function time(t: string): string | undefined {
    if (/^\d\d:\d\d$/.test(t)) return t + ':00'
    return /^\d\d:\d\d:\d\d/.test(t) ? t : undefined
  }

  function read(): unknown {
    if (choices) return raw === '' ? undefined : choices[Number(raw)]?.value
    const t = type
    switch (t.kind) {
      case 'boolean':
        return undefined
      case 'enum':
        return raw === '' ? undefined : raw
      case 'number': {
        const n = Number(raw)
        return raw.trim() === '' || Number.isNaN(n) ? undefined : n
      }
      case 'text':
        return raw
      case 'date':
        return raw === '' ? undefined : raw
      case 'time':
        return time(raw)
      case 'datetime': {
        const [d, tm] = raw.split('T')
        const hms = tm ? time(tm) : undefined
        return d && hms ? `${d}T${hms}Z` : undefined
      }
      case 'maybe':
        return none ? null : inner
      case 'variant': {
        const c = t.cases.find((x) => x.name === raw)
        if (!c) return undefined
        if (c.fields.length === 0) return c.name
        return inner === undefined ? undefined : { [c.name]: inner }
      }
      case 'record': {
        const out: Record<string, unknown> = {}
        for (const f of t.fields) {
          if (fields[f.name] === undefined) return undefined
          out[f.name] = fields[f.name]
        }
        return out
      }
      case 'list':
      case 'other':
        try {
          return raw.trim() === '' ? undefined : JSON.parse(raw)
        } catch {
          return undefined
        }
    }
  }

  function report() {
    onvalue(read())
  }

  /** What a field holds, as its text: a bound number field would give a number. */
  function take(e: Event) {
    raw = (e.currentTarget as HTMLInputElement | HTMLSelectElement).value
    report()
  }

  /** Is a value of this type given in one control: a field, a date or time picker, a list? */
  function oneControl(t: AskType): boolean {
    return !['boolean', 'maybe', 'variant', 'record'].includes(t.kind)
  }
</script>

{#if choices}
  <span class="choices" role="group" aria-label={label} bind:this={el}>
    {#each choices as c, i (c.text)}
      <button
        type="button"
        aria-pressed={raw === String(i)}
        onclick={() => {
          raw = String(i)
          report()
        }}>{c.text}</button
      >
    {/each}
  </span>
{:else if type.kind === 'enum'}
  <select bind:this={el} value={raw} onchange={take} aria-label={label}>
    <option value="">—</option>
    {#each type.cases as c (c)}
      <option value={c}>{c}</option>
    {/each}
  </select>
{:else if type.kind === 'number'}
  <input
    bind:this={el}
    type="number"
    step="any"
    value={raw}
    oninput={take}
    aria-label={label}
  />
{:else if type.kind === 'text'}
  <input
    bind:this={el}
    type="text"
    value={raw}
    oninput={take}
    aria-label={label}
  />
{:else if type.kind === 'date'}
  <input
    bind:this={el}
    type="date"
    value={raw}
    oninput={take}
    aria-label={label}
  />
{:else if type.kind === 'time'}
  <input
    bind:this={el}
    type="time"
    step="1"
    value={raw}
    oninput={take}
    aria-label={label}
  />
{:else if type.kind === 'datetime'}
  <input
    bind:this={el}
    type="datetime-local"
    step="1"
    value={raw}
    oninput={take}
    aria-label={label}
  />
{:else if type.kind === 'maybe'}
  <span class="maybe" role="group" aria-label={label}>
    {#if !none}
      <ValueEditor
        type={type.of}
        {label}
        {autofocus}
        {nested}
        onvalue={(v) => {
          inner = v
          report()
        }}
      />
    {/if}
    <button
      type="button"
      aria-pressed={none}
      onclick={() => {
        none = !none
        // the field comes back empty
        inner = undefined
        report()
      }}>None</button
    >
  </span>
{:else if type.kind === 'variant'}
  {@const picked = type.cases.find((c) => c.name === raw)}
  <span class="record">
    <select
      bind:this={el}
      value={raw}
      onchange={(e) => {
        inner = undefined
        take(e)
      }}
      aria-label={label}
    >
      <option value="">—</option>
      {#each type.cases as c (c.name)}
        <option value={c.name}>{c.name}</option>
      {/each}
    </select>
    {#if picked && picked.fields.length}
      {#key picked.name}
        <ValueEditor
          type={{ kind: 'record', name: picked.name, fields: picked.fields }}
          label={picked.name}
          nested
          onvalue={(v) => {
            inner = v
            report()
          }}
        />
      {/key}
    {/if}
  </span>
{:else if type.kind === 'record'}
  <span class="record" class:sub={nested}>
    {#each type.fields as f, i (f.name)}
      <!-- a label only around one control: Yes and No are buttons of their own, a MAYBE
           has its None button beside its field, and a record's fields and a case's have
           labels, which a label may not hold -->
      <svelte:element this={oneControl(f.type) ? 'label' : 'div'} class="field">
        <span class="name">{f.name}</span>
        <ValueEditor
          type={f.type}
          label={f.name}
          autofocus={autofocus && i === 0}
          nested
          onvalue={(v) => {
            fields[f.name] = v
            report()
          }}
        />
      </svelte:element>
    {/each}
  </span>
{:else}
  <textarea
    bind:this={el}
    value={raw}
    oninput={take}
    rows="3"
    spellcheck="false"
    aria-label={label}
    placeholder={type.kind === 'other'
      ? `${type.type} as JSON`
      : '[ … ] as JSON'}
  ></textarea>
{/if}

<style>
  /* as the sidebar's fields: the 1px border brightens on focus, no outline. Outside VS Code
     (the web editor) the colours fall back to the page's own. */
  select,
  input,
  textarea {
    font: inherit;
    color: var(--vscode-input-foreground, inherit);
    background: var(--vscode-input-background, transparent);
    border: 1px solid var(--vscode-input-border, #555);
    border-radius: 3px;
    min-height: 26px;
    padding: 4px 6px;
    box-sizing: border-box;
    outline: none;
  }
  /* one line high, as a text field of the sidebar's is: a date or time field or a list would
     stand taller than the buttons beside it */
  select,
  input {
    height: 26px;
    padding-top: 0;
    padding-bottom: 0;
  }
  select:focus,
  input:focus,
  textarea:focus {
    border-color: var(--vscode-foreground, currentColor);
  }
  textarea {
    width: 100%;
    font-family: var(--vscode-editor-font-family, monospace);
  }
  .maybe {
    display: inline-flex;
    flex-wrap: wrap;
    gap: 6px 10px;
    align-items: center;
  }
  /* as the buttons a question is answered with (ask-view.svelte), the one picked, or a
     MAYBE's None when pressed, as its Answer button */
  .choices {
    display: inline-flex;
    flex-wrap: wrap;
    gap: 6px;
    align-items: center;
  }
  .choices button,
  .maybe > button {
    font: inherit;
    color: var(--vscode-button-secondaryForeground, var(--ask-ink, inherit));
    background: var(--vscode-button-secondaryBackground, transparent);
    border: 1px solid var(--ask-line, #555);
    border-radius: 4px;
    min-height: 26px;
    padding: 0 12px;
    cursor: pointer;
  }
  .choices button:hover,
  .maybe > button:hover {
    border-color: var(--ask-muted, currentColor);
  }
  .choices button:focus-visible,
  .maybe > button:focus-visible {
    outline: 2px solid var(--ask-focus, currentColor);
    outline-offset: 2px;
  }
  .choices button[aria-pressed='true'],
  .maybe > button[aria-pressed='true'] {
    color: #ffffff;
    background: var(--ask-primary, #c8376a);
    border-color: transparent;
  }
  .record {
    display: grid;
    gap: 8px;
    width: 100%;
    box-sizing: border-box;
  }
  /* a record inside one, a case's fields: indented under its name */
  .record.sub {
    padding-left: 12px;
    border-left: 2px solid var(--ask-line, #555);
  }
  .field {
    display: grid;
    gap: 3px;
  }
  .name {
    color: var(--vscode-descriptionForeground, inherit);
  }
</style>
