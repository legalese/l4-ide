<script lang="ts">
  import { onMount, onDestroy, tick } from 'svelte'
  import { SvelteToast, toast } from '@zerodevx/svelte-toast'
  import { debounce } from '$lib/utils'
  import * as Resizable from '$lib/components/ui/resizable/index.js'

  import type { MessageTransports, Middleware } from 'vscode-languageclient'
  import { type ConsoleLogger } from 'monaco-languageclient/tools'
  import * as vscode from 'vscode'
  import { createConverter as createCodeConverter } from 'vscode-languageclient/lib/common/codeConverter.js'
  import * as monaco from '@codingame/monaco-vscode-editor-api'
  import { monacoModuleWrapperForErrorLens } from '$lib/monaco-error-lens-helpers'
  import { monarchTokensProvider } from '@repo/l4-highlight'

  import { MonacoL4LanguageClient } from '$lib/monaco-l4-language-client'
  import {
    createLspConnection,
    getDefaultConfig,
    type LspConnectionResult,
  } from '$lib/lsp-connection-factory'
  import type { LadderBackendApi } from 'jl4-client-rpc'
  import { LadderApiForMonaco } from '$lib/ladder-api-for-monaco'
  import { MonacoErrorLens } from '@ym-han/monaco-error-lens'

  // Kept with the test corpus, so CI keeps it compiling
  import starterProgram from '../../../../jl4/examples/legal/library-card.l4?raw'
  import {
    getTurnstileToken,
    warmUpTurnstileToken,
    type TurnstileHost,
  } from '$lib/turnstile'
  import SharePanel, {
    type ShareStatus,
  } from '$lib/components/share-panel.svelte'
  import InspectorPanel from '$lib/components/inspector-panel.svelte'
  import StateGraphPanel from '$lib/components/state-graph-panel.svelte'
  import { loadSavedProgram, saveProgram } from '$lib/saved-program'
  import {
    AskRequestType,
    EvalDirectiveResultRequestType,
    OntologyRequestType,
    QueryPlanRequestType,
    makeL4RpcRequestType,
    isStateGraphFailure,
    isStateGraphResponse,
    stateGraphTargetGone,
    trackSrcPos,
    type DirectiveResult,
    type Ontology,
    type SrcPos,
    type StateGraphResponse,
  } from 'jl4-client-rpc'
  // The Data Model pane's view is loaded when it is first shown (Svelte Flow and all).
  import type { OntologyView as OntologyViewComponent } from 'l4-ladder-visualizer/ontology'

  import {
    AskModel,
    AskView,
    LadderModel,
    type AskBackend,
    LadderView,
    L4Connection,
    type UBoolValue,
  } from 'l4-ladder-visualizer'
  import {
    makeVizInfoDecoder,
    type RenderAsLadderInfo,
    type VersionedDocId,
  } from '@repo/viz-expr'
  /***********************************
	    Persistent-session-related vars
	  ************************************/

  // `persistSession` does not need to be reactive
  let persistSession: undefined | (() => Promise<string | undefined>) =
    undefined
  /** The editor's colours for L4: its Monaco theme's, and the decision graph's for the
   *  code it shows (as the --l4-tok-* the graph reads), from this one table. */
  const L4_COLORS = {
    keyword: '0000ff',
    directive: 'be37e8',
    variable: '001080', // names: backticked, and as the language server colours them
    identifier: '267f99', // uppercase non-keywords
    string: 'a31515',
    number: '098658',
    operator: '888888',
    comment: '008000',
  } as const
  const l4ColorVars = Object.entries(L4_COLORS)
    .map(([k, v]) => `--l4-tok-${k}: #${v}`)
    .join('; ')
  const sessionUrl = import.meta.env.VITE_SESSION_URL
  const turnstileSiteKey = import.meta.env.VITE_TURNSTILE_SITE_KEY

  let persistButtonBlocked = $state(false)
  let shareStatus: ShareStatus = $state('closed')
  let shareLink = $state('')
  let turnstileNeedsClick = $state(false)
  let shareButton: HTMLButtonElement | undefined = $state(undefined)
  /* Always there alongside the Share button, like editorElement below */
  let turnstileElement: HTMLDivElement = $state(
    undefined as unknown as HTMLDivElement
  )
  let canUndo = $state(false)
  let canRedo = $state(false)
  let firstVersionId = 0
  let lastVersionId = 0

  // Set from URL search params as early as possible to avoid flicker
  const ownUrl = new URL(window.location.href)

  // An editor embedded in another site's page opens what that page gives it,
  // and its edits don't replace the program saved in this browser
  const keepsProgram = window.self === window.top

  // Fetched while the editor loads, so the editor opens with the shared
  // program instead of showing the starter program first
  const sharedProgramId = ownUrl.searchParams.get('id')
  const sharedProgram =
    sharedProgramId && sessionUrl
      ? loadSharedProgram(sessionUrl, sharedProgramId)
      : undefined

  type SharedProgram =
    | { status: 'found'; program: string }
    | { status: 'missing' }
    | { status: 'failed'; reason: string }
    | { status: 'offline' }

  async function loadSharedProgram(
    url: string,
    id: string
  ): Promise<SharedProgram> {
    try {
      const response = await fetch(`${url}?id=${encodeURIComponent(id)}`)
      if (response.ok) {
        return { status: 'found', program: await response.json() }
      }
      if (response.status === 404 || response.status === 400) {
        return { status: 'missing' }
      }
      // Throttled or a server error: keep the id so a reload can retry
      return { status: 'failed', reason: `status ${response.status}` }
    } catch (e) {
      return navigator.onLine
        ? { status: 'failed', reason: `${e}` }
        : { status: 'offline' }
    }
  }

  // ?url= opens a text file from another site, fetched while the editor loads
  // like a shared program. The link must be https, on a site that lets other
  // sites read the file (CORS), as raw.githubusercontent.com does.
  // `vite dev` refuses ?url= (its own asset suffix): try it on a build.
  const linkedProgramUrl = ownUrl.searchParams.get('url')
  const linkedProgram = linkedProgramUrl
    ? loadLinkedProgram(linkedProgramUrl)
    : undefined

  type LinkedProgram =
    | { status: 'found'; program: string }
    | { status: 'failed'; message: string }
    | { status: 'offline' }

  // The messages show in a toast, which renders HTML, so they never
  // include the link
  async function loadLinkedProgram(link: string): Promise<LinkedProgram> {
    let https = false
    try {
      https = new URL(link).protocol === 'https:'
    } catch {
      // Not a link at all
    }
    if (!https) {
      return {
        status: 'failed',
        message: 'The editor opens files only from https:// links.',
      }
    }
    try {
      const response = await fetch(link)
      if (response.ok) {
        return { status: 'found', program: await response.text() }
      }
      return {
        status: 'failed',
        message: `Couldn’t open the linked file (status ${response.status}).`,
      }
    } catch {
      return navigator.onLine
        ? {
            status: 'failed',
            message:
              'Couldn’t open the linked file. Its site may not let other sites read it.',
          }
        : { status: 'offline' }
    }
  }

  let showFrame = $state(!ownUrl.searchParams.has('standalone'))
  // `no-examples` predates the docs sidebar; existing embeds use it to hide the sidebar
  const showDocsToggle = !ownUrl.searchParams.has('no-examples')
  const docsUrl = 'https://legalese.com/l4'
  const docsOrigin = new URL(docsUrl).origin
  let showSidebar = $state(false)
  // The docs iframe stays mounted once opened, so reopening keeps the reader's place
  let docsOpened = $state(false)
  // Offline, the sidebar says so instead of showing the browser's error page,
  // until the reader opens it again or clicks Try again
  let docsFrameMounted = $state(false)

  function loadDocs() {
    if (navigator.onLine) docsFrameMounted = true
  }
  let docsFrame: HTMLIFrameElement | undefined = $state(undefined)
  let showVisualizer = $state(false)
  let rightPaneView:
    | 'ladder'
    | 'inspector'
    | 'stategraph'
    | 'ask'
    | 'ontology' = $state('ladder')
  /** What the right pane showed before the ontology: the Inspector button goes back to it. */
  let paneBeforeOntology: 'ladder' | 'inspector' | 'stategraph' | 'ask' =
    'ladder'
  let OntologyView: typeof OntologyViewComponent | undefined = $state()
  let ontology: Ontology | undefined = $state()
  let ontologyNote: string | undefined = $state()
  let ontologyMessage = $state('Loading…')
  /** Bumped when the editor gets another file, so the ontology starts at the top-left again. */
  let ontologyFile = $state(0)
  /** The file's URI as the ontology names it, to show where something is written. */
  const ontologyRoot = $derived(
    ontology?.modules.find((m) => m.role === 'root')?.uri
  )
  // What the "Show state graph" lens last answered; shown when rightPaneView is 'stategraph'
  let stateGraph: { name: string; dot: string } | null = $state(null)
  // Set when an edit made the rule unfindable; the pane keeps the last picture and says so
  let stateGraphStale: string | null = $state(null)
  // The rule the state-graph pane is showing, so didChange can redraw it. The
  // wasm producer's lens addresses the rule by name (args [verDocId, name]);
  // the language server's by the DECIDE's 1-indexed start position (args
  // [verDocId, srcPos]), which trackSrcPos moves along under each edit.
  let stateGraphTarget: { uri: string; address: string | SrcPos } | null = null
  // Bumped on every lens click and every refresh sent; a refresh applies its
  // reply only if the value is still the one it captured, so a reply for a
  // superseded target (a click on another rule, or a later edit) is dropped
  // instead of overwriting the fresher picture.
  let stateGraphGeneration = 0
  // `l4.stateGraph` sent straight to the server (or the wasm shim), bypassing
  // the command middleware: the click's branch there also switches panes.
  const ExecuteStateGraphRequest = makeL4RpcRequestType<
    { command: string; arguments: unknown[] },
    StateGraphResponse
  >('workspace/executeCommand')
  let inspectorPanel: InspectorPanel | undefined = $state(undefined)
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  let paneGroup: any = $state()

  // Reactive statement to handle visualizer state changes
  $effect(() => {
    if (
      showVisualizer &&
      paneGroup &&
      typeof paneGroup.setSizes === 'function'
    ) {
      // Try to use the API if available
      setTimeout(() => {
        if (paneGroup && typeof paneGroup.setSizes === 'function') {
          paneGroup.setSizes([50, 50])
        }
      }, 0)
    }
  })

  /***********************************
        UI-related vars
  ************************************/

  /* svelte doesn't realize that there will be a div ready for use in either of the branches so 
  we force it to accept it */
  let editorElement: HTMLDivElement = $state(
    undefined as unknown as HTMLDivElement
  )
  let errorMessage: string | undefined = $state(undefined)

  /***********************************
          The ladder and the Interview
  ************************************/

  let backendApi: LadderBackendApi
  let ladderInfo: RenderAsLadderInfo | undefined
  let ladderModel: LadderModel | undefined = $state.raw()
  let ladderError: string | undefined = $state()
  /** Answers to hand the next ladder drawn (the Interview's "Decision graph"). */
  let pendingAnswers: ReadonlyMap<string, UBoolValue> | undefined

  /** The rule the Interview asks about: the "Interview" lens's arguments, and the document it is in. */
  interface AskRule {
    fnName: string
    srcPos?: SrcPos
    verDocId: { uri: string; version: number }
  }
  let askRule: AskRule | undefined = $state.raw()
  let askModel: AskModel | undefined = $state.raw()

  /** The planner declines a rule that may refuse to answer: the ladder then gives no verdict. */
  async function declineOf(
    info: RenderAsLadderInfo
  ): Promise<string | undefined> {
    try {
      const r = await monacoL4LangClient?.sendRequest(QueryPlanRequestType, {
        fnName: info.funDecl.name.label,
        bindings: {},
        verDocId: info.verDocId,
      })
      return r && 'kind' in r && r.kind === 'declined' ? r.error : undefined
    } catch {
      return undefined
    }
  }

  function askBackend(rule: AskRule): AskBackend {
    return {
      ask: async (values, answers) => {
        const r = await monacoL4LangClient?.sendRequest(AskRequestType, {
          fnName: rule.fnName,
          values,
          answers,
          verDocId: rule.verDocId,
          srcPos: rule.srcPos ?? { line: 0, column: 0 },
        })
        if (!r)
          throw new Error('No question for this rule: does the file check?')
        return r
      },
    }
  }

  function openAskMe(args: unknown[]) {
    const verDocId = args[0] as { uri: string; version: number }
    // The language server's lens gives [doc, position, name]; the browser's, [doc, name, false].
    const srcPos =
      typeof args[1] === 'object' && args[1] !== null
        ? (args[1] as SrcPos)
        : undefined
    const fnName = String(typeof args[1] === 'string' ? args[1] : args[2])
    const rule: AskRule = { fnName, srcPos, verDocId }
    const same = askRule?.fnName === fnName && askModel !== undefined
    askRule = rule
    if (same) void askModel!.setBackend(askBackend(rule))
    else askModel = new AskModel(askBackend(rule))
    rightPaneView = 'ask'
    showVisualizer = true
  }

  /** An edit: the Interview works its route out again on the new text, keeping its answers. */
  const followAskEdit = debounce((verDocId: VersionedDocId) => {
    const rule = askRule
    if (!rule || !askModel || rule.verDocId.uri !== verDocId.uri) return
    askRule = { ...rule, verDocId }
    void askModel.setBackend(askBackend(askRule))
  }, 400)

  async function showOnLadder(answers: Map<string, UBoolValue>) {
    const rule = askRule
    if (!rule) return
    pendingAnswers = answers
    const model = editor?.getModel()
    const verDocId = model
      ? { uri: model.uri.toString(), version: model.getVersionId() }
      : rule.verDocId
    await vscode.commands.executeCommand(
      'l4.visualize',
      verDocId,
      rule.srcPos ?? rule.fnName,
      false
    )
    rightPaneView = 'ladder'
  }

  function unfold(unique: number) {
    if (!ladderInfo || !backendApi) return
    void new L4Connection(backendApi)
      .inlineExprs([unique], ladderInfo.verDocId)
      .catch((e: unknown) => {
        ladderError = e instanceof Error ? e.message : String(e)
      })
  }

  /******************************
      VizInfo Payload Decoder
  *******************************/

  const decodeVizInfo = makeVizInfoDecoder()

  /**********************************
      Debounced run visualize cmd
  ***********************************/

  const debouncedVisualize = debounce(async (verDocId: VersionedDocId) => {
    await vscode.commands.executeCommand(
      // TODO: Should probably put the command in the viz-expr package
      'l4.visualize',
      verDocId
    )
  }, 150)

  // The state-graph pane's own redraw. Position tracking has already happened
  // in didChange (it must see every change); only the request is debounced.
  const debouncedStateGraphRefresh = debounce(
    async (verDocId: VersionedDocId) => {
      if (!monacoL4LangClient || !stateGraphTarget) return
      const target = stateGraphTarget
      const generation = ++stateGraphGeneration
      try {
        const reply = await monacoL4LangClient.sendRequest(
          ExecuteStateGraphRequest,
          { command: 'l4.stateGraph', arguments: [verDocId, target.address] }
        )
        // Superseded while in flight: a click or a later edit owns the pane now
        if (generation !== stateGraphGeneration) return
        if (isStateGraphResponse(reply)) {
          stateGraph = { name: reply.name, dot: reply.dot }
          stateGraphStale = null
        } else if (isStateGraphFailure(reply) && !stateGraphTargetGone(reply)) {
          // The wasm shim could not check the file: it does not parse right
          // now, which is where every edit passes through. Keep the picture
          // and the target; the next edit asks again.
          stateGraphStale =
            'Waiting for the file to parse; this is the rule as it last checked.'
        } else {
          // The wasm shim answers notFound (or null) when the rule is gone
          // or has no graph
          stateGraphTarget = null
          stateGraphStale =
            'No state graph for this rule after that edit. Press "Show state graph" again to redraw.'
        }
      } catch (e) {
        if (generation !== stateGraphGeneration) return
        if (stateGraphTargetGone(e)) {
          // The language server refuses when no regulative rule starts there
          stateGraphTarget = null
          stateGraphStale = `No state graph at the rule's position after that edit (${
            e instanceof Error ? e.message : String(e)
          }). Press "Show state graph" again to redraw.`
        } else {
          // "Could not check": transient, as above
          stateGraphStale =
            'Waiting for the file to parse; this is the rule as it last checked.'
        }
      }
    },
    150
  )

  // /**************************
  //       Monadco
  // ****************************/

  const code2ProtocolConverter = createCodeConverter()

  let editor: monaco.editor.IStandaloneCodeEditor | undefined
  let monacoL4LangClient: MonacoL4LanguageClient | undefined
  let monacoErrorLens: MonacoErrorLens | undefined
  let commandDisposables: { dispose(): void }[] = [] // and the proofs' hover
  let lspConnection: LspConnectionResult | undefined

  // Slice the directive body — inclusive [start.line .. end.line]
  // source-line range, joined by '\n' — out of the editor's monaco
  // model. Both `SrcPos`es are 1-indexed; `getLineContent` is also
  // 1-indexed, so we can pass them through directly. Returns '' when
  // the model is unavailable.
  function sliceBodyFromModel(
    model: monaco.editor.ITextModel | null,
    range: DirectiveResult['range']
  ): string {
    if (!model) return ''
    const total = model.getLineCount()
    const start = Math.max(1, range.start.line)
    const end = Math.min(total, range.end.line)
    if (end < start) return ''
    const lines: string[] = []
    for (let ln = start; ln <= end; ln++) {
      lines.push(model.getLineContent(ln))
    }
    return lines.join('\n')
  }

  // TODO: Need to refactor this --- too long
  onMount(async () => {
    const { initServices } = await import(
      'monaco-languageclient/vscode/services'
    )
    const { LogLevel } = await import('@codingame/monaco-vscode-api')
    const { CloseAction, ErrorAction } = await import(
      'vscode-languageclient/browser.js'
    )
    const { MonacoLanguageClient } = await import('monaco-languageclient')
    const { useWorkerFactory } = await import(
      'monaco-languageclient/workerFactory'
    )
    const { ConsoleLogger } = await import('monaco-languageclient/tools')

    // Get the LSP connection configuration
    const lspConfig = getDefaultConfig()

    const runClient = async () => {
      console.log('🚀 runClient() STARTING - LSP client initialization')
      const logger = new ConsoleLogger(LogLevel.Debug)

      await initServices(
        {
          loadThemes: true,
          userConfiguration: {
            json: JSON.stringify({
              'editor.semanticHighlighting.enabled': true,
              'editor.experimental.asyncTokenization': true,
              'editor.lightbulb.enabled': 'on',
              'editor.codeLens': true, // Enable code lenses for visualization actions
            }),
          },
          serviceOverrides: {},
        },
        {
          htmlContainer: editorElement,
          logger,
        }
      )

      useWorkerFactory({
        workerLoaders: {
          TextEditorWorker: () =>
            new Worker(
              new URL(
                '@codingame/monaco-vscode-editor-api/esm/vs/editor/editor.worker.js',
                import.meta.url
              ),
              { type: 'module' }
            ),
        },
        logger,
      })

      // register the jl4 language with Monaco
      monaco.languages.register({
        id: 'jl4',
        extensions: ['.jl4'],
        aliases: ['JL4', 'jl4'],
      })

      // Monarch tokenizer — required for monaco.editor.colorize() in the inspector panel.
      // Semantic tokens (from LSP) handle editor highlighting; this covers standalone colorization.
      // Token definitions from @repo/l4-highlight (canonical source: jl4-core/src/L4/Lexer.hs)
      monaco.languages.setMonarchTokensProvider(
        'jl4',
        monarchTokensProvider() as monaco.languages.IMonarchLanguage
      )

      monaco.editor.defineTheme('jl4Theme', {
        base: 'vs',
        inherit: true,
        rules: [
          {
            token: 'directive',
            foreground: L4_COLORS.directive,
            fontStyle: 'bold',
          }, // #EVAL, #ASSERT etc.
          { token: 'annotation', foreground: 'ffbd33' }, // @nlg, @ref etc.
          { token: 'keyword', foreground: L4_COLORS.keyword }, // L4 keywords
          { token: 'type.identifier', foreground: L4_COLORS.identifier }, // uppercase non-keywords
          { token: 'variable.name', foreground: L4_COLORS.variable }, // backtick identifiers
          { token: 'variable', foreground: L4_COLORS.variable }, // names, as the language server colours them
          { token: 'string', foreground: L4_COLORS.string },
          { token: 'number', foreground: L4_COLORS.number },
          { token: 'operator', foreground: L4_COLORS.operator }, // operators
          {
            token: 'comment',
            foreground: L4_COLORS.comment,
            fontStyle: 'italic',
          },
        ],
        encodedTokensColors: [],
        colors: {
          // The following is the hex version of the --primary css variable in the default ladder diagram theme (modulo rounding error)
          // TODO: Would be better to reference our --primary css variable directly if possible
          'editor.foreground': '#104e64',
          foreground: '#104e64',
        },
      })

      // The program to open with: a #program= fragment, else ?program=, else
      // the file ?url= links to, else the shared ?id=, else the program saved
      // in this browser, else the starter program
      const linked = await linkedProgram
      const shared = await sharedProgram
      let queryProgram: string | undefined
      const programParam = ownUrl.searchParams.get('program')
      if (programParam) {
        try {
          queryProgram = decodeURIComponent(programParam)
        } catch (e) {
          logger.error(`could not decode program from url param, error: ${e}`)
        }
      }
      const fragmentProgram = programFromFragment(ownUrl)
      const initialProgram =
        fragmentProgram ??
        queryProgram ??
        (linked?.status === 'found' ? linked.program : undefined) ??
        (shared?.status === 'found' && shared.program
          ? shared.program
          : ((keepsProgram ? loadSavedProgram() : undefined) ?? starterProgram))

      editor = monaco.editor.create(editorElement, {
        value: initialProgram,
        language: 'jl4',
        automaticLayout: true,
        wordBasedSuggestions: 'currentDocument',
        theme: 'jl4Theme',
        'semanticHighlighting.enabled': true,
        glyphMargin: true, // Required for gutter icons
        codeLens: true, // Enable code lenses for visualization actions
      })

      refreshHistoryButtons(true)
      editor.onDidChangeModelContent((event) => {
        refreshHistoryButtons(event.isFlush)
        scheduleSave()
        // Another file (loaded, or opened from a link): the ontology starts again.
        if (event.isFlush) {
          ontology = undefined
          ontologyNote = undefined
          ontologyFile++
        }
        if (showVisualizer && rightPaneView === 'ontology') scheduleOntology()
      })

      // Prevent the suggestion widget from auto-popping after Enter (new line).
      // When the widget IS visible, this command doesn't fire so Enter still accepts suggestions.
      editor.addCommand(
        monaco.KeyCode.Enter,
        () => {
          editor?.trigger('keyboard', 'type', { text: '\n' })
          editor?.trigger('', 'hideSuggestWidget', null)
        },
        '!suggestWidgetVisible'
      )

      // Add comment/uncomment action to context menu
      editor.addAction({
        id: 'toggle-line-comment',
        label: 'Toggle Line Comment',
        keybindings: [monaco.KeyMod.CtrlCmd | monaco.KeyCode.Slash],
        contextMenuGroupId: 'modification',
        contextMenuOrder: 1.5,
        run: (ed) => {
          const selection = ed.getSelection()
          if (!selection) return

          const model = ed.getModel()
          if (!model) return

          const startLineNumber = selection.startLineNumber
          const endLineNumber = selection.endLineNumber

          // Check if all selected lines are commented
          let allCommented = true
          for (
            let lineNumber = startLineNumber;
            lineNumber <= endLineNumber;
            lineNumber++
          ) {
            const lineContent = model.getLineContent(lineNumber)
            const trimmedContent = lineContent.trim()
            if (trimmedContent !== '' && !trimmedContent.startsWith('--')) {
              allCommented = false
              break
            }
          }

          const edits: monaco.editor.IIdentifiedSingleEditOperation[] = []

          for (
            let lineNumber = startLineNumber;
            lineNumber <= endLineNumber;
            lineNumber++
          ) {
            const lineContent = model.getLineContent(lineNumber)
            const trimmedContent = lineContent.trim()

            // Skip empty lines
            if (trimmedContent === '') continue

            if (allCommented) {
              // Uncomment: remove '--' and following space if present
              const match = lineContent.match(/^(\s*)--\s?/)
              if (match) {
                edits.push({
                  range: new monaco.Range(
                    lineNumber,
                    1,
                    lineNumber,
                    match[0].length + 1
                  ),
                  text: match[1], // Remove the comment prefix
                })
              }
            } else {
              // Comment: add '--' at the beginning of the line
              edits.push({
                range: new monaco.Range(lineNumber, 1, lineNumber, 1),
                text: '-- ',
              })
            }
          }

          if (edits.length > 0) {
            ed.executeEdits('toggle-comment', edits)
          }
        },
      })

      // Set up Monaco Error Lens
      monacoErrorLens = new MonacoErrorLens(
        editor,
        monacoModuleWrapperForErrorLens,
        {
          enableInlineMessages: true,
          enableLineHighlights: true,
          enableGutterIcons: true,
          followCursor: 'allLines',
          messageTemplate: '{message}',
          maxMessageLength: 150,
          updateDelay: 200,
        }
      )

      if (shared?.status === 'missing') {
        logger.debug('no such session - deleting search param')
        ownUrl.searchParams.delete('id')
        history.pushState(null, '', ownUrl)
      } else if (shared?.status === 'failed') {
        logger.error(
          `could not load session ${sharedProgramId}, ${shared.reason}`
        )
        toast.push('Could not load the shared program. Reload to try again.')
      } else if (shared?.status === 'offline') {
        // The id stays in the address, so a reload tries again
        toast.push(
          'You’re offline, so the shared program can’t open. Reload to try again once you’re back online.',
          { duration: 8000 }
        )
      }

      // As with ?id=, the link stays in the address until the first edit,
      // so a reload opens the file again
      if (linked?.status === 'failed') {
        logger.error(`could not open ${linkedProgramUrl}: ${linked.message}`)
        toast.push(linked.message, { duration: 8000 })
      } else if (linked?.status === 'offline') {
        toast.push(
          'You’re offline, so the linked file can’t open. Reload to try again once you’re back online.',
          { duration: 8000 }
        )
      }

      if (programParam) {
        ownUrl.searchParams.delete('program')
        history.replaceState(null, '', ownUrl)
      }

      if (fragmentProgram !== undefined) {
        clearProgramFragment()
      }

      persistSession = async () => {
        if (!editor || !sessionUrl) return undefined
        const bufferContent: string = editor.getValue()
        try {
          const headers: Record<string, string> = {
            'Content-Type': 'application/json',
          }
          if (turnstileSiteKey) {
            headers['X-Turnstile-Token'] = await getTurnstileToken(
              turnstileSiteKey,
              turnstileHost()
            )
          }
          const response = await fetch(sessionUrl, {
            method: 'POST',
            headers,
            body: JSON.stringify(bufferContent),
          })
          logger.debug('sent POST for session')
          if (!response.ok) {
            logger.error(`session POST failed with status ${response.status}`)
            return undefined
          }
          const newSessionId: string = await response.json()
          if (newSessionId) {
            logger.debug(`new session id: ${newSessionId}`)
            return newSessionId
          } else {
            logger.error(`response was not present`)
            return undefined
          }
        } catch (e) {
          logger.error(`could not persist session, error: ${e}`)
          return undefined
        }
      }

      // Start the language server (WASM, in the browser)
      await initLspConnection(logger, lspConfig)
    }

    /**
     * Initialize the LSP connection using the connection factory.
     */
    const initLspConnection = async (
      logger: ConsoleLogger,
      config: ReturnType<typeof getDefaultConfig>
    ): Promise<void> => {
      try {
        logger.info(`[L4 LSP] Connecting to WASM ${config.wasmVersion}`)

        lspConnection = await createLspConnection(config)

        logger.info('[L4 LSP] Connected via wasm')

        const languageClient = createLanguageClient(
          logger,
          lspConnection.transports
        )
        await languageClient.start()

        // A hover of its own beside the language client's, which it does not
        // hold up: Monaco shows each when it is ready
        const { prover } = lspConnection
        if (prover)
          commandDisposables.push(
            monaco.languages.registerHoverProvider('jl4', {
              provideHover: async (model, { lineNumber, column }) => {
                const at = { line: lineNumber - 1, character: column - 1 }
                const text = model.getValue()
                const proof = await prover.hover(text, at)
                if (!proof || model.isDisposed() || model.getValue() !== text)
                  return undefined
                const { start, end } = proof.range
                return {
                  contents: [{ value: proof.markdown }],
                  range: new monaco.Range(
                    start.line + 1,
                    start.character + 1,
                    end.line + 1,
                    end.character + 1
                  ),
                }
              },
            })
          )

        // Handle connection close
        lspConnection.transports.reader.onClose(() => {
          logger.info('[L4 LSP] Connection closed')
          languageClient.dispose()
        })
      } catch (error) {
        logger.error(`[L4 LSP] Failed to connect: ${error}`)
        throw error
      }
    }

    /**********************************
           makeLadderFlow
    ***********************************/

    const makeLadderFlow = async (next: RenderAsLadderInfo): Promise<void> => {
      // The same rule after an edit keeps its answers, by atomId.
      const sameRule =
        ladderInfo !== undefined &&
        ladderInfo.funDecl.name.label === next.funDecl.name.label
      const carried =
        pendingAnswers ?? (sameRule ? ladderModel?.answers() : undefined)
      const folds = sameRule ? ladderModel?.foldedCalls() : undefined
      pendingAnswers = undefined
      const m = new LadderModel(next.funDecl, {
        l4Connection: new L4Connection(backendApi),
        verDocId: next.verDocId,
      })
      if (carried) m.applyAnswers(carried)
      if (folds) m.applyFolds(folds)
      m.setDeclined(await declineOf(next))
      ladderInfo = next
      ladderModel = m
      ladderError = undefined
      // Automatically show visualizer when ladder object is updated
      showVisualizer = true

      // Re-initialize editor after state change
      setTimeout(() => {
        if (editorElement && editor) {
          editor.layout()
        }
      }, 0)
    }

    /**********************************
           createLanguageClient
    ***********************************/

    /** Make MonacoL4LanguageClient and LadderBackendApi */
    const createLanguageClient = (
      logger: ConsoleLogger,
      messageTransports: MessageTransports
    ) => {
      const internalClient = new MonacoLanguageClient({
        name: 'JL4 Language Client',
        clientOptions: {
          // use a language id as a document selector
          documentSelector: ['jl4'],
          // disable the default error handler
          errorHandler: {
            error: () => ({ action: ErrorAction.Continue }),
            closed: () => ({ action: CloseAction.Restart }),
          },
          middleware: showFrame
            ? mkMiddleware(logger, makeLadderFlow)
            : undefined,
        },
        // create a language client connection from the JSON RPC connection on demand
        messageTransports,
      })

      monacoL4LangClient = new MonacoL4LanguageClient(internalClient)

      // When evaluation completes after an edit, update any open inspector sections.
      internalClient.onNotification(
        'l4/directiveResultsUpdated',
        (params: {
          uri: string
          results: Array<{
            directiveId: string
            prettyText: string
            success: boolean | null
            body: string
          }>
        }) => {
          inspectorPanel?.syncSections(params.results, params.uri)
        }
      )

      /**********************************
            Init LadderBackendApi
      ***********************************/
      backendApi = new LadderApiForMonaco(monacoL4LangClient, makeLadderFlow)

      return monacoL4LangClient
    }

    function mkMiddleware(
      logger: ConsoleLogger,
      makeLadderFlow: (ladderInfo: RenderAsLadderInfo) => Promise<void>
    ): Middleware {
      return {
        /* eslint-disable-next-line @typescript-eslint/no-explicit-any */
        executeCommand: async (command: any, args: any, next: any) => {
          // Handle l4.renderResult locally (don't forward to LSP as a command)
          if (command === 'l4.renderResult' && monacoL4LangClient) {
            const [verDocId, srcPos, directiveType] = args as [
              { uri: string; version: number },
              SrcPos,
              string,
            ]
            try {
              const result = await monacoL4LangClient.sendRequest(
                EvalDirectiveResultRequestType,
                { verDocId, srcPos, directiveType }
              )
              if (result) {
                rightPaneView = 'inspector'
                showVisualizer = true
                await tick() // Wait for InspectorPanel to mount if pane was closed
                const directiveId = `${srcPos.line}:${srcPos.column}`
                const directiveResult = result as DirectiveResult
                const body = sliceBodyFromModel(
                  editor?.getModel() ?? null,
                  directiveResult.range
                )
                const fileUri =
                  editor?.getModel()?.uri.toString() ?? verDocId.uri
                inspectorPanel?.addOrScrollToResult(
                  directiveId,
                  srcPos,
                  directiveResult,
                  body,
                  fileUri
                )
              }
            } catch (e) {
              logger.error(`l4.renderResult failed: ${e}`)
            }
            return
          }

          logger.debug(`trying to execute command ${command}`)
          const responseFromLangServer = await next(command, args)

          logger.debug(
            `received response from language server ${JSON.stringify(responseFromLangServer)}`
          )
          if (responseFromLangServer === null) {
            logger.info('language server returned `null`, so doing nothing')
            return
          }

          // "Show state graph": the answer is { name, dot }, not a ladder
          // payload, so it must not reach the decoder below.
          if (command === 'l4.stateGraph') {
            if (isStateGraphResponse(responseFromLangServer)) {
              const [verDocId, address] = args as [
                { uri: string },
                string | SrcPos,
              ]
              stateGraphTarget = { uri: verDocId.uri, address }
              stateGraphGeneration++
              stateGraphStale = null
              stateGraph = {
                name: responseFromLangServer.name,
                dot: responseFromLangServer.dot,
              }
              rightPaneView = 'stategraph'
              showVisualizer = true
            } else {
              logger.error(
                `l4.stateGraph returned no dot: ${JSON.stringify(responseFromLangServer)}`
              )
            }
            return
          }

          // Handle the "cleared" response when a function is deleted during auto-refresh
          const maybeClearedResponse = responseFromLangServer as {
            cleared?: boolean
            reason?: string
          }
          if (maybeClearedResponse.cleared) {
            logger.info(
              `Visualization cleared: ${maybeClearedResponse.reason || 'unknown reason'}`
            )
            // Reset to placeholder state - ladder will show empty/loading
            ladderModel = undefined
            ladderInfo = undefined
            if (rightPaneView === 'ladder') showVisualizer = false
            return
          }

          const decoded = decodeVizInfo(responseFromLangServer)
          // TODO: Can improve this later
          switch (decoded._tag) {
            case 'Right':
              if (decoded.right) {
                const renderLadderInfo: RenderAsLadderInfo = decoded.right
                await makeLadderFlow(renderLadderInfo)
                // A lens click ([verDocId, name, simplify]) brings the ladder
                // forward; the auto-refresh after an edit ([verDocId]) redraws
                // it in place and must not evict the state-graph pane, which
                // is being redrawn from the same edit (see didChange).
                if (rightPaneView !== 'stategraph' || args.length > 1) {
                  rightPaneView = 'ladder'
                }
              }
              break
            case 'Left':
              errorMessage = `Internal error: Failed to decode response. Please report this to the JL4 developers. ${decoded?.left}`
              ladderError = errorMessage
              break
          }
        },
        didChange: async (event, next) => {
          await next(event)

          // Once edited, the program is no longer the shared or linked one
          const ownUrl: URL = new URL(window.location.href)
          if (ownUrl.searchParams.has('id') || ownUrl.searchParams.has('url')) {
            ownUrl.searchParams.delete('id')
            ownUrl.searchParams.delete('url')
            history.pushState(null, '', ownUrl)
          }

          if (persistButtonBlocked) {
            persistButtonBlocked = false
          }

          // YM: I don't like using middleware when, as far as I can see, we aren't really using the intercepting capabilities of middleware.
          // Also, I don't like how I'm lumping different things / concerns in the didChange handler.
          // But I guess this is fine for now. I should just put in the effort to refactor it if I really care about this.
          const verDocId: VersionedDocId =
            code2ProtocolConverter.asVersionedTextDocumentIdentifier(
              event.document
            )
          debouncedVisualize(verDocId)
          followAskEdit(verDocId)

          // The state-graph pane redraws too. A position-addressed target is
          // followed through the edit first; if the edit swallowed it, the
          // pane keeps its last picture, says so, and waits for the next click.
          if (stateGraphTarget && stateGraphTarget.uri === verDocId.uri) {
            if (typeof stateGraphTarget.address !== 'string') {
              const moved = trackSrcPos(
                stateGraphTarget.address,
                event.contentChanges
              )
              if (!moved) {
                stateGraphTarget = null
                stateGraphGeneration++ // an in-flight refresh must not undo the notice
                stateGraphStale =
                  'The rule this graph was drawn from was edited away. Press "Show state graph" again to redraw.'
                return
              }
              stateGraphTarget.address = moved
            }
            debouncedStateGraphRefresh(verDocId)
          }
        },
      }
    }
    console.log('📍 About to call runClient()')
    await runClient()
    console.log('✅ runClient() completed')

    // The "Interview" lens shows Ask in the right column, in place of what is there (the
    // ladder, the inspector), as those replace it. jl4-web has no Deploy tab: that lens says so.
    commandDisposables.push(
      vscode.commands.registerCommand('l4.askMe', (...args: unknown[]) =>
        openAskMe(args)
      ),
      vscode.commands.registerCommand('l4.showDeployPreview', () =>
        toast.push('Deploy previews are in the L4 extension for VS Code.')
      )
    )
  })

  onDestroy(() => {
    for (const d of commandDisposables) d.dispose()
    commandDisposables = []

    if (monacoErrorLens) {
      monacoErrorLens.dispose()
      monacoErrorLens = undefined
    }

    // YM: I'm not sure that this is necessary --- just adding it for now because I've seen examples on GitHub that do this.
    // I'll look into this more in the future.
    if (editor) {
      editor.dispose()
      editor = undefined
    }

    if (monacoL4LangClient) {
      monacoL4LangClient.dispose?.()
      monacoL4LangClient = undefined
    }

    // Dispose LSP connection
    if (lspConnection) {
      lspConnection.dispose()
      lspConnection = undefined
    }
  })

  async function handlePersist() {
    if (!persistSession) return undefined

    persistButtonBlocked = true
    try {
      const sessionId = await persistSession()
      return sessionId
    } finally {
      persistButtonBlocked = false
    }
  }

  async function handleVizualiser() {
    // From the ontology, the Inspector button goes back to what the pane showed before.
    if (showVisualizer && rightPaneView === 'ontology') {
      rightPaneView = paneBeforeOntology
      return
    }
    showVisualizer = !showVisualizer
    // Re-initialize editor after state change
    setTimeout(() => {
      if (editorElement && editor) {
        editor.layout()
      }
    }, 0)
  }

  /** The Data Model button: shows the file's types and actors in the right pane, or closes it. */
  function handleOntology() {
    if (showVisualizer && rightPaneView === 'ontology') {
      showVisualizer = false
      rightPaneView = paneBeforeOntology
    } else {
      if (rightPaneView !== 'ontology') paneBeforeOntology = rightPaneView
      rightPaneView = 'ontology'
      showVisualizer = true
      if (!OntologyView)
        void import('l4-ladder-visualizer/ontology').then(
          (m) => (OntologyView = m.OntologyView)
        )
      void fetchOntology()
    }
    setTimeout(() => editor?.layout(), 0)
  }

  const scheduleOntology = debounce(() => void fetchOntology(), 400)
  let ontologySeq = 0

  async function fetchOntology() {
    const model = editor?.getModel()
    if (!monacoL4LangClient || !model) return
    const seq = ++ontologySeq
    try {
      const res = await monacoL4LangClient.sendRequest(OntologyRequestType, {
        verDocId: { uri: model.uri.toString(), version: model.getVersionId() },
      })
      if (seq !== ontologySeq) return
      if (res?.ok && res.ontology) {
        ontology = res.ontology
        ontologyNote = undefined
      } else if (ontology) {
        // Keep what the file looked like when it last checked.
        ontologyNote = 'The file has errors: this is how it last checked.'
      } else if (res?.ontology) {
        ontology = res.ontology
        ontologyNote = 'The file has errors: this shows what checks.'
      } else {
        ontologyMessage = 'This file does not check yet.'
      }
    } catch (e) {
      if (seq !== ontologySeq) return
      console.warn(`l4/ontology failed: ${e}`)
      if (ontology)
        ontologyNote = 'The file has errors: this is how it last checked.'
      else ontologyMessage = 'This file does not check yet.'
    }
  }

  // Most of a share's wait is the Turnstile check, so it starts when the
  // pointer reaches Share (or Share gets focus) rather than on the click
  function warmUpShare() {
    if (turnstileSiteKey && navigator.onLine) {
      warmUpTurnstileToken(turnstileSiteKey, turnstileHost())
    }
  }

  function turnstileHost(): TurnstileHost {
    return {
      element: turnstileElement,
      onInteractionChange: (needed) => {
        turnstileNeedsClick = needed
      },
    }
  }

  // Offline, Share says so and the reader tries again later. As with the docs
  // and shared links, nothing that needs a connection runs by itself once the
  // connection is back.
  async function handleShare() {
    if (!navigator.onLine) {
      shareStatus = 'offline'
      return
    }
    shareStatus = 'working'
    const sessionId = await handlePersist()
    if (!sessionId) {
      shareStatus = navigator.onLine ? 'failed' : 'offline'
      return
    }
    shareLink = `${window.location.origin}${window.location.pathname}?id=${sessionId}`
    window.history.pushState(null, '', shareLink)
    shareStatus = 'ready'

    // The panel covers desktops; phones have a share sheet worth opening
    if (navigator.share && window.matchMedia('(pointer: coarse)').matches) {
      navigator
        .share({
          url: shareLink,
          text: 'L4 document',
        })
        .catch(() => {})
    }
  }

  function triggerHistory(action: 'undo' | 'redo') {
    if (!editor) return
    editor.focus()
    editor.trigger('toolbar', action, null)
  }

  // Undo and redo move the model's alternative version id back and forth, and
  // a new edit gives it a new highest value. Replacing the whole program
  // (setValue) clears the undo stack, so the buttons start over.
  function refreshHistoryButtons(startOver: boolean) {
    const versionId = editor?.getModel()?.getAlternativeVersionId() ?? 0
    if (startOver) firstVersionId = lastVersionId = versionId
    lastVersionId = Math.max(lastVersionId, versionId)
    canUndo = versionId > firstVersionId
    canRedo = versionId < lastVersionId
  }

  // Saved half a second after the last edit, and straight away when the page
  // is hidden (another tab, a closed window)
  let saveTimer: ReturnType<typeof setTimeout> | undefined

  function scheduleSave() {
    if (!keepsProgram) return
    clearTimeout(saveTimer)
    saveTimer = setTimeout(saveNow, 500)
  }

  function saveNow() {
    clearTimeout(saveTimer)
    saveTimer = undefined
    if (editor) saveProgram(editor.getValue())
  }

  function handleVisibilityChange() {
    if (document.visibilityState === 'hidden' && saveTimer !== undefined) {
      saveNow()
    }
  }

  function toggleSidebar() {
    showSidebar = !showSidebar
    docsOpened ||= showSidebar
    if (showSidebar) loadDocs()
  }

  // The docs in the sidebar ask whether they're in the editor (l4-docs-hello).
  // Once told, their "Run code" buttons send the example here
  // (l4-open-program) instead of opening a new tab.
  function handleDocsMessage(event: MessageEvent) {
    if (event.origin !== docsOrigin) return
    if (!docsFrame || event.source !== docsFrame.contentWindow) return
    if (event.data?.type === 'l4-docs-hello') {
      docsFrame.contentWindow?.postMessage(
        { type: 'l4-editor-host' },
        docsOrigin
      )
    } else if (
      event.data?.type === 'l4-open-program' &&
      typeof event.data.program === 'string'
    ) {
      openDocsExample(event.data.program)
    }
  }

  function openDocsExample(program: string) {
    const model = editor?.getModel()
    if (!editor || !model) return
    // An edit rather than setValue, so undo brings back the previous program
    editor.pushUndoStop()
    editor.executeEdits('docs-example', [
      { range: model.getFullModelRange(), text: program },
    ])
    editor.pushUndoStop()
    editor.setPosition({ lineNumber: 1, column: 1 })
    editor.revealLine(1)
    inspectorPanel?.clear()
    // Below 1024px the sidebar covers the editor
    if (window.matchMedia('(max-width: 1023px)').matches) {
      showSidebar = false
    }
    toast.push('Opened the example. Undo brings back your program.', {
      duration: 6000,
    })
  }

  // A program too long for an 8 KB URL limit comes in the fragment,
  // which never leaves the browser: #program=<encodeURIComponent(program)>
  function programFromFragment(url: URL): string | undefined {
    const encoded = url.hash.match(/^#program=(.*)$/)?.[1]
    if (encoded === undefined) return undefined
    try {
      return decodeURIComponent(encoded)
    } catch (e) {
      console.error(`could not decode program from url fragment, error: ${e}`)
      return undefined
    }
  }

  function clearProgramFragment() {
    const url = new URL(window.location.href)
    url.hash = ''
    history.replaceState(null, '', url)
  }

  // The docs open examples in a tab named l4-code. When that tab already
  // shows the editor, a new #program= changes only the fragment, so the page
  // doesn't load again.
  function handleHashChange() {
    if (!editor) return
    const program = programFromFragment(new URL(window.location.href))
    if (program === undefined) return
    clearProgramFragment()
    openDocsExample(program)
  }

  function handleLoadFile() {
    // Create a hidden file input
    const input = document.createElement('input')
    input.type = 'file'
    input.accept = '.l4'
    input.style.display = 'none'

    input.onchange = (event) => {
      const file = (event.target as HTMLInputElement).files?.[0]
      if (file && editor) {
        const reader = new FileReader()
        reader.onload = (e) => {
          const content = e.target?.result as string
          if (content && editor) {
            editor.setValue(content)
            inspectorPanel?.clear()
            // Clear any URL parameters since we're loading a new file
            const ownUrl = new URL(window.location.href)
            if (
              ownUrl.searchParams.has('id') ||
              ownUrl.searchParams.has('url')
            ) {
              ownUrl.searchParams.delete('id')
              ownUrl.searchParams.delete('url')
              history.pushState(null, '', ownUrl)
            }
          }
        }
        reader.readAsText(file)
      }
      // Clean up the input element
      document.body.removeChild(input)
    }

    // Add to DOM, click, and it will be cleaned up in the onchange handler
    document.body.appendChild(input)
    input.click()
  }

  async function handleSaveFile() {
    if (!editor) return

    const content = editor.getValue()

    // Extract filename from first section if available
    let filename = 'Rules as Code'
    const sectionMatch = content.match(/^\u00a7\s*`([^`]+)`/m)
    if (sectionMatch && sectionMatch[1]) {
      // Clean the section name for use as filename
      filename = sectionMatch[1].trim().replace(/[<>:"/\\|?*]/g, '_') // Replace invalid filename characters
    } else {
      // Fallback to timestamp-based name if no section found
      filename = `Rules as Code ${new Date().toISOString().slice(0, 19).replace(/[:-]/g, '')}`
    }

    // Check if the File System Access API is supported
    if ('showSaveFilePicker' in window) {
      try {
        // Show the save dialog
        const fileHandle = await (
          window as typeof window & {
            showSaveFilePicker: (options: {
              suggestedName: string
              types: Array<{
                description: string
                accept: Record<string, string[]>
              }>
            }) => Promise<FileSystemFileHandle>
          }
        ).showSaveFilePicker({
          suggestedName: `${filename}.l4`,
          types: [
            {
              description: 'L4 files',
              accept: {
                'text/plain': ['.l4'],
              },
            },
          ],
        })

        // Create a writable stream and write the content
        const writable = await fileHandle.createWritable()
        await writable.write(content)
        await writable.close()

        // Success feedback
        toast.push('File saved successfully!')
        return
      } catch (error: unknown) {
        // User cancelled the dialog or other error
        if (error instanceof Error && error.name !== 'AbortError') {
          console.error('Error saving file:', error)
          toast.push('Error saving file. Falling back to download.')
        } else {
          // User cancelled - don't show error
          return
        }
      }
    }

    // Fallback for browsers that don't support File System Access API
    // or if the modern API failed
    const blob = new Blob([content], { type: 'text/plain' })
    const url = URL.createObjectURL(blob)

    // Create a temporary download link
    const link = document.createElement('a')
    link.href = url
    link.download = `${filename}.l4`
    link.style.display = 'none'

    // Trigger download
    document.body.appendChild(link)
    link.click()

    // Clean up
    document.body.removeChild(link)
    URL.revokeObjectURL(url)
  }
</script>

<svelte:window onmessage={handleDocsMessage} onhashchange={handleHashChange} />
<svelte:document onvisibilitychange={handleVisibilityChange} />

{#if showFrame}
  <div class="top-bar">
    <div>
      <h3>L4 Editor</h3>
    </div>
    {#if showDocsToggle}
      <button
        class="fab fab-sidebar {showSidebar ? 'open' : ''}"
        onclick={toggleSidebar}
        aria-label="Toggle the L4 documentation"
        title="L4 documentation"
      >
        <svg
          width="22"
          height="22"
          viewBox="0 0 24 24"
          fill="none"
          stroke="currentColor"
          stroke-width="1.4"
          stroke-linecap="round"
          stroke-linejoin="round"
        >
          <!-- Square with rounded corners -->
          <rect x="2.5" y="2.5" width="19" height="19" rx="4" />
          <!-- Sidebar divider (vertical line) -->
          <line x1="8.5" y1="3.5" x2="8.5" y2="20.5" />
          <!-- Arrowhead pointing left (no stem), shifted right for centering -->
          <polyline class="arrow-left" points="16,9 12,12 16,15" />
          <polyline class="arrow-right" points="13,9 17,12 13,15" />
        </svg>
      </button>
    {/if}
    <div class="spacer"></div>
    <button
      class="fab fab-history"
      onclick={() => triggerHistory('undo')}
      aria-label="Undo"
      title="Undo"
      disabled={!canUndo}
    >
      <svg
        width="18"
        height="18"
        viewBox="0 0 24 24"
        fill="none"
        stroke="currentColor"
        stroke-width="1.4"
        stroke-linecap="round"
        stroke-linejoin="round"
      >
        <polyline points="8,5 3,10 8,15" />
        <path d="M3 10H15A5.5 5.5 0 0 1 15 21H9" />
      </svg>
    </button>
    <button
      class="fab fab-history"
      onclick={() => triggerHistory('redo')}
      aria-label="Redo"
      title="Redo"
      disabled={!canRedo}
    >
      <svg
        width="18"
        height="18"
        viewBox="0 0 24 24"
        fill="none"
        stroke="currentColor"
        stroke-width="1.4"
        stroke-linecap="round"
        stroke-linejoin="round"
      >
        <polyline points="16,5 21,10 16,15" />
        <path d="M21 10H9A5.5 5.5 0 0 0 9 21H15" />
      </svg>
    </button>
    <div class="top-bar-separator"></div>
    <button
      class="fab fab-load-file"
      onclick={handleLoadFile}
      aria-label="Load .l4 file"
      title="Load .l4 file"
    >
      <svg
        width="20"
        height="20"
        style="font-size: 24px; vertical-align: middle; margin-right: 0.3em;"
        viewBox="-4 0 28 24"
        fill="none"
        stroke="currentColor"
        stroke-width="1.3"
        stroke-linecap="round"
        stroke-linejoin="round"
        aria-hidden="true"
        focusable="false"
      >
        <!-- Folder -->
        <path d="M14 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8z" />
        <polyline points="14,2 14,8 20,8" />
        <!-- Arrow pointing up into folder -->
        <polyline points="12,11 12,17" />
        <polyline points="9,14 12,11 15,14" />
      </svg>
      Load file
    </button>
    <button
      class="fab fab-save-file"
      onclick={handleSaveFile}
      aria-label="Save .l4 file"
      title="Save .l4 file"
    >
      <svg
        width="20"
        height="20"
        style="font-size: 24px; vertical-align: middle; margin-right: 0.3em;"
        viewBox="-4 0 28 24"
        fill="none"
        stroke="currentColor"
        stroke-width="1.3"
        stroke-linecap="round"
        stroke-linejoin="round"
        aria-hidden="true"
        focusable="false"
      >
        <!-- Folder -->
        <path d="M14 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8z" />
        <polyline points="14,2 14,8 20,8" />
        <!-- Arrow pointing down from folder -->
        <polyline points="12,17 12,11" />
        <polyline points="9,14 12,17 15,14" />
      </svg>
      Save file
    </button>
    {#if window.innerWidth > 1023}
      <button
        class="fab fab-logic {showVisualizer && rightPaneView !== 'ontology'
          ? 'selected'
          : ''}"
        onclick={handleVizualiser}
        aria-label="Toggle Visualizer"
        title="Toggle Visualizer"
      >
        <svg
          style="font-size: 24px; vertical-align: middle; margin-right: .5rem"
          width="20"
          height="20"
          viewBox="0 0 24 24"
          fill="none"
          stroke="currentColor"
          stroke-width="1.3"
          stroke-linecap="round"
          stroke-linejoin="round"
          aria-hidden="true"
          focusable="false"
        >
          <!-- A magnifier over two lines of results -->
          <circle cx="10.5" cy="10.5" r="6" />
          <path d="M15 15l4.5 4.5" />
          <path d="M8 9h5M8 12h3.2" />
        </svg>
        Inspector
      </button>
      <button
        class="fab fab-ontology {showVisualizer && rightPaneView === 'ontology'
          ? 'selected'
          : ''}"
        onclick={handleOntology}
        aria-pressed={showVisualizer && rightPaneView === 'ontology'}
        title="The file's types and actors"
      >
        <svg
          style="font-size: 24px; vertical-align: middle; margin-right: .5rem"
          width="20"
          height="20"
          viewBox="0 0 24 24"
          fill="none"
          stroke="currentColor"
          stroke-width="1.3"
          stroke-linecap="round"
          stroke-linejoin="round"
          aria-hidden="true"
          focusable="false"
        >
          <!-- Three types, two referring to the third -->
          <rect x="3" y="4" width="7" height="6" rx="1.2" />
          <rect x="14" y="4" width="7" height="6" rx="1.2" />
          <rect x="8.5" y="15" width="7" height="6" rx="1.2" />
          <path d="M6.5 10v2.5h11V10M12 12.5V15" />
        </svg>
        Data Model
      </button>
    {/if}
    {#if sessionUrl}
      <button
        bind:this={shareButton}
        class="fab fab-share"
        onclick={handleShare}
        onpointerenter={warmUpShare}
        onfocus={warmUpShare}
        aria-label="Share the current file"
        aria-busy={persistButtonBlocked}
        title={persistButtonBlocked
          ? 'Creating the share link…'
          : 'Share the current file'}
        disabled={persistButtonBlocked}
      >
        {#if persistButtonBlocked}
          <span class="share-spinner" aria-hidden="true"></span>
        {:else}
          <svg
            width="20"
            height="20"
            style="font-size: 24px; vertical-align: middle; margin-right: 0.2em;"
            viewBox="0 0 24 24"
            fill="none"
            xmlns="http://www.w3.org/2000/svg"
            stroke-width="1.3"
            ><path
              d="M6.99609 9L11.9961 4L16.9961 9M6.99609 9M12 16V4"
              stroke="currentColor"
            ></path><path
              d="M4 15V16C4 18.2091 5.79086 20 8 20H16C18.2091 20 20 18.2091 20 16V15"
              stroke="currentColor"
            ></path></svg
          >
        {/if}
        Share
      </button>
    {/if}
  </div>
  {#if showDocsToggle && docsOpened}
    <div class="sidebar" class:hidden-pane={!showSidebar}>
      {#if docsFrameMounted}
        <!-- No allow-top-navigation: the docs can't navigate the editor away -->
        <iframe
          bind:this={docsFrame}
          class="docs-frame"
          src={docsUrl}
          title="L4 documentation"
          sandbox="allow-scripts allow-same-origin allow-forms allow-popups allow-popups-to-escape-sandbox"
          referrerpolicy="strict-origin-when-cross-origin"
        ></iframe>
      {:else}
        <div class="docs-offline">
          <p>You’re offline. The documentation needs a connection.</p>
          <button onclick={loadDocs}>Try again</button>
        </div>
      {/if}
    </div>
  {/if}
  <div class="panes" class:with-sidebar={showSidebar}>
    <Resizable.PaneGroup direction="horizontal" bind:this={paneGroup}>
      <Resizable.Pane defaultSize={showVisualizer ? 50 : 100}>
        <div id="jl4-editor" class="h-full" bind:this={editorElement}></div>
      </Resizable.Pane>
      {#if showVisualizer}
        <Resizable.Handle />
        <Resizable.Pane defaultSize={50}>
          <div class="relative h-full ladder-border right-pane">
            <div
              id="jl4-webview"
              class="pane-body"
              class:hidden-pane={rightPaneView !== 'ladder'}
              style={l4ColorVars}
            >
              {#if ladderModel}
                <LadderView
                  model={ladderModel}
                  onunfold={unfold}
                  onreveal={() => {
                    const line = ladderInfo?.funDecl.line
                    if (!editor || line === undefined) return
                    editor.revealLineInCenter(line)
                    editor.setPosition({ lineNumber: line, column: 1 })
                    editor.focus()
                  }}
                />
              {:else if ladderError}
                <p class="p-2">Error loading Ladder Diagram: {ladderError}</p>
              {/if}
            </div>
            {#if askModel && askRule}
              {@const rule = askRule}
              <div
                class="pane-body"
                class:hidden-pane={rightPaneView !== 'ask'}
              >
                {#key askModel}
                  <AskView
                    model={askModel}
                    title={rule.fnName.replace(/`/g, '')}
                    onshowladder={(answers) => void showOnLadder(answers)}
                  />
                {/key}
              </div>
            {/if}
            <div
              class="pane-body"
              class:hidden-pane={rightPaneView !== 'ontology'}
              style={l4ColorVars}
            >
              {#if OntologyView}
                <OntologyView
                  {ontology}
                  uri={`${ontologyFile}:${ontologyRoot ?? ''}`}
                  note={ontologyNote}
                  placeholder={ontologyMessage}
                  onopen={(at) => {
                    // The web editor has the one file: a library's types stay where they are.
                    if (!editor || at.uri !== ontologyRoot) return
                    editor.revealLineInCenter(at.line)
                    editor.setPosition({ lineNumber: at.line, column: 1 })
                    editor.focus()
                  }}
                />
              {/if}
            </div>
            <div
              class="h-full"
              class:hidden-pane={rightPaneView !== 'stategraph'}
            >
              {#if stateGraph}
                <StateGraphPanel
                  name={stateGraph.name}
                  dot={stateGraph.dot}
                  stale={stateGraphStale}
                />
              {/if}
            </div>
            <div
              class="h-full"
              class:hidden-pane={rightPaneView !== 'inspector'}
            >
              <InspectorPanel
                bind:this={inspectorPanel}
                {monaco}
                onRevealSource={(_uri, line) => {
                  if (!editor) return
                  editor.revealLineInCenter(line)
                  editor.setPosition({ lineNumber: line, column: 1 })
                  editor.focus()
                }}
              />
            </div>
          </div>
          <style>
            .ladder-border {
              border-top: 1px solid #999;
              border-right: 1px solid #999;
              border-bottom: 1px solid #999;
            }
            .right-pane {
              display: flex;
              flex-direction: column;
            }
            .right-pane > .pane-body,
            .right-pane > .h-full {
              flex: 1;
              min-height: 0;
            }
          </style>
        </Resizable.Pane>
      {/if}
    </Resizable.PaneGroup>
  </div>
{:else}
  <div class="h-full w-full relative">
    <div
      id="jl4-editor"
      class="relative h-full w-full"
      bind:this={editorElement}
    ></div>
  </div>
{/if}

{#if showFrame && sessionUrl}
  <SharePanel
    status={shareStatus}
    link={shareLink}
    needsClick={turnstileNeedsClick}
    onClose={() => (shareStatus = 'closed')}
    onRetry={handleShare}
    anchor={shareButton}
    bind:turnstileElement
  />
{/if}

<SvelteToast />

<style>
  :root {
    --toastColor: rgba(30, 29, 28, 0.698);
    --toastBackground: white;
    --toastBorderRadius: 3px;
  }
  :global(._toastContainer) {
    position: fixed !important;
    bottom: 1rem !important;
    right: 1rem !important;
    top: auto !important;
    left: auto !important;
    transform: none !important;
    max-width: 300px;
    z-index: 9999;
    font-family: 'Merriweather', Times, serif;
    font-size: 0.85em;
  }

  :global(._toastItem) {
    margin: 0.5rem 0 !important;
  }
  .top-bar {
    height: 42px;
    font-family: 'Merriweather', Times, serif;
    color: rgb(30, 29, 28);
    background: rgba(250, 250, 249, 0.88);
    display: flex;
    gap: 0.5rem;
    align-items: center;
    padding-right: 1em;
  }
  .spacer {
    flex: 1;
  }
  :root {
    --sidebar-width: max(30%, 380px);
  }
  .sidebar {
    width: var(--sidebar-width);
    position: absolute;
    top: 42px;
    height: calc(100dvh - 42px);
    left: 0;
    background: white;
    /* Continues the editor's top border (style.css) under the header */
    border-top: 1px solid grey;
  }
  .docs-frame {
    width: 100%;
    height: 100%;
    border: none;
  }
  .docs-offline {
    margin: 1.5em;
    font-family: 'Merriweather', Times, serif;
    font-size: 0.85rem;
    color: rgba(30, 29, 28, 0.7);
  }
  .docs-offline p {
    margin: 0 0 0.8em;
  }
  /* As the Share panel's buttons */
  .docs-offline button {
    padding: 0.3em 0.7em;
    font: inherit;
    color: rgb(30, 29, 28);
    cursor: pointer;
    background: #f3f2f1;
    border: 1px solid rgba(30, 29, 28, 0.2);
    border-radius: 2px;
  }
  .docs-offline button:hover {
    background: #e8e6e4;
  }
  .panes {
    position: absolute;
    overflow: hidden;
    top: 42px;
    left: 0;
    right: 0;
    height: calc(100dvh - 42px);
  }
  .panes.with-sidebar {
    left: var(--sidebar-width);
  }
  h3 {
    font-size: 1.4rem;
    font-weight: bold;
    padding: 0.4rem 0.5rem 0.4rem 1rem;
  }
  .fab {
    border-radius: 2px;
    min-width: 24px;
    padding: 0 0.3em;
    height: 24px;
    font-size: 0.8rem;
    display: flex;
    align-items: center;
    justify-content: center;
    z-index: 300;
    border: none;
    cursor: pointer;
    transition:
      box-shadow 0.2s,
      background 0.2s;
    color: rgba(30, 29, 28, 0.698);
  }
  .fab svg {
    margin: 0 -0.1em;
  }
  .fab:hover {
    color: rgba(30, 29, 28, 1);
  }
  .fab:disabled {
    cursor: default;
    color: rgba(30, 29, 28, 0.3);
  }
  .fab-history svg {
    transform: translateY(-1px);
  }
  .top-bar-separator {
    width: 1px;
    height: 16px;
    background: rgba(30, 29, 28, 0.15);
  }
  .fab.selected {
    background: #f3f2f1;
    outline: 3px solid #f3f2f1;
  }
  .fab-sidebar.open {
    position: absolute;
    left: calc(var(--sidebar-width) + 0.5rem);
  }
  .fab-sidebar.open .arrow-right,
  .fab-sidebar:not(.open) .arrow-left {
    display: none;
  }
  .fab-sidebar {
    position: relative;
    left: auto;
    padding: 0;
  }
  /* Takes the share icon's 20px while a share is in progress */
  .share-spinner {
    box-sizing: border-box;
    width: 14px;
    height: 14px;
    margin: 0 calc(0.2em + 3px) 0 3px;
    border: 1px solid currentColor;
    border-right-color: transparent;
    border-radius: 50%;
    animation: share-spin 0.8s linear infinite;
  }
  @keyframes share-spin {
    to {
      transform: rotate(360deg);
    }
  }
  @media (prefers-reduced-motion: reduce) {
    .share-spinner {
      animation-duration: 2.4s;
    }
  }
  .hidden-pane {
    display: none;
  }

  @media (max-width: 1023px) {
    .panes.with-sidebar {
      left: 0;
    }
    .sidebar {
      position: fixed;
      z-index: 10;
      width: 100vw;
    }
    .fab-sidebar {
      position: relative !important;
      left: auto !important;
    }
    .fab-load-file,
    .fab-save-file,
    .fab-logic,
    .top-bar-separator {
      display: none;
    }
  }
</style>
