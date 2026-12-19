<!--
  An input's value, by its type: a checkbox for yes or no, a field for a number or a text, a
  date picker, a time picker, a list to pick a case from, "None" for a MAYBE, a field for each
  of a record's fields, a case and then its fields for a type whose cases have fields, and
  JSON for a list or any other type. It reports the value as JSON whenever it changes, or
  undefined while it is not complete.
-->
<script lang="ts">
  import { onMount } from 'svelte'
  import type { AskType } from './ask-model.js'
  import ValueEditor from './value-editor.svelte'

  interface Props {
    type: AskType
    onvalue: (v: unknown) => void
    /** The field's name, for a screen reader. */
    label: string
    autofocus?: boolean
    /** A checkbox's text: the field's name in a record, else "Yes". */
    caption?: string
  }
  let {
    type,
    onvalue,
    label,
    autofocus = false,
    caption = 'Yes',
  }: Props = $props()

  let raw = $state('')
  let none = $state(false)
  let inner: unknown = undefined
  const fields: Record<string, unknown> = {}
  let el: HTMLElement | undefined = $state()

  onMount(() => {
    report()
    if (autofocus) el?.focus({ preventScroll: true })
  })

  function time(t: string): string | undefined {
    if (/^\d\d:\d\d$/.test(t)) return t + ':00'
    return /^\d\d:\d\d:\d\d/.test(t) ? t : undefined
  }

  function read(): unknown {
    const t = type
    switch (t.kind) {
      case 'boolean':
        return raw === 'yes'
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

  function check(e: Event) {
    raw = (e.currentTarget as HTMLInputElement).checked ? 'yes' : ''
    report()
  }
</script>

{#if type.kind === 'boolean'}
  <label class="check">
    <input
      bind:this={el}
      type="checkbox"
      checked={raw === 'yes'}
      onchange={check}
      onkeydown={(e) => {
        // Enter answers, as it does in a field
        if (e.key !== 'Enter') return
        e.preventDefault()
        e.currentTarget.form?.requestSubmit()
      }}
      aria-label={caption === 'Yes' ? label : undefined}
    />
    {caption}
  </label>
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
  <span class="maybe">
    {#if !none}
      <ValueEditor
        type={type.of}
        {label}
        {autofocus}
        onvalue={(v) => {
          inner = v
          report()
        }}
      />
    {/if}
    <label class="none">
      <input type="checkbox" bind:checked={none} onchange={report} />
      None
    </label>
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
          onvalue={(v) => {
            inner = v
            report()
          }}
        />
      {/key}
    {/if}
  </span>
{:else if type.kind === 'record'}
  <span class="record">
    {#each type.fields as f, i (f.name)}
      {#if f.type.kind === 'boolean'}
        <ValueEditor
          type={f.type}
          label={f.name}
          caption={f.name}
          autofocus={autofocus && i === 0}
          onvalue={(v) => {
            fields[f.name] = v
            report()
          }}
        />
      {:else}
        <label class="field">
          <span class="name">{f.name}</span>
          <ValueEditor
            type={f.type}
            label={f.name}
            autofocus={autofocus && i === 0}
            onvalue={(v) => {
              fields[f.name] = v
              report()
            }}
          />
        </label>
      {/if}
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
    placeholder={type.kind === 'list'
      ? '[ … ] as JSON'
      : `${type.type} as JSON`}
  ></textarea>
{/if}

<style>
  /* as the sidebar's fields: the 1px border brightens on focus, no outline. Outside VS Code
     (the web editor) the colours fall back to the page's own. */
  select,
  input:not([type='checkbox']),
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
  input:not([type='checkbox']) {
    height: 26px;
    padding-top: 0;
    padding-bottom: 0;
  }
  select:focus,
  input:not([type='checkbox']):focus,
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
  .none,
  .check {
    display: inline-flex;
    gap: 6px;
    align-items: center;
  }
  .check {
    min-height: 26px;
  }
  input[type='checkbox'] {
    margin: 0;
    accent-color: var(--ask-primary, auto);
  }
  input[type='checkbox']:focus {
    outline: 1px solid var(--vscode-foreground, currentColor);
    outline-offset: 1px;
  }
  .record {
    display: grid;
    gap: 8px;
    width: 100%;
  }
  .field {
    display: grid;
    gap: 3px;
  }
  .name {
    color: var(--vscode-descriptionForeground, inherit);
  }
</style>
