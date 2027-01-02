/**
 * Custom extensions to the LSP for JL4
 *
 * TODO:
 * - It may be better to make our own RequestType,
 *   instead of reusing the vscode-affiliated types,
 *   especially since their types are weird in some places.
 * - Look into whether shld add the other viz requests here;
 *   not sure if that'd make sense since the viz stuff is done through commands
 *   (as opposed to custom methods).
 *
 * Examples of other languages that extend the LSP:
 * - https://github.com/rust-lang/rust-analyzer/blob/master/editors/code/src/lsp_ext.ts
 * - https://github.com/Dart-Code/Dart-Code/blob/master/src/shared/analysis/lsp/custom_protocol.ts
 */

import { NotificationType, RequestType } from 'vscode-jsonrpc'
import {
  EvalAppRequestParams,
  EvalAppResult,
  InlineExprsRequestParams,
  InlineExprsResult,
  RenderAsLadderInfo,
} from '@repo/viz-expr'
import type { FunDecl as VizFunDecl, MemberPhrase } from '@repo/viz-expr'
export {
  EvalAppRequestParams,
  EvalAppResult,
  InlineExprsRequestParams,
  InlineExprsResult,
  RenderAsLadderInfo,
}

/****************************************
        L4 RPC Protocol Types
*****************************************/

// Request type
export type L4RpcRequestType<P extends object, R> = RequestType<P, R, void>

export function makeL4RpcRequestType<P extends object, R>(
  method: string
): L4RpcRequestType<P, R> {
  return new RequestType<P, R, void>(method)
}

// Notification type
export type L4RpcNotificationType<P extends object> = NotificationType<P>

export function makeL4RpcNotificationType<P extends object>(
  method: string
): L4RpcNotificationType<P> {
  return new NotificationType<P>(method)
}

/****************************************
    Specific protocol extensions
*****************************************/

/**
 * Request type for evaluating an App expr with actual arguments on the backend
 */
export const EvalAppRequestType = makeL4RpcRequestType<
  EvalAppRequestParams,
  EvalAppResult
>('l4/evalApp')

/**
 * Request type for inlining exprs
 */
export const InlineExprsRequestType = makeL4RpcRequestType<
  InlineExprsRequestParams,
  InlineExprsResult
>('l4/inlineExprs')

/****************************************
    Query plan protocol extension
*****************************************/

export interface QueryPlanRequestParams {
  fnName: string
  bindings: Record<string, boolean>
  verDocId: { uri: string; version: number }
  /** In a rule's own tab, the rule (`l4/ruleLadder`); else the decision graph's. */
  rule?: string
}

export type QueryAtom = {
  unique: number
  atomId: string
  label: string
  inputRefs?: { rootUnique: number; path: string[] }[]
}

/**
 * What may be TOLD to a user, as opposed to what the function evaluates to.
 *
 * These are the ladder's two lamps, on the wire. For a rule stated as a seam
 * (`scope IMPLIES requirement`), `Complies` and `NotApplicable` are BOTH
 * `determined === true` — so a client that switches on `determined` will sooner or
 * later tell someone they complied with a rule that never reached them. Switch on this
 * instead. See DESIGN §25.3.
 *
 * Mirror of `Verdict` in `BooleanDecisionQuery.hs` and `decision-query.ts`.
 */
export type Verdict =
  | 'Undetermined'
  | 'Holds'
  | 'Fails'
  | 'Complies'
  | 'InBreach'
  | 'NotApplicable'
  /**
   * Evaluation of this case refuses to answer (REFUSE, R7); `refusal` says why.
   * No query planner gives it for a rule it plans: each declines a rule that may
   * refuse first ({@link QueryPlanDecline}).
   */
  | 'Refused'

export type QueryOutcome = {
  /** The FUNCTION's truth value. Correct, and not a verdict. */
  determined: boolean | null
  /** What may be shown to a user. */
  verdict: Verdict
  support: QueryAtom[]
}

export type QueryImpact = {
  ifTrue: QueryOutcome
  ifFalse: QueryOutcome
}

export type QueryAsk = {
  container: string
  key: string | null
  path: string[]
  label: string
  score: number
  atoms: QueryAtom[]
}

export type QueryPlanResponse = {
  /** The FUNCTION's truth value. Correct, and NOT a verdict — see {@link Verdict}. */
  determined: boolean | null
  /** What may be shown to a user. Switch on THIS, not on `determined`. */
  verdict: Verdict
  /**
   * Atoms still worth asking about — computed against the VERDICT, so it can be
   * non-empty even when `determined` is settled: a met requirement does not tell you
   * whether the rule bit you, and the scope still does.
   */
  stillNeeded: QueryAtom[]
  ranked: QueryAtom[]
  inputs: {
    inputUnique: number
    inputLabel: string
    score: number
    atoms: QueryAtom[]
  }[]
  asks: QueryAsk[]
  impact: Record<string, QueryImpact>
  impactByAtomId: Record<string, QueryImpact>
  note: string
  /**
   * Where evaluation of this case is sure to refuse (REFUSE, R7): the reasons it
   * refuses with, and the refusing leaves it can reach first. `null` everywhere
   * else, which is everywhere a query planner gives a plan: it declines a rule
   * that may refuse first ({@link QueryPlanDecline}).
   */
  refusal?: { reasons: string[]; atoms: QueryAtom[] } | null
  /** The CONSIDERs whose answer still matters, each asked as one question. */
  choices?: QueryChoice[]
  /** Where evaluation stops, when the answers reach a CONSIDER with no WHEN for the case. */
  stopsAt?: QueryStop | null
  ladder?: unknown
}

/** A CONSIDER where evaluation stops: it has no WHEN for the case given. */
export type QueryStop = {
  choiceId: number
  label: string
  /** The cases it leaves out: the case given is one of them. */
  missing: string[]
}

/**
 * A CONSIDER asked as one question. Answering it binds the atom of every
 * lane: the chosen one's true, the others false.
 */
export type QueryChoice = {
  choiceId: number
  label: string
  lanes: QueryLane[]
  /** The cases the CONSIDER leaves out, as labels; one of them binds every lane false. */
  missing?: string[]
}

export type QueryLane = {
  unique: number
  atomId: string
  /** The pattern as written, or OTHERWISE. */
  label: string
  index: number
}

/**
 * The answer for a rule that may refuse to answer: no plan, because a plan
 * would say which inputs settle an answer the rule may not give. `error` is
 * the sentence that says why, naming the rule and every reason; `rule` is the
 * rule as L4 writes it, and `reasons` are the reasons it may refuse with.
 */
export type QueryPlanDecline = {
  kind: 'declined'
  error: string
  rule: string
  reasons: string[]
}

/**
 * Request type for computing the query plan (elicitation ordering)
 * for a visualized DECIDE function, given current boolean bindings.
 * A rule that may refuse to answer is declined.
 */
export const QueryPlanRequestType = makeL4RpcRequestType<
  QueryPlanRequestParams,
  QueryPlanResponse | QueryPlanDecline
>('l4/queryPlan')

/****************************************
    Interview protocol extension
*****************************************/

/** What an input's value is, as Ask asks it and its value is written in JSON. */
export type AskType =
  | { kind: 'boolean' }
  | { kind: 'number' }
  | { kind: 'text' }
  /** `"2026-12-16"` */
  | { kind: 'date' }
  /** `"10:30:00"` */
  | { kind: 'time' }
  /** `"2026-12-16T10:30:00Z"` */
  | { kind: 'datetime' }
  /** The case's name. */
  | { kind: 'enum'; cases: string[] }
  /** A case and its fields: the case's name for a case without fields, or
   *  `{"Case": {its fields}}`. */
  | {
      kind: 'variant'
      cases: { name: string; fields: { name: string; type: AskType }[] }[]
    }
  /** `null` for none, or the value. */
  | { kind: 'maybe'; of: AskType }
  | { kind: 'list'; of: AskType }
  /** An object of the fields, by name. */
  | { kind: 'record'; name: string; fields: { name: string; type: AskType }[] }
  /** Any other type, as L4 prints it: its value as JSON. */
  | { kind: 'other'; type: string }

export type AskQuestion =
  /** An input: its path (the input's name, then the fields read), how it reads, its type. */
  | { kind: 'input'; path: string[]; label: string; type: AskType }
  /** A box asked as it is drawn: yes or no. Its inputs are given, but it reads more.
   *  `phrase` is what the box says when it is a call of the prelude's `elem`. */
  | { kind: 'box'; atomId: string; label: string; phrase?: MemberPhrase }
  /** A CONSIDER of something no input gives, asked by its cases. */
  | { kind: 'choice'; choice: QueryChoice }

export interface AskRequestParams {
  fnName: string
  verDocId: { uri: string; version: number }
  /** The rule's position, as `l4.visualize` takes it; if the file has changed, the rule
   *  named `fnName`. */
  srcPos: { line: number; column: number }
  /** The inputs given, by name; a record's fields one at a time, by name. */
  values?: Record<string, unknown>
  /** The answers to boxes and cases asked as they are drawn, by atomId. */
  answers?: Record<string, boolean>
}

export type AskReply = {
  /** The rule's answer, once what is given settles it. */
  determined: boolean | null
  /** The rule worked out from what is given, when that needs nothing that is not. */
  value: boolean | null
  /** The question to ask next: the query planner's. */
  next: AskQuestion | null
  /** Every question whose answer still matters, `next` first. */
  open: AskQuestion[]
  /** The boxes what is given settles, by atomId: for the decision graph. */
  settled: Record<string, boolean>
  /** Where evaluation stops, when what is given reaches a CONSIDER with no WHEN for the case:
   *  the rule has no answer, and nothing is asked. */
  stops?: QueryStop | null
  /** Whether the rule answers yes or no and has a decision graph the answers can be shown on.
   *  A rule that works out a value has none. */
  graph?: boolean
  /** Whether the questions are the inputs the rule reads, in the order it reads them, rather
   *  than the ones its query plan says still matter: a rule too large to plan. Some of them
   *  may not matter. */
  estimate?: boolean
  /** For a rule that works out a value, the value, once what is given is enough to work it
   *  out: written as an input of its type is (a record as an object of its fields). */
  result?: { value: unknown } | null
  /** For a rule that works out a value, why it cannot be worked out with what is given. */
  fails?: string | null
  /** The reason of the REFUSE that what is given leads to: the rule's outcome, and nothing
   *  more is asked. */
  refuses?: string | null
}

/**
 * A rule's decision graph, for a tab of its own: the rule a call drawn open calls (`call`, the
 * call's box, in the graph of `verDocId`, or of `rule` when that graph is in a tab of its own),
 * or, after an edit, the rule by its name as drawn (`name`, in its own document). The tab's
 * requests then name the rule (`rule`), and are answered from this drawing. The answer is a
 * `RenderAsLadderInfo`.
 */
export interface RuleLadderRequestParams {
  verDocId: { uri: string; version: number }
  call?: number
  rule?: string
  name?: string
  simplify: boolean
}

export const RuleLadderRequestType = makeL4RpcRequestType<
  RuleLadderRequestParams,
  unknown
>('l4/ruleLadder')

/**
 * The Interview: the next question for a rule, from the inputs given so far. (A language server
 * from before rules that may refuse were asked declines such a rule.)
 */
export const AskRequestType = makeL4RpcRequestType<
  AskRequestParams,
  AskReply | QueryPlanDecline
>('l4/ask')

/****************************************
    Inspector protocol extensions
*****************************************/

export interface SrcPos {
  line: number
  column: number
}

export interface EvalDirectiveResultParams {
  verDocId: { uri: string; version: number }
  srcPos: SrcPos
  directiveType: string
}

export interface DirectiveResult {
  directiveType: string
  prettyText: string
  success: boolean | null
  structuredValue: unknown | null
  /** The directive's source range. `end` lets callers slice the
   *  full directive body out of the document — a single-line
   *  directive has `start.line === end.line`. Both `SrcPos`es are
   *  1-indexed (line, column). */
  range: { start: SrcPos; end: SrcPos }
}

/**
 * Request type for getting a directive's evaluation result
 */
export const EvalDirectiveResultRequestType = makeL4RpcRequestType<
  EvalDirectiveResultParams,
  DirectiveResult
>('l4/evalDirectiveResult')

/** `l4/proveAssertion`: the `#ASSERT` that starts at `srcPos`, for a result
 *  the Inspector tracks. */
export interface ProveAssertionParams {
  textDocument: { uri: string }
  srcPos: SrcPos
}

/** `l4 prove`'s verdict on that `#ASSERT`. The server answers null when no
 *  `#ASSERT` that needs a proof starts there, or the file has errors. */
export interface ProveAssertionResult {
  /** `proved`, `refuted`, `partial`, `unknown` or `DEFECT`. A server newer
   *  than its client may say another word: show it as neither a pass nor a
   *  failure. */
  verdict: string
  /** The verdict and what it rests on, as plain text. */
  text: string
  range: { start: SrcPos; end: SrcPos }
}

export const ProveAssertionRequestType = makeL4RpcRequestType<
  ProveAssertionParams,
  ProveAssertionResult | null
>('l4/proveAssertion')

/****************************************
    Deploy sidebar protocol extensions
*****************************************/

export interface FunctionParameter {
  type: string
  alias?: string
  format?: string
  enum: string[]
  description: string
  properties?: Record<string, FunctionParameter>
  propertyOrder?: string[]
  items?: FunctionParameter
  required?: string[]
  /** L4 user-declared type name (record/enum) when this node came
   *  from a DECLARE. Drives chat-side rendering of JSON values into
   *  L4 syntax (e.g. `Person WITH name IS …`). */
  'x-l4-type'?: string
  /** Sanitised form of this property's key in its parent's
   *  `properties` object — matches the LLM-facing name in the MCP
   *  inputSchema. Set by jl4-service at the function-schema
   *  endpoint when the sanitised form differs from the original
   *  key. Lets chat clients map LLM tool-call payloads (which use
   *  the sanitised keys) back to the schema's original L4 names
   *  without re-implementing the server's sanitisation. */
  'x-sanitized-name'?: string
  /** The input's default (`TYPICALLY`), the JSON Schema `default` keyword: a
   *  rule input, or a record field in its parent's `properties`. A caller may
   *  leave the input out and the rule then uses this value.
   *  A plain value: a number, a piece of text, TRUE or FALSE, an enumerated
   *  constructor by its name, or NOTHING, which is `null`. Not published for
   *  an `ASSUME`. The key is absent when there is none, so test for the key,
   *  not for truthiness: 0, `false`, "" and `null` are all defaults.
   *  Absent from a deployment that an older service stored. */
  default?: unknown
}

export interface FunctionParameters {
  type: 'object'
  properties: Record<string, FunctionParameter>
  required: string[]
}

export interface ExportedFunctionInfo {
  name: string
  description: string
  isDefault: boolean
  returnType: string
  parameters: FunctionParameters
  /** Structured schema of the return value.
   *  Mirrors jl4-service's per-function `returnSchema`, enabling a
   *  recursive return-value compatibility diff at deploy time. */
  returnSchema?: FunctionParameter
  srcLine?: number
  /** Inputs the file gives a default (`TYPICALLY`) that the service does not
   *  publish: today an `ASSUME`'s. Their schema has no `default` key, so
   *  without this list they would read as having no default. Sent by the
   *  language server for the local rule only; absent when there are none, and
   *  always absent from a deployed rule, which the service publishes without
   *  it. */
  unpublishedDefaults?: string[]
}

export interface GetExportedFunctionsParams {
  verDocId: { uri: string; version: number }
}

/** An error that stops the file from being deployed: a parse or type error,
 *  an IMPORT that finds no module, or an import cycle, in the file or in a
 *  module it imports. */
export interface BlockingErrorInfo {
  uri: string
  /** 1-based */
  line: number
  message: string
}

export interface GetExportedFunctionsResponse {
  functions: ExportedFunctionInfo[]
  importedFiles: string[]
  /** Non-empty when the file must not be deployed. Absent from older
   *  language servers. */
  blockingErrors?: BlockingErrorInfo[]
}

/**
 * Request type for getting exported functions from the current file
 */
export const GetExportedFunctionsRequestType = makeL4RpcRequestType<
  GetExportedFunctionsParams,
  GetExportedFunctionsResponse
>('l4/getExportedFunctions')

// ---------------------------------------------------------------------------
// l4/embeddedLibrary — the source of a stdlib module compiled into the server
// ---------------------------------------------------------------------------

export interface EmbeddedLibraryParams {
  /** A `jl4-embedded:/<module>.l4` URI, spelled as the server returned it in a
   *  definition, a diagnostic or an import list. */
  uri: string
}

export interface EmbeddedLibraryResponse {
  /** The module's source: byte-for-byte what the server type-checks when
   *  another file imports it. */
  text: string
}

/**
 * The standard library that `jl4-lsp` carries inside its binary has no file on
 * disk, so the server names those modules with `jl4-embedded:` URIs. This is
 * how a client reads one (to show it read-only, for go-to-definition).
 */
export const EmbeddedLibraryRequestType = makeL4RpcRequestType<
  EmbeddedLibraryParams,
  EmbeddedLibraryResponse
>('l4/embeddedLibrary')

// ---------------------------------------------------------------------------
// l4/exportDocument — deterministic L4 → formatted document
// ---------------------------------------------------------------------------

export interface ExportDocumentParams {
  verDocId: { uri: string; version: number }
  /** "html" (default) | "text" | "akn" | "json" */
  format?: string
  /** Render imported definitions/rules not referenced by this document. */
  includeUnused?: boolean
  numberSections?: boolean
  numberClauses?: boolean
  /** Prepend a linked table of contents (HTML). */
  toc?: boolean
  /** Module URIs to exclude from the render (deselected imports). */
  excludeModules?: string[]
  /** The language to render, spelled exactly as one of the result's
   *  `languages` (e.g. "he", "he-IL"). Omitted: the module's own language. */
  lang?: string
}

export interface ExportDocumentResult {
  format: string
  /** The rendered document in the requested format (empty for "json"). */
  content: string
  /** The structured document IR (always present). */
  ir: unknown
  /** The distinct languages the main file's wordings are in: the module's
   *  own language first, then the others. Empty when the file has no
   *  wordings. Absent from servers that predate it. */
  languages?: string[]
  /** The language the returned document is in. Absent from servers that
   *  predate it. */
  lang?: string
}

export const ExportDocumentRequestType = makeL4RpcRequestType<
  ExportDocumentParams,
  ExportDocumentResult
>('l4/exportDocument')

export interface ExportPlanParams {
  verDocId: { uri: string; version: number }
}

export interface ExportPlanModule {
  /** Module URI — pass back as an `excludeModules` entry to drop it. */
  uri: string
  /** Human-readable module label (file name or section title). */
  label: string
  isMain: boolean
  units: unknown[]
}

export interface ExportPlanResult {
  mainModule: string
  modules: ExportPlanModule[]
}

/** The import/rule tree + reachability that drives the deselect UI. */
export const ExportPlanRequestType = makeL4RpcRequestType<
  ExportPlanParams,
  ExportPlanResult
>('l4/exportPlan')

// ---------------------------------------------------------------------------
// l4/ontology — the types of a file and its imports, and the actors of its
// PARTY clauses with their events: what the Ontology view draws
// ---------------------------------------------------------------------------

export interface OntologyParams {
  verDocId: { uri: string; version: number }
}

/** The file the view is of, a file of the user's it imports, or a library. */
export type OntologyRole = 'root' | 'import' | 'library'

export interface OntologyModule {
  uri: string
  /** The file name; a library's name alone (prelude). */
  label: string
  role: OntologyRole
}

/** A piece of a type as written, coloured as the code colours it. */
export interface OntologyPiece {
  text: string
  kind: 'keyword' | 'type' | 'punct'
  /** The id of the type's card, for a type the file or its imports declare. */
  ref?: string
}

export interface OntologyTypeExpr {
  pieces: OntologyPiece[]
  /** LIST OF … */
  many: boolean
  /** MAYBE … */
  optional: boolean
}

export interface OntologyField {
  name: string
  type: OntologyTypeExpr
  /** A MEANS field: worked out, not given. */
  computed: boolean
  /** 1-based, as RequestRevealLocation takes it. */
  line: number | null
}

export interface OntologyCase {
  id: string
  name: string
  fields: OntologyField[]
  line: number | null
}

export interface OntologyType {
  id: string
  name: string
  params: string[]
  /** The URI of the module that declares it. */
  module: string
  line: number | null
  kind: 'record' | 'enum' | 'synonym'
  fields: OntologyField[]
  cases: OntologyCase[]
  synonym: OntologyTypeExpr | null
  /** Its cases are the events of PARTY clauses. */
  events: boolean
  /** The parties of PARTY clauses are of it. */
  actors: boolean
}

export type OntologyModal = 'MUST' | 'MAY' | 'SHANT' | 'DO'

export interface OntologyClause {
  modal: OntologyModal
  /** The case of the event type the clause names. */
  event: string | null
  eventName: string
  eventType: string | null
  /** The deadline, as written after WITHIN. */
  due: string | null
  module: string
  line: number | null
  /** The rule the clause is in. */
  rule: string | null
}

/** A case of an actor type (every case, one with no clause too), or a party
 *  written otherwise, as written. */
export interface OntologyActor {
  case: string | null
  name: string
  fields: OntologyField[]
  clauses: OntologyClause[]
}

export interface OntologyActorType {
  type: string
  actors: OntologyActor[]
}

export interface Ontology {
  /** The file first, then everything it imports, once each. */
  modules: OntologyModule[]
  types: OntologyType[]
  actors: OntologyActorType[]
}

export interface OntologyResult {
  /** The file checks. When it does not, `ontology` is what did check. */
  ok: boolean
  ontology?: Ontology
  /** Its imports could not be read (the web editor). */
  error?: string
}

export const OntologyRequestType = makeL4RpcRequestType<
  OntologyParams,
  OntologyResult
>('l4/ontology')

// ---------------------------------------------------------------------------
// l4/dutyTree — a contract rule as the tree of its obligations, and what is
// owed from when in a #TRACE of it: what the Duty tree view draws
// ---------------------------------------------------------------------------

/** What the "Duty tree" lens asks for: a rule, which is its tree alone, or a #TRACE by its place
 *  among the file's. */
export interface DutyTreeTarget {
  /** The rule's name, as the lens has it. */
  rule?: string
  /** The rule's line, which tells it from another rule of the same name. */
  line?: number
  trace?: number
}

export interface DutyTreeParams extends DutyTreeTarget {
  textDocument: { uri: string }
}

/** What the numbers of the contract's clock are, read off the file. */
export interface DutyClock {
  kind: 'number' | 'date' | 'time' | 'datetime'
  /** The file's TIMEZONE. */
  zone: string | null
}

export type DutyModal = 'MUST' | 'MAY' | 'MUST NOT' | 'DO'

/** An obligation as written: in the tree, or owed. */
export interface DutyClause {
  /** Which obligation of the file it is: the same number wherever it is drawn, moved or owed. */
  site: number
  party: string
  modal: DutyModal
  action: string
  inputs: string[]
  /** Its PROVIDED, as written. */
  provided: string | null
  /** Its WITHIN, as written. */
  within: string | null
}

/** A case of an IF, a BRANCH or a CONSIDER. */
export interface DutyLane {
  keyword: string
  /** An IF's condition, or a WHEN's pattern, as written. */
  condition: string | null
  /** An IF's condition as a decision graph, when it can be drawn as one. */
  ladder: VizFunDecl | null
  body: DutyNode
}

export type DutyNode = { id: number } & (
  | { kind: 'all'; parts: DutyNode[] }
  | { kind: 'any'; parts: DutyNode[] }
  | {
      kind: 'cases'
      /** What a CONSIDER considers. */
      of: string | null
      lanes: DutyLane[]
    }
  | ({
      kind: 'duty'
      line: number | null
      /** Where it is, when that is a file this one imports. */
      file: string | null
      /** Its PROVIDED as a decision graph, when it can be drawn as one. */
      ladder: VizFunDecl | null
      hence: DutyNode | null
      lest: DutyNode | null
    } & DutyClause)
  | { kind: 'fulfilled' }
  | { kind: 'breach'; by: string | null; because: string | null }
  /** A call of a rule; or a contract that a rule is given, by the rule's name for it. */
  | {
      kind: 'call'
      /** Which rule it is, among those of this tree. */
      rule: number
      name: string
      args: string[]
      /** Null in a tree too large to write every call out. */
      body: DutyNode | null
    }
  /** A call of a rule this is already inside: it starts again. */
  | { kind: 'again'; rule: number; name: string; args: string[] }
  /** A contract that is worked out, and whose duties are not in the tree; or a REFUSE. */
  | { kind: 'other'; text: string }
)

export interface DutyOwed extends DutyClause {
  due: number | null
}

/** What is owed: one obligation, each of several (RAND), or one of several (ROR). */
export type DutyOwing = DutyOwed | { all: DutyOwing[] } | { any: DutyOwing[] }

/** Which case holds of each IF, BRANCH or CONSIDER that a contract comes to before the first
 *  duties on each way: through the parts of a RAND or a ROR; by this lane, and on; or null, for
 *  nothing to say. A call is no step of it. `tests`: for each lane as far as this one, what the
 *  boxes of its decision graph came to, by their ids, where the lane taken does not say it. */
export type DutyWay =
  | DutyWay[]
  | { lane: number; then: DutyWay; tests?: Record<string, boolean>[] }
  | null

/** What an obligation made of an event. */
export interface DutyMove {
  site: number
  /** Not its party or act; its PROVIDED does not hold; taken; or its deadline had passed. */
  did: 'passed' | 'refused' | 'taken' | 'expired'
  to: 'hence' | 'lest' | 'breach' | null
  at: number
  /** How what follows starts, if there is something to say. */
  way?: DutyWay
  /** What each box of its decision graph came to, by the box's id. */
  tests?: Record<string, boolean>
}

export interface DutyEvent {
  /** Null for a WAITUNTIL, which is all in `action`. */
  party: string | null
  action: string
  inputs: DutyInput[]
}

/** What an act was done with, and the name the file declares it by, if any. */
export interface DutyInput {
  name: string | null
  value: string
}

/** A failure that a breach names: whose it is, and why. */
export interface DutyFailure {
  /** Null when it names nobody. */
  by: string | null
  because: string | null
}

export interface DutyStage {
  /** From when it holds: `passed` stages hold past it, not at it. */
  at: number
  cause: 'start' | 'event' | 'passed'
  event?: DutyEvent
  /** The stage that `moves` leads on from. */
  since: number
  moves: DutyMove[]
  /** How the contract starts, at its start. */
  way?: DutyWay
  standing: 'open' | 'fulfilled' | 'breached'
  /** Each failure that a breach names, in the order `l4 run` lists them. */
  failures?: DutyFailure[]
  /** Another failure at the same moment may still join them: `l4 run` says PROVISIONALLY. */
  provisional?: boolean
  owing: DutyOwing | null
}

export interface DutyRun {
  index: number
  line: number | null
  stages: DutyStage[]
  /** How many of its events come after the last stage. */
  left: number
  /** Why the last stage is the last: what the evaluator says of the next event or deadline. */
  failed: string | null
  /** There is more to come than the stages say. */
  more: boolean
}

export interface DutyTree {
  /** The rule, or null for a #TRACE of a contract that is no single rule. */
  rule: string | null
  /** The rule's head as written, or the contract. */
  title: string
  line: number | null
  /** Where the rule is, when that is a file this one imports. */
  file: string | null
  clock: DutyClock
  root: DutyNode
  /** The #TRACEs of the contract, and the one asked for: null for a rule by itself. */
  traces: { index: number; line: number | null }[]
  run: DutyRun | null
}

/** `l4/dutyTree` fails with one sentence, which is for the reader: why there is no tree. This is
 *  what the error may say beside it, as its `data`. */
export interface DutyTreeFailure {
  /** The file has an error just now, or not the rule: a tree drawn before may stay, with the
   *  sentence over it. Without this it may not: the contract is one that the tree cannot show. */
  unread?: boolean
}

export const DutyTreeRequestType = makeL4RpcRequestType<
  DutyTreeParams,
  DutyTree
>('l4/dutyTree')

// ---------------------------------------------------------------------------
// l4/verify, l4/coverage, l4/prove, l4/obligations — the analyses of
// `l4 verify`, `l4 coverage`, `l4 prove` and `l4 lts`, on a file as the server
// has it
// ---------------------------------------------------------------------------

/** `l4/verify`: conditions that can never matter, cases that are never reached,
 *  and requirements nobody can meet. */
export interface VerifyParams {
  textDocument: { uri: string }
  /** Only these decisions, with or without backticks. Default: all. */
  decisions?: string[]
  /** Skip a decision whose normal form has more nodes. Default 4096. */
  maxNodes?: number
  /** How many times as hard as usual z3 tries to say whether some conditions can
   *  hold together. Default 1. */
  effort?: number
  /** `false` makes every occurrence of a condition its own atom. Default `true`. */
  coalesceAtoms?: boolean
  /** `true` makes the report's `ok` false where a rule may refuse, as
   *  `l4 verify --fail-on-may-refuse` exits 1. Default `false`: such a rule is
   *  marked in the report and `ok` is as the findings leave it. */
  failOnMayRefuse?: boolean
}

/** `l4/coverage`: every combination of the conditions each decision branches
 *  on, with an input that reaches it or a proof that none does. */
export interface CoverageParams {
  textDocument: { uri: string }
  decisions?: string[]
  /** List every witness, and every impossible combination. */
  all?: boolean
  /** Seconds for each solver call and each evaluation, 1 to 86400. Default 10. */
  timeout?: number
  /** How many steps of a rule that calls itself the solver is told, 1 to 1000.
   *  Default 20. */
  depth?: number
}

/** `l4/prove`: prove or refute each `#ASSERT` that reads an ASSUME. */
export interface ProveParams {
  textDocument: { uri: string }
  /** Ask about every rule with an input too, with or without an `#ASSERT`: does
   *  it answer for every input, and can it be both TRUE and FALSE? Slower.
   *  Default `false`. */
  all?: boolean
  /** How many steps of a rule that calls itself the solver is told, 1 to 1000.
   *  Default 20. */
  depth?: number
  /** Seconds for each solver call and each evaluator check, 1 to 86400. Default 10. */
  timeout?: number
  /** `z3` and/or `cvc5`, in the order to ask them. Default: z3, then cvc5 if installed. */
  solvers?: string[]
}

/** `l4/obligations`: for each `#TRACE` in the file, where the contract stands,
 *  what is owed by whom and by when, and what each act owed and each missed
 *  deadline would lead to. */
export interface ObligationsParams {
  textDocument: { uri: string }
  /** Also list what the contract did with each event. Default `false`. */
  steps?: boolean
  /** Also list every contract no `#TRACE` runs, as it stands before anything
   *  has happened. Default `false`. */
  all?: boolean
}

/** What every analysis answers. A parameter the matching `l4` command would
 *  refuse is refused with InvalidParams; a file that cannot be read as L4
 *  with RequestFailed. Of a file with other errors, the report covers what does
 *  not depend on them, and names what it left out. A cancelled request
 *  answers RequestCancelled. */
export interface AnalysisResult {
  /** The report, as main's `l4 <analysis> --json` prints it; on unstable the
   *  command's JSON has a shape of its own (D1 of legalese/l4-ide#1121), except
   *  for `l4/verify`, which reports what `l4 verify --format json` prints, and
   *  `l4/obligations`, which reports what `l4 lts --json` prints. */
  report: unknown
  /** The same report as plain text. */
  text: string
}

export const VerifyRequestType = makeL4RpcRequestType<
  VerifyParams,
  AnalysisResult
>('l4/verify')

export const CoverageRequestType = makeL4RpcRequestType<
  CoverageParams,
  AnalysisResult
>('l4/coverage')

export const ProveRequestType = makeL4RpcRequestType<
  ProveParams,
  AnalysisResult
>('l4/prove')

export const ObligationsRequestType = makeL4RpcRequestType<
  ObligationsParams,
  AnalysisResult
>('l4/obligations')
