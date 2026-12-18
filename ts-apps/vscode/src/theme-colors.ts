/**
 * Extracts syntax token colors from the active VS Code color theme.
 *
 * VS Code doesn't expose token colors as CSS variables in webviews,
 * so we read them from the theme JSON file and inject them as
 * --l4-tok-* CSS custom properties. The user's own colors win, as they
 * do in the editor: `editor.tokenColorCustomizations` over the theme's
 * TextMate colors, and, since the language server colours L4 with
 * semantic tokens, `editor.semanticTokenColorCustomizations` and the
 * theme's `semanticTokenColors` over both. `colorSettings` lists the
 * settings that change them.
 */

import * as vscode from 'vscode'
import * as path from 'path'
import * as fs from 'fs'

export interface TokenColors {
  keyword: string
  directive: string
  comment: string
  string: string
  number: string
  variable: string
  operator: string
  identifier: string
}

/**
 * TextMate scope → token type mapping.
 * Order within each token type matters: first match wins.
 */
const SCOPE_MAP: [keyof TokenColors, string[]][] = [
  // L4 keywords (AND, OR, IF, …) are control-flow words — map to
  // the theme's keyword.control color (purple in Default Dark Modern).
  ['keyword', ['keyword.control', 'keyword']],
  // L4 directives (#EVAL, #ASSERT, …) are preprocessor markers — map to
  // the theme's meta.preprocessor color (blue in Default Dark Modern).
  ['directive', ['meta.preprocessor', 'keyword.other.directive']],
  // NB: `comment` is intentionally NOT derived from the theme. Most themes
  // colour comments green (e.g. #6a9955 in Default Dark Modern), but for L4
  // we want a neutral grey, so we always use the default below.
  ['string', ['string.quoted', 'string']],
  ['number', ['constant.numeric', 'constant']],
  ['variable', ['variable.other', 'variable']],
  ['operator', ['keyword.operator']],
  [
    'identifier',
    ['entity.name.type', 'entity.name.class', 'support.type', 'entity.name'],
  ],
]

const DARK_DEFAULTS: TokenColors = {
  keyword: '#c586c0',
  directive: '#569cd6',
  comment: '#8d949d',
  string: '#ce9178',
  number: '#b5cea8',
  variable: '#9cdcfe',
  operator: '#d4d4d4',
  identifier: '#4ec9b0',
}

const LIGHT_DEFAULTS: TokenColors = {
  keyword: '#af00db',
  directive: '#0000ff',
  comment: '#8d949d',
  string: '#a31515',
  number: '#098658',
  variable: '#001080',
  operator: '#000000',
  identifier: '#267f99',
}

const HC_DEFAULTS: TokenColors = {
  ...DARK_DEFAULTS,
}

function defaultsForKind(kind: vscode.ColorThemeKind): TokenColors {
  switch (kind) {
    case vscode.ColorThemeKind.Light:
    case vscode.ColorThemeKind.HighContrastLight:
      return { ...LIGHT_DEFAULTS }
    case vscode.ColorThemeKind.HighContrast:
      return { ...HC_DEFAULTS }
    default:
      return { ...DARK_DEFAULTS }
  }
}

interface ThemeTokenColorRule {
  scope?: string | string[]
  settings?: { foreground?: string; fontStyle?: string }
}

/** A semantic token colour: a colour, or a style with one. */
type SemanticColor = string | { foreground?: string }

interface ThemeColors {
  /** TextMate rules, base theme first: a later rule wins a tie. */
  rules: ThemeTokenColorRule[]
  /** Semantic token colours by selector (`variable`, `keyword`, …). */
  semantic: Record<string, SemanticColor>
}

/** The settings whose change changes the colours. */
export const colorSettings = [
  'workbench.colorTheme',
  'editor.tokenColorCustomizations',
  'editor.semanticTokenColorCustomizations',
] as const

/**
 * The semantic token type each L4 colour is drawn with in the editor (the
 * language server's `standardTokenType`). `identifier` has none: the server
 * colours every name as a variable.
 */
const SEMANTIC_TYPE: Partial<Record<keyof TokenColors, string>> = {
  keyword: 'keyword',
  directive: 'macro',
  string: 'string',
  number: 'number',
  variable: 'variable',
  operator: 'operator',
}

/** The scopes each shorthand of `editor.tokenColorCustomizations` colours, as VS Code
 *  maps them (its keyword shorthand leaves `keyword.operator` out, which a scope match
 *  here cannot say; L4's operators have their own colour anyway). */
const SHORTHAND_SCOPES: Record<string, string[]> = {
  comments: ['comment'],
  strings: ['string'],
  keywords: ['keyword', 'keyword.control', 'storage'],
  numbers: ['constant.numeric'],
  types: ['entity.name.type', 'entity.name.class', 'support.type'],
  functions: ['entity.name.function', 'support.function'],
  variables: ['variable', 'entity.name.variable'],
}

const stripJsonComments = (raw: string) =>
  raw.replace(/\/\/.*$/gm, '').replace(/\/\*[\s\S]*?\*\//g, '')

/**
 * Try to read the active theme's JSON file and extract its token colors.
 */
function readThemeTokenColors(): ThemeColors {
  const none: ThemeColors = { rules: [], semantic: {} }
  const themeId = vscode.workspace
    .getConfiguration('workbench')
    .get<string>('colorTheme')
  if (!themeId) return none

  for (const ext of vscode.extensions.all) {
    const themes = ext.packageJSON?.contributes?.themes as
      | Array<{ id?: string; label?: string; path?: string }>
      | undefined
    if (!themes) continue

    const match = themes.find((t) => t.id === themeId || t.label === themeId)
    if (!match?.path) continue

    const themePath = path.join(ext.extensionPath, match.path)
    try {
      // Handle JSON with comments (JSONC) by stripping them
      const parsed = JSON.parse(
        stripJsonComments(fs.readFileSync(themePath, 'utf-8'))
      ) as {
        tokenColors?: ThemeTokenColorRule[]
        semanticTokenColors?: Record<string, SemanticColor>
        include?: string
      }

      let rules = parsed.tokenColors ?? []
      let semantic = parsed.semanticTokenColors ?? {}

      // If the theme includes a base theme, read that too
      if (parsed.include) {
        const basePath = path.join(path.dirname(themePath), parsed.include)
        try {
          const baseParsed = JSON.parse(
            stripJsonComments(fs.readFileSync(basePath, 'utf-8'))
          ) as {
            tokenColors?: ThemeTokenColorRule[]
            semanticTokenColors?: Record<string, SemanticColor>
          }
          // Base rules first, then theme-specific rules override
          rules = [...(baseParsed.tokenColors ?? []), ...rules]
          semantic = { ...(baseParsed.semanticTokenColors ?? {}), ...semantic }
        } catch {
          // Ignore base theme read errors
        }
      }

      return { rules, semantic }
    } catch {
      // Ignore parse errors, fall through to defaults
    }
  }
  return none
}

interface TokenColorCustomizations {
  textMateRules?: ThemeTokenColorRule[]
  [shorthandOrTheme: string]: unknown
}

interface SemanticTokenColorCustomizations {
  enabled?: boolean
  rules?: Record<string, SemanticColor>
  [theme: string]: unknown
}

/**
 * The user's customizations of a setting that VS Code applies to this theme:
 * the global ones, then those in its `[Theme Name]` block, which win.
 */
function customizationsFor<T extends object>(setting: string): T[] {
  const all =
    vscode.workspace
      .getConfiguration('editor')
      .get<T & Record<string, unknown>>(setting) ??
    ({} as T & Record<string, unknown>)
  const themeId = vscode.workspace
    .getConfiguration('workbench')
    .get<string>('colorTheme')
  const forTheme = themeId ? all[`[${themeId}]`] : undefined
  return forTheme && typeof forTheme === 'object' ? [all, forTheme as T] : [all]
}

/** The user's TextMate rules (`editor.tokenColorCustomizations`), in the order they apply. */
function customTextMateRules(): ThemeTokenColorRule[] {
  const out: ThemeTokenColorRule[] = []
  for (const block of customizationsFor<TokenColorCustomizations>(
    'tokenColorCustomizations'
  )) {
    for (const [key, scopes] of Object.entries(SHORTHAND_SCOPES)) {
      const value = block[key]
      const foreground =
        typeof value === 'string'
          ? value
          : (value as { foreground?: string } | undefined)?.foreground
      if (foreground) out.push({ scope: scopes, settings: { foreground } })
    }
    out.push(...(block.textMateRules ?? []))
  }
  return out
}

/** The user's semantic colours (`editor.semanticTokenColorCustomizations`), unless off. */
function customSemanticColors(): Record<string, SemanticColor> | undefined {
  let out: Record<string, SemanticColor> = {}
  let enabled: boolean | undefined
  for (const block of customizationsFor<SemanticTokenColorCustomizations>(
    'semanticTokenColorCustomizations'
  )) {
    if (typeof block.enabled === 'boolean') enabled = block.enabled
    out = { ...out, ...(block.rules ?? {}) }
  }
  return enabled === false ? undefined : out
}

/**
 * The colour a semantic token type is given by these selectors: the plain type
 * (`variable`), or the type for L4 (`variable:l4`), which wins.
 */
function semanticColor(
  colors: Record<string, SemanticColor>,
  type: string
): string | undefined {
  const pick = (c: SemanticColor | undefined) =>
    typeof c === 'string' ? c : c?.foreground
  return pick(colors[`${type}:l4`]) ?? pick(colors[type])
}

/**
 * Find the foreground color for a given TextMate scope from the token rules.
 * Longer/more-specific scope matches take priority.
 */
function findColor(
  rules: ThemeTokenColorRule[],
  scopes: string[]
): string | undefined {
  let bestColor: string | undefined
  let bestSpecificity = -1

  for (const rule of rules) {
    if (!rule.settings?.foreground) continue
    const ruleScopes = Array.isArray(rule.scope)
      ? rule.scope
      : rule.scope
        ? [rule.scope]
        : []

    for (const ruleScope of ruleScopes) {
      for (const targetScope of scopes) {
        if (
          targetScope === ruleScope ||
          targetScope.startsWith(ruleScope + '.') ||
          ruleScope.startsWith(targetScope + '.') ||
          ruleScope.startsWith(targetScope)
        ) {
          // More specific (longer) rule scope wins; of equals, the later
          // rule, as a theme's rules win over its base's and the user's over both
          const specificity = ruleScope.length
          if (specificity >= bestSpecificity) {
            bestSpecificity = specificity
            bestColor = rule.settings.foreground
          }
        }
      }
    }
  }
  return bestColor
}

/**
 * Get token colors from the active VS Code theme.
 * Reads the theme file and falls back to sensible defaults.
 */
export function getTokenColors(): TokenColors {
  const kind = vscode.window.activeColorTheme.kind
  const defaults = defaultsForKind(kind)
  const theme = readThemeTokenColors()
  const rules = [...theme.rules, ...customTextMateRules()]
  const custom = customSemanticColors()

  const colors: TokenColors = { ...defaults }
  for (const [tokenType, scopes] of SCOPE_MAP) {
    const found = findColor(rules, scopes)
    if (found) {
      colors[tokenType] = found
    }
  }

  // If directive color wasn't found via meta.preprocessor, try plain keyword scope
  if (!findColor(rules, SCOPE_MAP.find(([k]) => k === 'directive')![1])) {
    const kwFallback = findColor(rules, ['keyword'])
    if (kwFallback) colors.directive = kwFallback
  }

  // Semantic colours win, as in the editor: the theme's, then the user's.
  for (const [tokenType, type] of Object.entries(SEMANTIC_TYPE) as [
    keyof TokenColors,
    string,
  ][]) {
    const found =
      (custom && semanticColor(custom, type)) ??
      semanticColor(theme.semantic, type)
    if (found) colors[tokenType] = found
  }

  return colors
}

/**
 * Generate a CSS <style> block with --l4-tok-* custom properties.
 */
export function tokenColorsToCSS(colors: TokenColors): string {
  return `<style id="l4-token-colors">
:root {
  --l4-tok-keyword: ${colors.keyword};
  --l4-tok-directive: ${colors.directive};
  --l4-tok-comment: ${colors.comment};
  --l4-tok-string: ${colors.string};
  --l4-tok-number: ${colors.number};
  --l4-tok-variable: ${colors.variable};
  --l4-tok-operator: ${colors.operator};
  --l4-tok-identifier: ${colors.identifier};
}
</style>`
}
