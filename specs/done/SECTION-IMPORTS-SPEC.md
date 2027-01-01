# IMPORT under a § heading

**Status:** Done
**Date:** 2026-12-31
**Scope:** checker, `l4 batch`, `jl4-service`, REPL, completions
**User docs:** [IMPORT in one section](../../doc/reference/libraries/README.md#import-in-one-section)

## The problem

An `IMPORT` counted only before the first `§`. One under a heading parsed, was checked, and brought in nothing, without a warning. The names it should have brought in were then reported as not defined.

A document that puts several laws or contracts in one file has a second problem. Each part needs its own libraries, and two of those can use one name for different things.

## What it does

An `IMPORT` under a heading brings the module's names into that section and the sections under it.

| Question                                                       | Answer                                                                 |
| -------------------------------------------------------------- | ---------------------------------------------------------------------- |
| Where are the names in scope?                                  | In the section and the sections under it                               |
| Does the place of the `IMPORT` in the section matter?          | No, as at the top of a file                                            |
| The name also comes from outside the section                   | The section's import is used                                           |
| The section also defines the name                              | An error, as at the top of a file                                      |
| Two imports of one section have the name                       | An error, as at the top of a file                                      |
| Another section uses a rule of this section                    | It can, and it can read the fields and match the constructors it gives |
| Another section writes the name of a type this section imports | An error, which names the module and the heading                       |
| Another file imports this file                                 | It gets the file's rules, and not the names the sections import        |
| Files that import each other through a heading                 | An import cycle, as at the top of a file                               |

## Rules

### Priority

An outer name gives way only when the imported one fits wherever the outer one does: a term of the same type or a more general one, or a type with as many parameters. A constructor is compared as if it made the imported type where its own type gives way too.

An outer name of another type stays, and the type decides which one is meant. Hiding every outer name of the same spelling would take `PLUS` on numbers away from a section that imports a library with `PLUS` for dates.

"Outer" is everything that is not in the section: the file's own definitions elsewhere, the imports at the top, and the imports of a section around it. An `IMPORT` that repeats one at the top therefore gives that module priority in its section.

### Fields and constructors

A field is found by the type of the record, and a constructor in a pattern by the type of the value, also where their names are not in scope. This holds in another section and in another file.

For a constructor it is a matter of safety. In `WHEN Red`, a name that nothing defines is a new name that matches every value. A rule would then answer for `Green` with the line for `Red`, and nothing would report it.

The type of a value can still be unknown where the pattern is read, as for the input of a function given to `filter`. The name is then the constructor, as it is with the `IMPORT` at the top of the file. If the type turns out to be another, that is a type error.

### Messages

`check/unknown-identifier` and `check/ambiguous-identifier` name the module and the headings when an `IMPORT` under another heading has the name, and say how to have it here.

### Tools that add text to a file

`l4 batch` and `jl4-service` call a rule by adding a few definitions and an `#EVAL` to its file. They stood at the end of the file, which is in the last section. They now go in the rule's own section, before the next heading (`L4.SectionText`). A file with no `IMPORT` under a heading gets them at the end, as before.

A line typed in the REPL is under a heading of its own. If it does not check there, it is checked once more with the file's section imports at the top.

## Where it lives

| What                                    | Where                                                     |
| --------------------------------------- | --------------------------------------------------------- |
| Which section has which imports         | `sectionImportDecls`, `importsInScopeAt` in `L4.Syntax`   |
| What an import carries into the checker | `unionDependencyCheckEnv` in `L4.TypeCheck.Types`         |
| Scope and priority                      | `withSectionImports`, `givesWayTo` in `L4.TypeCheck`      |
| Fields and constructors by type         | `membersOutOfScope`, `memberByType`, `constructorsOfSlot` |
| The section a tool's text goes in       | `L4.SectionText`                                          |
| Completions                             | `completions` in `LSP.L4.Actions`                         |

## Tests

- `SectionImportSpec` and `ImportResolutionSpec` in `jl4-core-test`: scope, priority, messages, cycles.
- `jl4/examples/ok/import-under-section*.l4` and `jl4/examples/not-ok/tc/import-under-section*.l4`: the answers and the errors.
- `IntegrationSpec` in `jl4-service-test`, `l4-cli-test` and `SectionImportCompletionSpec` in `jl4-lsp-test`: the tools.

## Not done

- A section cannot import only some names of a module, or import it under another name.
- A name that a section imports cannot be written from another section with the section's name in front of it (`` `Growth`'s exp ``).
