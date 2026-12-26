# Diagnostic codes

Every diagnostic `jl4-lsp` reports has a stable string code in the LSP `code` field, so tools never need to match on message text. `jl4-lsp-test` checks this list against the source.

**A code is API.** It is a descriptive slug, `area/what-happened`, not a number. A code is not renamed casually and is never reused for something else, even after its diagnostic is gone. Rewording a message does not change its code. A code never contains anything the user wrote.

The area says what kind of finding it is, not which stage reported it: a warning from the type checker has a `lint/` code and the source `check`.

Each diagnostic also has a `codeDescription` whose `href` comes from one formula, with no table:

```text
https://legalese.com/l4/reference/errors#<code with / replaced by ->
```

`check/unknown-identifier` links to `...#check-unknown-identifier`. Entries of the [error reference](../doc/reference/errors/README.md) take a code through an explicit anchor. A code with no entry links to the top of that page.

## Seeing a code from the command line

`l4` prints each diagnostic as a block on stderr, with the code on its own line, indented two spaces:

```text
File:     example.l4
  Hidden:   no
  Range:    2:11-2:11
  Source:   parser
  Severity: DiagnosticSeverity_Error
  Code:     parse/unexpected-plus
  Message:
```

Match it with `^\s*Code:\s+(\S+)$`.

- `l4 check` shows `parse/`, `check/`, `lint/`, `import/`, `file/` and `internal/` codes. It does not evaluate, so it shows no `eval/` codes.
- `l4 run` also shows `eval/` codes, including those of passing directives.
- `l4 check --json` has the same blocks as strings in `diagnostics`.

## parse/

| Code                                     | Meaning                                                                                               |
| ---------------------------------------- | ----------------------------------------------------------------------------------------------------- |
| `parse/ending-hence-unclear`             | A clause near an UNTIL or EXPIRES could belong to the ending line or to a rule in the part that ends. |
| `parse/ending-misplaced`                 | An UNTIL or EXPIRES stands where none can.                                                            |
| `parse/indentation`                      | A token is not indented as the construct it is in requires.                                           |
| `parse/tab-character`                    | A tab outside a string, a comment and an annotation: one for each run.                                |
| `parse/unexpected-<kind>`                | A token of this kind cannot come here, see below.                                                     |
| `parse/second-hence`                     | A `HENCE` for a rule that already has one.                                                            |
| `parse/second-lest`                      | A `LEST` for a rule that already has one.                                                             |
| `parse/hence-after-lest`                 | A `HENCE` after the rule's `LEST`.                                                                    |
| `parse/hence-or-lest-belongs-to-no-rule` | A `HENCE` or `LEST` that belongs to no rule.                                                          |
| `parse/syntax-error`                     | Any other syntax error, including a character that cannot start a token.                              |

`<kind>` is one of:

- A keyword, spelled as the language spells it, such as `parse/unexpected-WITH`: `A`, `ABOVE`, `AKA`, `ALL`, `AN`, `AND`, `AS`, `ASSUME`, `AT`, `BE`, `BECAUSE`, `BELOW`, `BRANCH`, `BREACH`, `BY`, `CONCAT`, `CONSIDER`, `DECIDE`, `DECLARE`, `DIVIDED`, `DO`, `DOES`, `ELSE`, `ENV`, `EQUALS`, `EXACTLY`, `FETCH`, `FOLLOWED`, `FOR`, `FROM`, `FUNCTION`, `GIVEN`, `GIVES`, `GIVETH`, `GREATER`, `HAS`, `HENCE`, `IF`, `IMPLIES`, `IMPORT`, `IN`, `IS`, `LEAST`, `LESS`, `LEST`, `LET`, `LIST`, `MAY`, `MEAN`, `MEANS`, `MINUS`, `MODULO`, `MOST`, `MUST`, `NOT`, `OF`, `ONE`, `OR`, `OTHERWISE`, `PARTY`, `PLUS`, `POST`, `PROVIDED`, `RAND`, `ROR`, `SHANT`, `STARTING`, `THAN`, `THE`, `THEN`, `TIMES`, `TO`, `TYPE`, `UNLESS`, `WHEN`, `WHERE`, `WITH`, `WITHIN`, `YIELD`.
- One of these words:
  - values: `identifier`, `number`, `string`, `genitive` (`'s`);
  - layout and the rest: `annotation`, `caret`, `comment`, `directive`, `end-of-input`, `symbol`, `whitespace`;
  - punctuation: `bullet`, `close-brace`, `close-bracket`, `close-paren`, `colon`, `comma`, `dot`, `ellipsis`, `ellipsis-or`, `open-brace`, `open-bracket`, `open-paren`, `percent`, `ref-close`, `ref-open`, `section-sign`, `semicolon`;
  - operators: `and`, `divided-by`, `double-equals`, `equals`, `greater-equals`, `greater-than`, `implies`, `less-equals`, `less-than`, `minus`, `not-equals`, `or`, `plus`, `times`.

## check/

The `check/export-*` codes of the export check (source `export`) are warnings: the `@export` is not deployed, and the file still checks.
Three come from the type checker instead and are errors: `check/export-assume-arity-input`, `check/export-assume-name-clash` and `check/export-assume-untyped-input`.

| Code                                        | Meaning                                                                                  |
| ------------------------------------------- | ---------------------------------------------------------------------------------------- |
| `check/ambiguous-identifier`                | Several definitions fit this name, and none can be chosen.                               |
| `check/ambiguous-operator`                  | Several types fit this operator, and none can be chosen.                                 |
| `check/ambiguous-phrase`                    | Items written in a row read as calls in more than one way.                               |
| `check/ambiguous-type`                      | Several types have this name, and none can be chosen.                                    |
| `check/clause-in-mixfix-form`               | A clause is written the way a mixfix rule in scope is written.                           |
| `check/clause-pattern-count`                | Clauses have another number of patterns than the GIVEN has inputs.                       |
| `check/cyclic-computed-fields`              | Computed fields depend on each other in a ring.                                          |
| `check/cyclic-type-synonyms`                | Type synonyms refer to each other in a ring.                                             |
| `check/definition-in-mixfix-form`           | A definition is written like a mixfix rule, with a stray input.                          |
| `check/duplicate-name`                      | A name occurs twice where names must be distinct.                                        |
| `check/export-assume-reached`               | An `@export` reads an ASSUME that an imported module declares.                           |
| `check/export-clauses-without-given`        | An `@export` of clauses with no GIVEN.                                                   |
| `check/export-deontic-type`                 | An `@export` takes a DEONTIC, or returns one inside another type.                        |
| `check/export-event-type`                   | An `@export` takes or returns an EVENT.                                                  |
| `check/export-function-input`               | An `@export` has an input of a function type.                                            |
| `check/export-function-result`              | An `@export` returns a function.                                                         |
| `check/export-unsupported-type`             | An `@export` takes or returns a type with no JSON form yet.                              |
| `check/internal-error`                      | A bug in the checker.                                                                    |
| `check/invalid-type-parameter`              | A parameter of a type declaration is not of type TYPE.                                   |
| `check/last-day-not-a-day`                  | What EXPIRES ON or EXPIRES AFTER is given is no day, or no length of time.               |
| `check/missing-named-arguments`             | A call with named arguments leaves some out.                                             |
| `check/name-not-in-definition`              | A name in the signature is not in the definition.                                        |
| `check/name-not-in-signature`               | A name in the definition is not in the signature.                                        |
| `check/not-a-function`                      | Something that is not a function is applied to arguments.                                |
| `check/result`                              | The answer to a `#CHECK`. Severity Information.                                          |
| `check/supplied-computed-field`             | A record constructor supplies a computed field.                                          |
| `check/type-mismatch`                       | A value has another type than the place it is in requires.                               |
| `check/type-synonym-chain-too-long`         | A chain of type synonyms is too long to follow.                                          |
| `check/unknown-identifier`                  | Nothing in scope defines this name.                                                      |
| `check/unreadable-phrase`                   | Items written in a row read as no call of the rules they name.                           |
| `check/wrong-argument-count`                | A function is applied to the wrong number of arguments.                                  |
| `check/wrong-type-argument-count`           | A type is applied to the wrong number of arguments.                                      |
| `check/absolute-edge-anchored`              | AFTER a DATE given an OF anchor.                                                         |
| `check/action-pattern-not-comparable`       | An action pattern pins a value that cannot be compared, such as a function.              |
| `check/ambiguous-implicit-supply`           | A WITH names an input the callee reads under several same-spelled section inputs.        |
| `check/ambiguous-root-binders`              | A directive or `@export` reads several same-spelled section inputs.                      |
| `check/anchor-not-an-instant`               | The anchor after OF in a WITHIN or AFTER is neither a NUMBER nor a DATE.                 |
| `check/anchor-unavailable`                  | OF THE JOIN, THE DEADLINE or THE ARMING where that position does not exist.              |
| `check/arming-unavailable`                  | THE ARMING as a value where no obligation has been entered.                              |
| `check/before-on-join-line`                 | BEFORE a date on a join line.                                                            |
| `check/breach-by-list-needs-party-type`     | BREACH BY names a list where the rule's party type is not known.                         |
| `check/continuation-without-join`           | An EVERY with a HENCE or LEST has no join line.                                          |
| `check/empty-breach-by`                     | BREACH BY names an empty list.                                                           |
| `check/empty-window`                        | A window that closes before it opens.                                                    |
| `check/export-assume-arity-input`           | An `@export` reads an ASSUME that takes inputs.                                          |
| `check/export-assume-name-clash`            | An `@export` has an input spelled as an ASSUME it reads.                                 |
| `check/export-assume-untyped-input`         | An `@export` reads an ASSUME that has no type written.                                   |
| `check/fixity-annotation-malformed`         | A fixity annotation whose level is not a whole number from 1 to 9.                       |
| `check/fixity-conflict`                     | An operator with disagreeing fixity declarations in scope.                               |
| `check/fixity-reassociation-clash`          | An operator chain that fixity cannot group without parentheses.                          |
| `check/implicit-crosses-import`             | An `@export` reaches an imported definition that takes section inputs.                   |
| `check/join-without-every`                  | A join line (ONCE ...) under a single PARTY, not an EVERY.                               |
| `check/jsondecode-at-type-parameter`        | A JSONDECODE applied where the type to decode into mentions a type parameter.            |
| `check/jsondecode-passed-at-type-parameter` | A bare JSONDECODE handed on as a function at a type that mentions a type parameter.      |
| `check/lifecycle-unavailable`               | THE JOIN or THE DEADLINE with no such position; THE TIME OF THE ACTION outside a guard.  |
| `check/means-on-alternative-field`          | A MEANS clause on a payload field of an enum constructor.                                |
| `check/misattached-section-given`           | A column-1 GIVEN declares a name the declaration below it never uses.                    |
| `check/misdelivered-implicit-supply`        | A WITH value checked against one section input would reach another of the same spelling. |
| `check/nonassertable-on-non-definition`     | `@nonassertable` above something that is not a definition.                               |
| `check/opened-field-collision-at-opening`   | An input opens a field name an earlier input already opens.                              |
| `check/opened-field-collision-at-read`      | A bare field name that several opened inputs have, at the read.                          |
| `check/opening-not-an-instant`              | The value after AFTER is neither a NUMBER nor a DATE.                                    |
| `check/read-refused`                        | A norm-log read with no instant, of wrong arity, or matching no norm.                    |
| `check/regulative-actor-mismatch`           | A party performs an action that belongs to another actor.                                |
| `check/restated-section-binder`             | A definition's GIVEN restates a name a section GIVEN binds.                              |
| `check/rule-types-left-out`                 | A rule that says IS A TYPE leaves its GIVETH or an input's type out.                     |
| `check/typically-on-computed-field`         | A TYPICALLY default on a computed field.                                                 |
| `check/typically-on-type-variable`          | A TYPICALLY default on a type.                                                           |
| `check/typically-requires-type`             | A TYPICALLY default on a name with no explicit type.                                     |
| `check/typically-value-not-a-literal`       | A TYPICALLY default that is not a literal.                                               |
| `check/untyped-rule-bound-to-type-variable` | A rule with types left out was fixed to a type that exists only inside another rule.     |
| `check/unread-implicit-supply`              | A WITH names a section input the callee does not read.                                   |
| `check/whose-not-a-field`                   | The first word of a WHOSE line is not a field of the cast.                               |
| `check/whose-operand-not-bare`              | A WHOSE line does not begin with a bare word.                                            |
| `check/whose-without-cast`                  | WHOSE under an EVERY with no cast to take fields from.                                   |
| `check/ends-because-needs-reason`           | An `@ends-because` with no reason after it on its line.                                  |
| `check/ends-because-on-non-definition`      | `@ends-because` above something that is not a definition, such as an input.              |
| `check/withal-fields-without-default`       | A record's WITHAL names fields that declare no TYPICALLY.                                |
| `check/withal-misused`                      | WITHAL on something that is not a record whose defaults it can take.                     |
| `check/duplicate-update-field`              | A BUT WITH gives one field two values.                                                   |
| `check/update-base-not-record`              | A BUT WITH on a value that is not a record with one shape.                               |
| `check/update-base-type-unknown`            | A BUT WITH on a value whose type is not yet known where it is written.                   |
| `check/update-needs-brackets`               | Brackets are needed: a list with commas inside a field of another, or BUT WITH after OF. |

## lint/

Warnings, except `lint/redundant-lang-en`, which is a hint.

| Code                                   | Source                                                                                       | Meaning                                                                                    |
| -------------------------------------- | -------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------ |
| `lint/ambiguous-nlg`                   | `parser`                                                                                     | Two `@nlg` in one language on one name.                                                    |
| `lint/and-or-same-indentation`         | `linter`                                                                                     | AND and OR at one indentation.                                                             |
| `lint/annotation-not-attached`         | `parser`                                                                                     | An `@nlg` attached to nothing.                                                             |
| `lint/annotation-without-location`     | `parser`                                                                                     | An annotation with no source location: a bug.                                              |
| `lint/arithmetic-layout-changed`       | `parser`                                                                                     | Arithmetic over several lines that its layout groups otherwise than on one line.           |
| `lint/clause-arity-changed`            | `check`                                                                                      | A definition after clauses that is not another clause.                                     |
| `lint/empty-nlg`                       | `parser`                                                                                     | An `@nlg` with no text.                                                                    |
| `lint/ending-act-is-forbidden`         | The act that ends a part is one that a ban in the part forbids, and is then no breach.       |
| `lint/ending-drops-a-duty`             | A duty that follows from somebody else's performance is dropped when the part it is in ends. |
| `lint/ending-drops-an-instalment`      | A second step of a remedy is dropped when the part it is in ends.                            |
| `lint/ending-drops-what-follows`       | What follows an ending is dropped when a part round it ends first.                           |
| `lint/ending-names-no-act`             | An ending line has a new name where an act was probably meant, and any act matches it.       |
| `lint/export-untyped-given`            | `export`                                                                                     | An `@export` with a GIVEN that has no written type.                                        |
| `lint/lang-overridden`                 | `parser`                                                                                     | A `@lang` line that a later one overrides.                                                 |
| `lint/lone-lang-tag`                   | `parser`                                                                                     | An `@nlg` tag that nothing else in the module backs.                                       |
| `lint/misplaced-clause-annotation`     | `check`                                                                                      | An annotation above a later clause.                                                        |
| `lint/non-exhaustive-clauses`          | `check`                                                                                      | A multi-clause definition does not cover all cases.                                        |
| `lint/nlg-omits-no-input`              | `check`                                                                                      | A `%_name%` marker that names no input of the rule, so it prints as written.               |
| `lint/non-exhaustive-match`            | `check`                                                                                      | A CONSIDER does not cover all cases.                                                       |
| `lint/redundant-branch`                | `check`                                                                                      | A CONSIDER branch that is never reached.                                                   |
| `lint/redundant-lang-en`               | `linter`                                                                                     | A `@lang en` line that can go.                                                             |
| `lint/ref-after-code`                  | `parser`                                                                                     | A `@ref` after code on its line, with nothing following it.                                |
| `lint/ref-not-attached`                | `parser`                                                                                     | A `@ref` with nothing after it to attach to.                                               |
| `lint/spaced-nlg-slot`                 | `parser`                                                                                     | A `% name %` slot with spaces, which prints as plain text.                                 |
| `lint/unreachable-clause`              | `check`                                                                                      | A clause that is never used.                                                               |
| `lint/action-pattern-reference`        | `check`                                                                                      | A bare name in an action was read as a reference to what it names. Severity Information.   |
| `lint/fractional-trace-stamp`          | `check`                                                                                      | A fractional `#TRACE` event stamp, which `l4 explore` ignores. Severity Information.       |
| `lint/dated-time-of-the-action`        | `check`                                                                                      | THE TIME OF THE ACTION compared with a number below 365, on a dated trace.                 |
| `lint/deprecated-assume`               | `check`                                                                                      | An ASSUME, which is deprecated.                                                            |
| `lint/deprecated-exactly`              | `check`                                                                                      | An EXACTLY in an action, which is deprecated.                                              |
| `lint/deprecated-typically`            | `check`                                                                                      | A TYPICALLY default, which is deprecated and is to be removed.                             |
| `lint/deprecated-withal`               | `check`                                                                                      | A WITHAL, which is deprecated and is to be removed.                                        |
| `lint/fixity-ignored-non-binary`       | `check`                                                                                      | A fixity annotation on a definition that is not a binary infix operator.                   |
| `lint/fixity-not-attached`             | `parser`                                                                                     | A fixity annotation attached to nothing.                                                   |
| `lint/lifecycle-noun-hides-name`       | `check`                                                                                      | THE JOIN, THE DEADLINE or THE ARMING, if the program defines a value so spelled.           |
| `lint/now-in-provided`                 | `check`                                                                                      | NOW, TODAY or CURRENTTIME in a PROVIDED; THE TIME OF THE ACTION is the action's.           |
| `lint/nonassertable-not-attached`      | `parser`                                                                                     | `@nonassertable` attached to nothing.                                                      |
| `lint/nonassertable-same-line`         | `parser`                                                                                     | `@nonassertable` on the line of the definition it marks.                                   |
| `lint/nonassertable-superseded`        | `parser`                                                                                     | A `@nonassertable` that a later one supersedes.                                            |
| `lint/not-reach-changed`               | `parser`                                                                                     | A NOT whose connective on a deeper line is now outside it. One release only.               |
| `lint/opened-field-shadows-definition` | `check`                                                                                      | An opened field won a read over a definition of the same name.                             |
| `lint/percent-reach-changed`           | `check`                                                                                      | A % after a call's last input, which divided the whole call until now. One release only.   |
| `lint/renamed-builtin`                 | `check`                                                                                      | `IS INTEGER` or `WAIT UNTIL`, now spelled ISINTEGER and WAITUNTIL.                         |
| `lint/renamed-lifecycle-noun`          | `check`                                                                                      | THE INSTANT, now spelled THE TIME OF THE ACTION. Read for one more prerelease.             |
| `lint/same-rule-on-both-sides`         | `check`                                                                                      | The same rule twice in one RAND chain, and it makes a record.                              |
| `lint/sibling-ledger-read`             | `check`                                                                                      | An ROR run one side after the other can make a cell read depend on written order.          |
| `lint/suspicious-binder-pattern`       | `check`                                                                                      | A CONSIDER branch binds a new name close to a value in scope. Severity Information.        |
| `lint/suspicious-clause-pattern`       | `check`                                                                                      | A clause pattern is a new name close to a value of its input's type. Severity Information. |
| `lint/time-on-an-ending-line`          | A time on an UNTIL line says when the act can be used, and not when the part ends.           |
| `lint/ends-because-noted`              | `check`                                                                                      | What an `@ends-because` did, with its reason. Severity Information.                        |
| `lint/ends-because-not-attached`       | `parser`                                                                                     | `@ends-because` attached to nothing.                                                       |
| `lint/ends-because-off-cycle`          | `check`                                                                                      | An `@ends-because` above a rule L4 finds no way back to itself from.                       |
| `lint/ends-because-same-line`          | `parser`                                                                                     | `@ends-because` on the line of the definition it marks.                                    |
| `lint/ends-because-superseded`         | `parser`                                                                                     | An `@ends-because` that a later one supersedes.                                            |
| `lint/exit-by-ror`                     | A contract that somebody can leave by an ROR forgets an earlier breach.                      |
| `lint/not-shown-to-end`                | `check`                                                                                      | A rule whose HENCE or LEST leads back to it, not shown to come to an end.                  |
| `lint/starts-again-with-no-time`       | `check`                                                                                      | A rule that starts itself again with no time passing.                                      |
| `lint/starts-copies-at-once`           | `check`                                                                                      | A rule that starts two or more copies of itself at once.                                   |
| `lint/starts-again-beside-open-sides`  | `check`                                                                                      | A rule that starts itself again inside a RAND or ROR, beside a side that records.          |
| `lint/lest-without-deadline`           | `check`                                                                                      | A LEST on a MUST, DO or MAY with no deadline, which nothing can reach.                     |

- `lint/lest-without-deadline`: Scope ruled HOURGLASS, Meng 2026-11-25: MUST, DO and MAY with neither WITHIN nor BEFORE; not MUST NOT; not an EVERY with no join line.

## eval/

Severity Information for `eval/result` and `eval/assertion-passed`, Warning for `eval/refused`, Error for the rest. An `#ASSERT` that raises has the code of what it raised, not `eval/assertion-failed`.

| Code                             | Meaning                                                                                                                                  |
| -------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------- |
| `eval/assertion-failed`          | An `#ASSERT` evaluated to FALSE.                                                                                                         |
| `eval/assertion-passed`          | An `#ASSERT` evaluated to TRUE.                                                                                                          |
| `eval/division-by-zero`          | A division by zero.                                                                                                                      |
| `eval/infinite-loop`             | A value defined in terms of itself.                                                                                                      |
| `eval/internal-error`            | A bug in the evaluator.                                                                                                                  |
| `eval/non-exhaustive-patterns`   | No branch or clause matched a value at run time.                                                                                         |
| `eval/not-an-integer`            | An operation that needs integers got something else.                                                                                     |
| `eval/not-evaluated`             | Not evaluated: an earlier directive went over a time or memory limit, which stops the run.                                               |
| `eval/over-memory-limit`         | A directive allocated more than `--max-eval-memory-mb`; the run stops.                                                                   |
| `eval/over-time-limit`           | A directive ran longer than `--eval-timeout`; the run stops.                                                                             |
| `eval/refused`                   | A rule reached a REFUSE: it declined to answer.                                                                                          |
| `eval/result`                    | The result of a directive.                                                                                                               |
| `eval/stack-overflow`            | Evaluation went too deep.                                                                                                                |
| `eval/stuck`                     | Evaluation needs the value of an ASSUME'd term.                                                                                          |
| `eval/too-many-joined-failures`  | A RAND, ROR or EVERY would join more failures into one breach than `--max-open`.                                                         |
| `eval/too-many-open-obligations` | More obligations open at once than `--max-open`.                                                                                         |
| `eval/too-many-steps`            | More function applications and contract hand-offs than `--max-steps`.                                                                    |
| `eval/too-many-steps-to-show`    | Never shown as a directive's code: a ledger row whose value took more steps to show than its own budget prints that in its value column. |
| `eval/unsupported-equality`      | Equality on values that do not support it.                                                                                               |
| `eval/user-error`                | A user-facing evaluation error, such as a missing TIMEZONE.                                                                              |
| `eval/value-too-deep`            | An #ASSERT REFUSED value too deep to read: undecided.                                                                                    |

## import/

Errors, except `import/case-variant-skipped` and `import/folder-ignored`, which are warnings.

| Code                          | Meaning                                                                                                                                        |
| ----------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------- |
| `import/case-variant-skipped` | An `IMPORT` used another module, passing over a file whose name differs from it only in capitals or case folding.                              |
| `import/cycle`                | Files import each other in a ring.                                                                                                             |
| `import/folder-ignored`       | An `IMPORT` has a folder in front of the module name; the folder is ignored and the module is looked for by its name alone.                    |
| `import/module-has-errors`    | An imported module has errors, or could not be checked.                                                                                        |
| `import/module-not-found`     | No module has this name, spelled with these capitals.                                                                                          |
| `import/self-import`          | A file imports itself.                                                                                                                         |
| `import/self-dependency`      | Walking the files that depend on this one came back to it. A file that imports itself does that, and so does an `IMPORT` that finds no module. |

## file/

| Code              | Meaning                                     |
| ----------------- | ------------------------------------------- |
| `file/io-error`   | Reading a file failed.                      |
| `file/not-found`  | The file does not exist.                    |
| `file/unreadable` | The contents of the file are not available. |

## internal/

Bugs in the server, to report, not to fix in the document.

| Code                         | Meaning                                   |
| ---------------------------- | ----------------------------------------- |
| `internal/exactprint-failed` | The file could not be printed back.       |
| `internal/rule-exception`    | A compile step stopped with an exception. |
