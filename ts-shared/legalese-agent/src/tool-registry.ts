import type { AiTool } from './ports.js'

/**
 * OpenAI function-tool declarations for the built-in client-side
 * tools. These ship to the AI service in the `tools` field of the chat
 * request; the AI service passes them through to the provider and streams
 * back tool_call deltas when the model invokes one.
 *
 * Names use `category__name` with a double-underscore separator so a
 * prefix split gives the dispatcher the right category. Third-party
 * MCP tools later namespace as `{serverId}__{toolName}` and land in
 * the same switch.
 */
export const BUILTIN_TOOLS: AiTool[] = [
  {
    type: 'function',
    function: {
      name: 'fs__read_file',
      description:
        'Read a file or list a directory, one line per entry. Response prefixed with `[<path> <start>-<end>/<total>]` (or `[<path> keywords="…" matches=N chunks=K/M]` with `search_keywords`); when `<end> < <total>` more lines remain — call again with `startLine=<end>+1`. Capped at 500 lines and 4000 chars per call; naming an `endLine` raises the character cap to 24000, so ask for the range you want. Directories: `name/` for subdirs, directories first. `.git`, `node_modules`, `.DS_Store` hidden.',
      parameters: {
        type: 'object',
        additionalProperties: false,
        properties: {
          path: {
            type: 'string',
            description: 'Workspace path. Use `.` for the workspace root.',
          },
          startLine: { type: 'number', description: '1-based, default 1.' },
          endLine: {
            type: 'number',
            description: '1-based inclusive, default startLine+499.',
          },
          search_keywords: {
            type: 'string',
            description:
              'Search patterns. Each space-separated pattern is a case-insensitive regex (grep -E style: `^ $ . * + ? | ( ) [ ] {n,m}`, `\\s \\d \\w \\b`); a line is a hit if it matches ANY of them (OR). Spaces inside `()`, `[]`, `{}`, backticks or double quotes stay in one pattern, so `^DECIDE.*(sum|`greater of`)` is one pattern and `"net income"` is a phrase. A pattern that isn\'t a valid regex is matched as plain text and the result says so. For files, matches carry 2 lines of context (hits prefixed `>>>`, context `   `, chunks joined `---`). For directories, the tree is walked recursively and both file and folder NAMES and file CONTENTS are searched, so use this on `.` to find a file: header `[<dir>/ keywords="…" names=N matches=M files=K]`, then name hits as `<path>` rows (folders end in `/`), then content hits as `<path>:<lineno>: <text>` rows. Files over 1 MB are matched by name only, counted as `over1MB=N` in the header. Build output (`dist`, `.turbo` and the like) is left out unless the search starts inside it. Paths can be passed straight back to this tool.',
          },
        },
        required: ['path'],
      },
    },
  },
  {
    type: 'function',
    function: {
      name: 'fs__create_file',
      description:
        'Create a file. Pass `content` with the initial text. If the name is taken, the text goes to the first free `-N` name (`foo.l4` becomes `foo-1.l4`) and the existing file stays as it was: read the result, because it names the file that was really written. Without `content` the file gets a seed line to replace with fs__edit_file, and an existing name is an error. For a large file, create it with a first part and add the rest with fs__edit_file, so a mistake is caught early.',
      parameters: {
        type: 'object',
        additionalProperties: false,
        properties: {
          path: { type: 'string', description: 'Workspace path.' },
          content: {
            type: 'string',
            description: 'Initial text of the file.',
          },
        },
        required: ['path'],
      },
    },
  },
  {
    type: 'function',
    function: {
      name: 'fs__edit_file',
      description:
        'String-anchored find/replace. Without `startLine`, `old` must appear in the file EXACTLY ONCE — include surrounding context lines if the natural snippet repeats. With `startLine`, the first occurrence after that line is taken. **`old` must be a non-empty anchor; whole-file replacement is not supported.** Pass `edits` for up to 5 changes to one file in one call: they run in order, the file is checked after each, and the run stops at the first change that fails or leaves the file worse, so put definitions before the code that uses them. The result lists what was applied. **Prefer smaller edits.** A huge `new` payload risks the model hitting max_tokens mid-stream, leaving the file untouched.',
      parameters: {
        type: 'object',
        additionalProperties: false,
        properties: {
          path: { type: 'string', description: 'Workspace path.' },
          edits: {
            type: 'array',
            maxItems: 5,
            description:
              'Several changes to this file, instead of `old`/`new`. Each `old` must match the file as the earlier changes left it.',
            items: {
              type: 'object',
              additionalProperties: false,
              properties: {
                old: { type: 'string' },
                new: { type: 'string' },
                startLine: { type: 'number' },
              },
              required: ['old', 'new'],
            },
          },
          old: {
            type: 'string',
            description:
              'Exact non-empty text to replace. Must be unique in the file unless `startLine` is set. Empty string is rejected — split big rewrites into multiple smaller fs__edit_file calls.',
          },
          new: {
            type: 'string',
            description:
              'Replacement text. Pass "" to delete the `old` snippet.',
          },
          startLine: {
            type: 'number',
            description:
              'Optional 1-based line to anchor the search — First occurrence of `old` strictly after this line. Leave some buffer (~5-10 lines)',
          },
        },
        required: ['path'],
      },
    },
  },
  {
    type: 'function',
    function: {
      name: 'fs__delete_file',
      description:
        'Delete a file. It stays recoverable, and the user may be asked to confirm.',
      parameters: {
        type: 'object',
        additionalProperties: false,
        properties: {
          path: { type: 'string', description: 'Workspace path.' },
        },
        required: ['path'],
      },
    },
  },
  {
    type: 'function',
    function: {
      name: 'fs__copy_file',
      description:
        "Copy a text file to another path in one step. `from` can also be an address, to work from a copy of L4 found elsewhere without reading it: a file in the Legalese Commons repository (its `https://github.com/legalese/commons/blob/…` page or raw link), a play.legalese.com link to a program, or a deployment's source file, `<deploymentUrl>/deployments/<deployment>/files/<path>`; no other sites. `overwrite` replaces an existing file at `to`; `deleteSource` removes `from` afterwards, making it a move.",
      parameters: {
        type: 'object',
        additionalProperties: false,
        properties: {
          from: {
            type: 'string',
            description: 'Workspace path or address to copy.',
          },
          to: {
            type: 'string',
            description: 'Workspace path of the copy.',
          },
          overwrite: {
            type: 'boolean',
            description: 'Replace `to` if it exists. Default false.',
          },
          deleteSource: {
            type: 'boolean',
            description: 'Delete `from` after copying. Default false.',
          },
        },
        required: ['from', 'to'],
      },
    },
  },
  {
    type: 'function',
    function: {
      name: 'docx__read',
      description:
        'Read a Word (.docx) file: its paragraphs, each as `[id]` and the number Word shows on it, with tracked changes accepted; or its footnotes; or its comments, each as `[id]`.',
      parameters: {
        type: 'object',
        additionalProperties: false,
        properties: {
          path: { type: 'string', description: 'Workspace path.' },
          show: {
            type: 'string',
            enum: ['text', 'footnotes', 'comments'],
            description: 'What to read. Default text.',
          },
          from: {
            type: 'number',
            description: 'The paragraph (or note) to start at, from 1.',
          },
          search: {
            type: 'string',
            description: 'Only the paragraphs that contain this text.',
          },
        },
        required: ['path'],
      },
    },
  },
  {
    type: 'function',
    function: {
      name: 'docx__create',
      description:
        "Create a new Word (.docx) file from Markdown, with Word styles and Word list numbering. `#` is the title, `##` and `###` headings; a blank line between paragraphs. `1.` items are numbered by Word, nested by indenting them under an item: 1. → 1.1 → (a) → (i); a list starts at the number its first item has. `-` items are bullets. A paragraph indented under an item belongs to it. `**bold**`, `*italic*`, `[text](https://…)`, `>` for an indented quote. `| a | b |` rows make a table, ruled when a `|---|---|` line follows the first row (leave it out for signature blocks). A line `---` starts a new page. Don't type numbers such as 1.1 or (a) into the text: Word adds them. No file is replaced: a taken name gets the first free `-N`.",
      parameters: {
        type: 'object',
        additionalProperties: false,
        properties: {
          path: {
            type: 'string',
            description: 'Workspace path of the new file, ending in .docx.',
          },
          content: {
            type: 'string',
            description: 'The document, in Markdown.',
          },
        },
        required: ['path', 'content'],
      },
    },
  },
  {
    type: 'function',
    function: {
      name: 'docx__review',
      description:
        "Write changes and comments into a copy of a Word (.docx) file, as tracked changes and Word comments by Legalese AI, and save it as a new file. The file itself is never changed. Each call writes a whole new copy of the file, so send every finding in one call. A finding names a paragraph by its id from docx__read: `quote` picks words in it; `comment` comments on them; `replace` gives new wording for them; `insertAfter` adds new paragraphs after the paragraph. `comments` replies to or resolves the file's own comments.",
      parameters: {
        type: 'object',
        additionalProperties: false,
        properties: {
          path: { type: 'string', description: 'The Word file.' },
          output: {
            type: 'string',
            description:
              'Path of the copy. Default: `<name>-reviewed.docx` beside the file. A taken name gets the first free `-N`.',
          },
          findings: {
            type: 'array',
            items: {
              type: 'object',
              additionalProperties: false,
              properties: {
                paragraph: {
                  type: 'string',
                  description: 'The paragraph id from docx__read.',
                },
                quote: {
                  type: 'string',
                  description:
                    'Exact words of the paragraph. Required with replace.',
                },
                comment: {
                  type: 'string',
                  description: 'The Word comment.',
                },
                replace: {
                  type: 'string',
                  description: 'New wording for the quoted words.',
                },
                insertAfter: {
                  type: 'string',
                  description:
                    'New paragraphs, one per line, formatted and numbered like this one: leave their numbers out.',
                },
              },
              required: ['paragraph'],
            },
          },
          comments: {
            type: 'array',
            items: {
              type: 'object',
              additionalProperties: false,
              properties: {
                id: {
                  type: 'string',
                  description: 'A comment id from docx__read.',
                },
                reply: { type: 'string' },
                resolved: { type: 'boolean' },
              },
              required: ['id'],
            },
          },
        },
        required: ['path'],
      },
    },
  },
  {
    type: 'function',
    function: {
      name: 'l4__refactor',
      description:
        "Apply a structured L4 refactor. The `action` discriminator selects the operation; more actions will be added over time. Today: `rename` substitutes an identifier across the file AND every file that IMPORTs it (driven by the LSP's references provider, so the file must currently type-check — use l4__evaluate first if unsure). Preserves backtick quoting per-occurrence: a source `\\`old name\\`` becomes `\\`new name\\``; if the new name contains spaces or punctuation it's wrapped in backticks everywhere automatically. Pass identifier names WITHOUT surrounding backticks. Prefer this tool over hand-rolling cross-file find/replace via fs__edit_file.",
      parameters: {
        type: 'object',
        additionalProperties: false,
        properties: {
          action: {
            type: 'string',
            enum: ['rename'],
            description:
              'Which refactor to apply. Supported: `rename` — substitute an identifier across the file and every importer. Reserved for future actions (extract, inline, …); pass exactly one of the listed enum values.',
          },
          path: {
            type: 'string',
            description:
              'Workspace path of any L4 file the action anchors on. For `rename`, this is a file containing the identifier (usually where it is DEFINED); the rename then propagates through all importers.',
          },
          oldName: {
            type: 'string',
            description:
              "Required when action='rename'. Current identifier (no surrounding backticks). Must appear in the source of `path`.",
          },
          newName: {
            type: 'string',
            description:
              "Required when action='rename'. New identifier (no surrounding backticks). May contain spaces/punctuation — backticks are added automatically where required.",
          },
        },
        required: ['action', 'path'],
      },
    },
  },
  {
    type: 'function',
    function: {
      name: 'l4__evaluate',
      description:
        'Type-check and run `#EVAL`/`#CHECK`/`#TRACE`. Returns errors if not clean, else directive results.',
      parameters: {
        type: 'object',
        additionalProperties: false,
        properties: {
          path: { type: 'string', description: 'Workspace path.' },
          timeoutMs: {
            type: 'number',
            description: 'Max compile wait ms (default 6000, cap 15000).',
          },
          mode: {
            type: 'string',
            enum: ['changed', 'full'],
            description:
              '`full` (default) prints every directive value. `changed` prints only directives added or whose value changed since the last l4__evaluate call; collapses to a single count line when nothing moved.',
          },
        },
        required: ['path'],
      },
    },
  },
  {
    type: 'function',
    function: {
      name: 'l4__analyse',
      description:
        'Look for weaknesses in the rules a file formalizes. `verify`: conditions of a BOOLEAN decision that can never hold together, alternatives that can never apply, conditions that add nothing; propositional, so silence proves nothing. `coverage`: every combination of the conditions a decision branches on, with an input that reaches it or a proof that none can. `prove`: proves each #ASSERT that reads an ASSUME for every value, or refutes it with a counterexample. `obligations`: for each #TRACE in the file (a contract and the events so far), where the contract stands, who owes what and by when, and what each act owed and each missed deadline would lead to; to ask about other events, write the #TRACEs in a file of their own that IMPORTs the contract. A part of the file with an error is left out and named. What the report could not decide comes with every reason and what to change. A finding is about the rules as written: check it against the source text first. If the encoding is faithful, the finding is a weakness of the text: report it, and do not change the rule to make it go away. Can take up to 2 minutes.',
      parameters: {
        type: 'object',
        additionalProperties: false,
        properties: {
          path: { type: 'string', description: 'Workspace path.' },
          analysis: {
            type: 'string',
            enum: ['verify', 'coverage', 'prove', 'obligations'],
          },
          decisions: {
            type: 'array',
            items: { type: 'string' },
            description:
              'verify, coverage: only these decisions, by name. Default: all.',
          },
          all: {
            type: 'boolean',
            description:
              'coverage: list every witness and every impossible combination. prove: ask about every rule too, with no #ASSERT needed: does it answer for every input, and can it be both TRUE and FALSE? obligations: list every contract too, with no #TRACE needed, as it stands before anything has happened. Slower.',
          },
          maxNodes: {
            type: 'number',
            description:
              'verify: skip a decision whose normal form has more nodes (default 4096).',
          },
          timeout: {
            type: 'number',
            description:
              'coverage, prove: seconds for each solver call and evaluation (default 10).',
          },
          depth: {
            type: 'number',
            description:
              'coverage, prove: how many steps of a rule that calls itself, or walks along a list, to look at (default 20). More takes longer.',
          },
          steps: {
            type: 'boolean',
            description:
              'obligations: also list what the contract did with each event.',
          },
        },
        required: ['path', 'analysis'],
      },
    },
  },
  {
    type: 'function',
    function: {
      name: 'meta__ask_user',
      description:
        'Ask the user a clarifying question and wait for their reply. Use sparingly — only when the task is genuinely ambiguous and you cannot proceed without a decision.',
      parameters: {
        type: 'object',
        additionalProperties: false,
        properties: {
          question: {
            type: 'string',
            description: 'Concise question text.',
          },
          choices: {
            type: 'array',
            items: { type: 'string' },
            description: 'Optional fixed choices. Omit for free-form answers.',
          },
        },
        required: ['question'],
      },
    },
  },
  {
    type: 'function',
    function: {
      name: 'meta__post_status_update',
      description:
        'Stream a brief progress update to the user mid-turn. The text renders inline as plain assistant prose (not as a tool-call card). Use during long multi-step tasks (doc lookups, validation loops, multi-file drafting) Keep it under ~120 characters, present tense, no markdown headings. Do not repeat same status, and do not duplicate final answer.',
      parameters: {
        type: 'object',
        additionalProperties: false,
        properties: {
          text: {
            type: 'string',
            description:
              'Short user-facing status sentence. Plain prose. Will be appended to the assistant message as if written it inline.',
          },
        },
        required: ['text'],
      },
    },
  },
]
