<script lang="ts">
  import { tick } from 'svelte'
  import type { Messenger } from 'vscode-messenger-webview'
  import {
    AddInspectorResult,
    RemoveInspectorResult,
    SyncInspectorResults,
    RequestRevealLocation,
    ProveInspectorAssertion,
    type AddInspectorResultMessage,
    type ProveAssertionResult,
    type SyncInspectorResultsMessage,
  } from 'jl4-client-rpc'
  import { HOST_EXTENSION } from 'vscode-messenger-common'
  import { colorize, escapeHtml } from '@repo/l4-highlight'
  import {
    ProofScheduler,
    isAssertion,
    verdictSuccess,
  } from './inspector-proofs'

  let {
    messenger,
    onLearnMore,
    active = false,
  }: {
    messenger: InstanceType<typeof Messenger> | null
    onLearnMore?: (url: string) => void
    /** The Inspector is on screen: its tab chosen and the sidebar shown.
     *  Tracked #ASSERTs are proved only while it is. */
    active?: boolean
  } = $props()

  interface ResultSection {
    renderKey: number
    directiveId: string
    fileUri: string
    prettyText: string
    success: boolean | null
    structuredValue: unknown | null
    srcLine: number
    srcColumn: number
    body: string
    collapsed: boolean
    stale: boolean
    /** l4 prove's verdict, for an #ASSERT that reads an ASSUME. Shown
     *  below the evaluator's result, which cannot decide it. */
    proof: { verdict: string; text: string } | null
    proving: boolean
    /** Counts the checks of the file that updated this section, so that a
     *  proof an edit has overtaken is dropped. */
    checks: number
  }

  /** How long the checks must stop before tracked #ASSERTs are proved. */
  const PROOF_DELAY_MS = 600

  let nextRenderKey = 0
  let sections: ResultSection[] = $state([])
  let collapsedFiles: Set<string> = $state(new Set())
  let registered = false

  const proofs = new ProofScheduler<number>(PROOF_DELAY_MS, proveSection)

  $effect(() => {
    proofs.setActive(active)
  })

  $effect(() => () => proofs.dispose())

  // Register messenger handlers when messenger becomes available
  $effect(() => {
    if (messenger && !registered) {
      registered = true

      messenger.onRequest(
        AddInspectorResult,
        async (msg: AddInspectorResultMessage) => {
          const action = addOrScrollToResult(msg)
          return { $type: action }
        }
      )

      messenger.onNotification(RemoveInspectorResult, (msg) => {
        removeSection(msg.directiveId)
      })

      messenger.onNotification(SyncInspectorResults, (msg) => {
        syncSections(msg)
      })
    }
  })

  // ---------------------------------------------------------------------------
  // directiveId helpers — format is "uri:line:col" where uri may contain colons
  // ---------------------------------------------------------------------------

  function parseFileUri(id: string): string {
    const parts = id.split(':')
    return parts.slice(0, -2).join(':')
  }

  function parseLine(id: string): number {
    const parts = id.split(':')
    return parseInt(parts.at(-2)!, 10)
  }

  function parseCol(id: string): number {
    const parts = id.split(':')
    return parseInt(parts.at(-1)!, 10)
  }

  function displayFileName(uri: string): string {
    const decoded = decodeURIComponent(uri.replace(/^file:\/\//, ''))
    return decoded.split('/').pop() ?? uri
  }

  // ---------------------------------------------------------------------------
  // File grouping
  // ---------------------------------------------------------------------------

  type FileGroup = {
    fileUri: string
    displayName: string
    sections: ResultSection[]
  }

  let fileGroups: FileGroup[] = $derived.by(() => {
    const groups = new Map<string, ResultSection[]>()
    for (const s of sections) {
      const existing = groups.get(s.fileUri)
      if (existing) existing.push(s)
      else groups.set(s.fileUri, [s])
    }
    return Array.from(groups, ([fileUri, sects]) => ({
      fileUri,
      displayName: displayFileName(fileUri),
      sections: sects,
    }))
  })

  let hasMultipleFiles: boolean = $derived(fileGroups.length > 1)

  function toggleFileCollapse(fileUri: string) {
    const next = new Set(collapsedFiles)
    if (next.has(fileUri)) next.delete(fileUri)
    else next.add(fileUri)
    collapsedFiles = next
  }

  function revealInEditor(uri: string, line: number) {
    messenger?.sendNotification(RequestRevealLocation, HOST_EXTENSION, {
      uri,
      line,
    })
  }

  // ---------------------------------------------------------------------------
  // Section management
  // ---------------------------------------------------------------------------

  function addOrScrollToResult(msg: AddInspectorResultMessage) {
    const existing = sections.find((s) => s.directiveId === msg.directiveId)
    if (existing) {
      if (existing.stale) {
        sections = sections.map((s) =>
          s.directiveId === msg.directiveId
            ? {
                ...s,
                prettyText: msg.result.prettyText,
                success: msg.result.success,
                structuredValue: msg.result.structuredValue,
                srcLine: msg.srcPos.line,
                srcColumn: msg.srcPos.column,
                body: msg.body,
                stale: false,
                checks: s.checks + 1,
              }
            : s
        )
        proveIfAssertion(existing.renderKey, msg.body)
      }
      tick().then(() => {
        const el = document.getElementById(`section-${msg.directiveId}`)
        el?.scrollIntoView({ behavior: 'smooth', block: 'nearest' })
        el?.classList.add('highlight-flash')
        setTimeout(() => el?.classList.remove('highlight-flash'), 600)
      })
      return 'scrolled' as const
    }

    const newSection: ResultSection = {
      renderKey: nextRenderKey++,
      directiveId: msg.directiveId,
      fileUri: parseFileUri(msg.directiveId),
      prettyText: msg.result.prettyText,
      success: msg.result.success,
      structuredValue: msg.result.structuredValue,
      srcLine: msg.srcPos.line,
      srcColumn: msg.srcPos.column,
      body: msg.body,
      collapsed: false,
      stale: false,
      proof: null,
      proving: false,
      checks: 0,
    }

    const idx = sections.findIndex(
      (s) =>
        s.fileUri.localeCompare(newSection.fileUri) > 0 ||
        (s.fileUri === newSection.fileUri &&
          (s.srcLine > newSection.srcLine ||
            (s.srcLine === newSection.srcLine &&
              s.srcColumn > newSection.srcColumn)))
    )
    if (idx === -1) {
      sections = [...sections, newSection]
    } else {
      sections = [...sections.slice(0, idx), newSection, ...sections.slice(idx)]
    }

    tick().then(() => {
      const el = document.getElementById(`section-${msg.directiveId}`)
      el?.scrollIntoView({ behavior: 'smooth', block: 'nearest' })
    })
    proveIfAssertion(newSection.renderKey, newSection.body)

    return 'ok' as const
  }

  function syncSections(msg: SyncInspectorResultsMessage) {
    const results = msg.results
    const syncUri =
      results.length > 0 ? parseFileUri(results[0].directiveId) : msg.uri
    const toSync = syncUri
      ? sections.filter((s) => s.fileUri === syncUri)
      : sections
    const untouched = syncUri
      ? sections.filter((s) => s.fileUri !== syncUri)
      : []

    if (results.length === 0) {
      sections = [
        ...untouched,
        ...toSync.map((s) => ({
          ...s,
          success: null as boolean | null,
          stale: true,
        })),
      ]
      return
    }

    type RemapEntry = {
      newId: string
      newLine: number
      newCol: number
      prettyText: string
      success: boolean | null
      body: string
    }
    const remappings = new Map<string, RemapEntry>()
    const matchedResultIds = new Set<string>()

    const sectionsByContent = Map.groupBy(toSync, (s) => s.body)
    const resultsByContent = Map.groupBy(results, (r) => r.body)

    for (const [content, sects] of sectionsByContent) {
      const matchingResults = resultsByContent.get(content)
      if (!matchingResults) continue

      if (sects.length === 1 && matchingResults.length === 1) {
        const r = matchingResults[0]
        remappings.set(sects[0].directiveId, {
          newId: r.directiveId,
          newLine: parseLine(r.directiveId),
          newCol: parseCol(r.directiveId),
          prettyText: r.prettyText,
          success: r.success,
          body: r.body,
        })
        matchedResultIds.add(r.directiveId)
      } else {
        const usedResultIds = new Set<string>()
        for (const sect of sects) {
          let best: (typeof matchingResults)[0] | null = null
          let bestDist = Infinity
          for (const result of matchingResults) {
            if (usedResultIds.has(result.directiveId)) continue
            const dist = Math.abs(sect.srcLine - parseLine(result.directiveId))
            if (dist < bestDist) {
              bestDist = dist
              best = result
            }
          }
          if (best !== null) {
            usedResultIds.add(best.directiveId)
            matchedResultIds.add(best.directiveId)
            remappings.set(sect.directiveId, {
              newId: best.directiveId,
              newLine: parseLine(best.directiveId),
              newCol: parseCol(best.directiveId),
              prettyText: best.prettyText,
              success: best.success,
              body: best.body,
            })
          }
        }
      }
    }

    for (const s of toSync) {
      if (s.stale || remappings.has(s.directiveId)) continue
      const positionalMatch = results.find(
        (r) =>
          r.directiveId === s.directiveId &&
          !matchedResultIds.has(r.directiveId)
      )
      if (positionalMatch) {
        remappings.set(s.directiveId, {
          newId: positionalMatch.directiveId,
          newLine: parseLine(positionalMatch.directiveId),
          newCol: parseCol(positionalMatch.directiveId),
          prettyText: positionalMatch.prettyText,
          success: positionalMatch.success,
          body: positionalMatch.body,
        })
        matchedResultIds.add(positionalMatch.directiveId)
      }
    }

    const checked: number[] = []
    const synced = toSync.map((s) => {
      const remap = remappings.get(s.directiveId)
      if (remap) {
        if (isAssertion(remap.body)) checked.push(s.renderKey)
        return {
          ...s,
          directiveId: remap.newId,
          srcLine: remap.newLine,
          srcColumn: remap.newCol,
          prettyText: remap.prettyText,
          success: remap.success,
          body: remap.body,
          stale: false,
          checks: s.checks + 1,
        }
      }
      return { ...s, success: null as boolean | null, stale: true }
    })

    sections = [...untouched, ...synced].sort(
      (a, b) =>
        a.fileUri.localeCompare(b.fileUri) ||
        a.srcLine - b.srcLine ||
        a.srcColumn - b.srcColumn
    )
    proofs.mark(checked)
  }

  function removeSection(directiveId: string) {
    for (const s of sections) {
      if (s.directiveId === directiveId) proofs.forget(s.renderKey)
    }
    sections = sections.filter((s) => s.directiveId !== directiveId)
  }

  function removeFileGroup(fileUri: string) {
    for (const s of sections) {
      if (s.fileUri === fileUri) proofs.forget(s.renderKey)
    }
    sections = sections.filter((s) => s.fileUri !== fileUri)
  }

  // ---------------------------------------------------------------------------
  // Proofs of tracked #ASSERTs
  // ---------------------------------------------------------------------------

  function proveIfAssertion(renderKey: number, body: string) {
    if (isAssertion(body)) proofs.now(renderKey)
  }

  function proveSection(renderKey: number) {
    const section = sections.find((s) => s.renderKey === renderKey)
    if (!messenger || !section || section.stale) return
    const { checks, srcLine, srcColumn } = section
    updateSection(renderKey, (s) => ({ ...s, proving: true }))
    messenger
      .sendRequest(ProveInspectorAssertion, HOST_EXTENSION, {
        key: String(renderKey),
        uri: section.fileUri,
        srcPos: { line: srcLine, column: srcColumn },
      })
      .then(
        (answer) => proved(renderKey, checks, answer.proof),
        () => proved(renderKey, checks, null)
      )
  }

  /** A proof's answer, dropped if a check of the file has come since it was
   *  asked: the section is marked again, and asked about again. */
  function proved(
    renderKey: number,
    checks: number,
    proof: ProveAssertionResult | null
  ) {
    updateSection(renderKey, (s) => {
      if (s.checks !== checks) return s
      if (
        proof &&
        (proof.range.start.line !== s.srcLine ||
          proof.range.start.column !== s.srcColumn)
      )
        return s
      return {
        ...s,
        proving: false,
        proof: proof ? { verdict: proof.verdict, text: proof.text } : null,
      }
    })
  }

  function updateSection(
    renderKey: number,
    change: (s: ResultSection) => ResultSection
  ) {
    sections = sections.map((s) => (s.renderKey === renderKey ? change(s) : s))
  }

  function shownSuccess(s: ResultSection): boolean | null {
    if (s.stale || !s.proof) return s.success
    return verdictSuccess(s.proof.verdict)
  }

  function toggleCollapse(directiveId: string) {
    sections = sections.map((s) =>
      s.directiveId === directiveId ? { ...s, collapsed: !s.collapsed } : s
    )
  }

  function successClass(success: boolean | null): string {
    if (success === true) return 'success'
    if (success === false) return 'failure'
    return ''
  }

  type ColorizedEntry = { header: string; body: string; proof: string | null }
  /**
   * Re-lay-out an L4 value string for the inspector. The string comes
   * from the LSP already in named-field (`Type WITH name IS …`) form;
   * this only handles whitespace/indentation, never field-name lookup.
   *
   * Layout rules, all driven off a small frame stack so depth unwinds
   * correctly when a construct ends:
   *  - `LIST ` holding records/constructors → own line, elements indented;
   *    scalar lists keep the legacy comma-per-line behaviour.
   *  - ` WITH ` → break, fields indented one level deeper.
   *  - comma + `<ident> IS …` → WITH-field separator (break at field depth).
   *  - comma + `<Type> WITH …` → next element of the nearest enclosing
   *    LIST (depth pops back to that list's element level).
   *  - ` OF ` → constructor application stays flat; commas in its
   *    positional arg list are literal until a `)` or one of the
   *    structural commas above ends the run.
   *  - `(` / `)` strip and save/restore depth + OF state.
   */
  function formatResultValue(text: string): string {
    let result = ''
    let depth = 0
    let inOf = false
    type Frame = {
      kind: 'list' | 'with' | 'paren'
      depth: number
      inOf: boolean
    }
    const stack: Frame[] = []
    const indent = () => '\n' + '  '.repeat(depth)
    // `<ident> IS ` / `<ident> WITH ` where ident is a backticked name
    // or a plain identifier. OF positional args are never named bindings,
    // so these lookaheads unambiguously mark structural boundaries.
    const isFieldAssign = (s: string): boolean =>
      /^(?:`[^`]*`|[A-Za-z_]\w*) IS /.test(s)
    const isRecordStart = (s: string): boolean =>
      /^(?:`[^`]*`|[A-Za-z_]\w*) WITH /.test(s)

    for (let i = 0; i < text.length; i++) {
      const ch = text[i]

      if (
        text.startsWith('LIST ', i) &&
        (i === 0 || text[i - 1] === ' ' || text[i - 1] === '(') &&
        (text.indexOf(' WITH ', i) !== -1 || text.indexOf(' OF ', i) !== -1)
      ) {
        result += 'LIST'
        stack.push({ kind: 'list', depth, inOf })
        depth++
        result += indent()
        inOf = false
        i += 4 // 'LIST'; loop's i++ eats the trailing space
        continue
      }

      if (ch === '(') {
        stack.push({ kind: 'paren', depth, inOf })
        depth++
        inOf = false
      } else if (ch === ')') {
        let restored = false
        while (stack.length > 0) {
          const f = stack.pop()!
          if (f.kind === 'paren') {
            depth = f.depth
            inOf = f.inOf
            restored = true
            break
          }
        }
        if (!restored) depth = Math.max(0, depth - 1)
      } else if (ch === ',') {
        const hasSpace = text[i + 1] === ' '
        const rest = text.slice(hasSpace ? i + 2 : i + 1)
        if (hasSpace) i++
        if (isFieldAssign(rest)) {
          result += indent()
          inOf = false
        } else if (isRecordStart(rest)) {
          while (stack.length > 0 && stack[stack.length - 1].kind !== 'list') {
            stack.pop()
          }
          const top = stack[stack.length - 1]
          depth = top ? top.depth + 1 : Math.max(0, depth - 1)
          result += indent()
          inOf = false
        } else if (inOf) {
          result += ', '
        } else {
          result += indent()
          inOf = false
        }
      } else if (text.startsWith(' WITH ', i)) {
        stack.push({ kind: 'with', depth, inOf })
        depth++
        result += ' WITH'
        result += indent()
        inOf = false
        i += 5
      } else if (text.startsWith(' OF ', i)) {
        result += ' OF '
        inOf = true
        i += 3
      } else {
        result += ch
      }
    }
    return result
  }

  // `body` carries the directive's full body (possibly multi-line)
  // since the LSP started populating it that way. The inspector header is
  // a one-line affair, so render sites collapse to the first non-blank line.
  function firstLineOf(text: string): string {
    for (const line of text.split(/\r?\n/)) {
      const t = line.trim()
      if (t.length > 0) return t
    }
    return ''
  }

  const colorized: Record<string, ColorizedEntry> = $derived(
    Object.fromEntries(
      sections.map((s) => [
        s.directiveId,
        {
          header: colorize(firstLineOf(s.body)),
          body: colorize(formatResultValue(s.prettyText)),
          proof: s.proof ? colorize(s.proof.text) : null,
        },
      ])
    )
  )
</script>

<div class="inspector-panel">
  {#if sections.length === 0}
    <div class="empty-state">
      <p class="hint">
        Click "Track result" above an #EVAL, #EVALTRACE, #CHECK, or #ASSERT
        directive to add it here
      </p>
      <button
        class="learn-more"
        onclick={() =>
          onLearnMore?.(
            'https://legalese.com/l4/reference/syntax.md#directives'
          )}>Learn more</button
      >
    </div>
  {:else}
    {#each fileGroups as group (group.fileUri)}
      <div
        class="file-group"
        class:collapsed={hasMultipleFiles && collapsedFiles.has(group.fileUri)}
      >
        {#if hasMultipleFiles}
          <div class="file-header">
            <button
              class="file-header-toggle"
              onclick={() => toggleFileCollapse(group.fileUri)}
              title={collapsedFiles.has(group.fileUri)
                ? 'Expand file'
                : 'Collapse file'}
            >
              <span
                class="chevron"
                class:rotated={!collapsedFiles.has(group.fileUri)}>&#9002;</span
              >
              <span class="file-name" title={group.fileUri}
                >{group.displayName}</span
              >
            </button>
            <span class="file-result-count">
              {group.sections.length} result{group.sections.length !== 1
                ? 's'
                : ''}
            </span>
            <button
              class="remove-all-btn"
              onclick={(e: MouseEvent) => {
                e.stopPropagation()
                removeFileGroup(group.fileUri)
              }}
              title="Remove all results from this file"
            >
              Remove all
            </button>
          </div>
        {/if}

        {#if !hasMultipleFiles || !collapsedFiles.has(group.fileUri)}
          {#each group.sections as section (section.renderKey)}
            <div
              id="section-{section.directiveId}"
              class="result-section {successClass(shownSuccess(section))}"
            >
              <div class="section-header">
                <button
                  class="section-header-toggle nav-link"
                  onclick={(e: MouseEvent) => {
                    if (e.metaKey || e.ctrlKey)
                      revealInEditor(section.fileUri, section.srcLine)
                    else toggleCollapse(section.directiveId)
                  }}
                  title={section.collapsed ? 'Expand' : 'Collapse'}
                >
                  <span class="chevron" class:rotated={!section.collapsed}
                    >&#9002;</span
                  >
                  {#if !section.stale}
                    <span class="source-location">{section.srcLine}:</span>
                  {/if}
                  <span
                    class="directive-label nav-name"
                    title={section.body.trim()}
                  >
                    {@html colorized[section.directiveId]?.header ??
                      escapeHtml(firstLineOf(section.body))}
                  </span>
                </button>
                {#if section.proving && !section.stale}
                  <span class="proving" title="l4 prove is proving this #ASSERT"
                    >proving…</span
                  >
                {/if}
                <button
                  class="dismiss-btn"
                  onclick={() => removeSection(section.directiveId)}
                  title="Remove this result"
                >
                  ✕
                </button>
              </div>

              {#if !section.collapsed}
                <div class="section-body">
                  <pre class="result-code">{@html colorized[section.directiveId]
                      ?.body ?? escapeHtml(section.prettyText)}</pre>
                  {#if section.proof}
                    <pre class="result-code proof">{@html colorized[
                        section.directiveId
                      ]?.proof ?? escapeHtml(section.proof.text)}</pre>
                  {/if}
                </div>
              {/if}
            </div>
          {/each}
        {/if}
      </div>
    {/each}
  {/if}
</div>

<style>
  .inspector-panel {
    padding: 0 0 16px;
    display: flex;
    flex-direction: column;
    gap: 24px;
  }

  .empty-state {
    display: flex;
    flex-direction: column;
    align-items: center;
    justify-content: center;
    height: 40vh;
    text-align: center;
    color: var(--vscode-descriptionForeground);
  }

  .empty-state .hint {
    font-size: 0.95em;
    line-height: 1.2;
    max-width: 200px;
  }

  .empty-state .learn-more {
    background: none;
    border: none;
    padding: 0;
    margin-top: 8px;
    /* Extension primary action colour (crimson), matching the
       Submit / Deploy CTAs and the active-tab accent. */
    color: #c8376a;
    cursor: pointer;
    font-size: 0.95em;
  }
  .empty-state .learn-more:hover {
    color: #d94d7e;
    text-decoration: underline;
  }

  .file-header {
    display: flex;
    align-items: center;
    background: var(--vscode-sideBarSectionHeader-background, #252526);
    user-select: none;
    font-size: 0.92em;
    font-weight: 500;
  }

  .file-header-toggle {
    display: flex;
    align-items: center;
    gap: 6px;
    flex: 1;
    min-width: 0;
    padding: 4px 5px;
    background: none;
    border: none;
    color: var(--vscode-foreground);
    cursor: pointer;
    font-family: inherit;
    font-size: inherit;
    font-weight: inherit;
    text-align: left;
  }

  .file-name {
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
    flex: 1;
    min-width: 0;
  }

  .file-result-count {
    font-size: 0.82em;
    color: var(--vscode-descriptionForeground);
    opacity: 0.6;
    flex-shrink: 0;
  }

  .remove-all-btn {
    background: none;
    border: none;
    color: var(--vscode-foreground);
    cursor: pointer;
    opacity: 0.5;
    font-size: 0.9em;
    flex-shrink: 0;
    padding: 4px 8px;
  }

  .remove-all-btn:hover {
    opacity: 1;
  }

  .file-group {
    display: flex;
    flex-direction: column;
    gap: 8px;
  }

  .file-group.collapsed {
    margin-bottom: -16px;
  }

  .result-section {
    border: 1px solid var(--vscode-panel-border, #444);
    border-left-width: 3px;
    border-radius: 4px;
    overflow: hidden;
  }

  .result-section.success {
    border-left: 3px solid #75beff;
  }

  .result-section.failure {
    border-left: 3px solid var(--vscode-testing-iconFailed, #f14c4c);
  }

  .section-header {
    display: flex;
    align-items: center;
    background: var(--vscode-sideBarSectionHeader-background, #252526);
    border-bottom: 1px solid var(--vscode-panel-border, #444);
    user-select: none;
    min-width: 0;
  }

  .section-header-toggle {
    display: flex;
    align-items: center;
    gap: 6px;
    flex: 1;
    min-width: 0;
    padding: 5px 8px;
    background: none;
    border: none;
    color: var(--vscode-foreground);
    cursor: pointer;
    font-family: inherit;
    font-size: inherit;
    text-align: left;
  }

  .section-header:hover {
    background: var(--vscode-list-hoverBackground, #2a2d2e);
  }

  .chevron {
    display: inline-block;
    color: var(--vscode-descriptionForeground);
    transition: transform 0.15s;
    transform-origin: 25% 50%;
  }

  .chevron.rotated {
    transform: rotate(90deg);
  }

  .source-location {
    font-family: var(--vscode-editor-font-family, monospace);
    font-size: 0.85em;
    color: var(--vscode-descriptionForeground);
    opacity: 0.7;
    flex-shrink: 0;
  }

  .directive-label {
    font-family: var(--vscode-editor-font-family, monospace);
    font-size: 0.88em;
    color: var(--vscode-foreground);
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
    flex: 1;
    min-width: 0;
  }

  /* Shown only for a proof that takes a while, so that one answered at
     once from what was proved before does not flash. */
  .proving {
    flex-shrink: 0;
    font-size: 0.85em;
    color: var(--vscode-descriptionForeground);
    opacity: 0;
    animation: proving-shows 0s linear 400ms forwards;
  }

  @keyframes proving-shows {
    to {
      opacity: 1;
    }
  }

  .dismiss-btn {
    margin-left: auto;
    background: none;
    border: none;
    color: var(--vscode-foreground);
    cursor: pointer;
    opacity: 0.5;
    font-size: 12px;
    padding: 0 7px 0 4px;
    flex-shrink: 0;
  }

  .dismiss-btn:hover {
    opacity: 1;
  }

  .section-body {
    max-height: 40vh;
    overflow-y: auto;
    padding: 8px 12px;
    background: var(--vscode-editor-background);
  }

  /* l4 prove's verdict, below what the evaluator said. */
  .result-code.proof {
    margin-top: 8px;
    padding-top: 8px;
    border-top: 1px solid
      var(--vscode-editorWidget-border, rgba(128, 128, 128, 0.35));
  }

  .result-code {
    margin: 0;
    white-space: pre-wrap;
    word-break: break-word;
    font-family: var(--vscode-editor-font-family, monospace);
    font-size: var(--vscode-editor-font-size, 13px);
    line-height: 1.5;
    tab-size: 2;
  }

  :global(.tok-keyword) {
    color: var(--l4-tok-keyword, #569cd6);
  }
  :global(.tok-directive) {
    color: var(--l4-tok-directive, #c586c0);
    font-weight: bold;
  }
  :global(.tok-comment) {
    color: var(--l4-tok-comment, #8d949d);
  }
  :global(.tok-string) {
    color: var(--l4-tok-string, #ce9178);
  }
  :global(.tok-variable) {
    color: var(--l4-tok-operator, #d4d4d4);
  }
  :global(.tok-number) {
    color: var(--l4-tok-number, #b5cea8);
  }
  :global(.tok-operator) {
    color: var(--l4-tok-variable, #9cdcfe);
  }
  :global(.tok-identifier) {
    color: var(--l4-tok-identifier, #4ec9b0);
  }

  :global(.highlight-flash) {
    animation: flash 0.6s ease-out;
  }

  @keyframes flash {
    0% {
      background: var(
        --vscode-editor-findMatchHighlightBackground,
        rgba(234, 92, 0, 0.33)
      );
    }
    100% {
      background: transparent;
    }
  }
</style>
