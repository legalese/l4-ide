# The Pydantic route, and the JSON Schema repair it needs (slice 1)

**Status:** proposed, not landed; written 2026-12-01, revised 2026-12-02 (version 2: an independent red team's findings, then Meng's rulings on M1, M2 and M3; §10 records every change).
**Build status, 2026-12-02:** A1 and A2, which this file's §3.0 calls PR1, are built and merged into `unstable`: pull request legalese/l4-ide#910, merge commit `ff8a24b01`, 2026-12-02 07:44 UTC.
A1 is the generator change with its unit tests, goldens and notes; A2 is the 19 re-blessed canon goldens, which `legalese/commons` holds on `main` (commit `e98a80e7e`, a cherry-pick of `2ae4fee7d`), and `etc/canon-pin.json` names a commons `main` commit (`5c5fb2f5a`) as of the pin catch-up (`CANON-REGRESSION-CORPUS-SPEC.md` §4.4).
Nothing else in this file is built (PR2 to PR6 and their slices).
**After the sync of `main` into `unstable`, 2026-12-04:** #779 reached `unstable` with that sync, and three things below are no longer as written.
D4 is superseded there: `jl4-schema` writes a type with parameters as a definition named with what it is given (`Box OF NUMBER`, `Optional OF NUMBER`), as `main` does, and `ok/tests/schema-own-optional.schema.golden` is that definition, not a refusal (decided by Claude 2026-12-04, pending Meng's review).
What M1 asks of the readers came with #779 rather than as PR3: `JSONDECODE`, and so `l4 batch`, read a constructor that carries data as `{"Comprehensive": {"level": 3}}` (`jsonValueToTagged`, `jl4-core/src/L4/EvaluateLazy/Machine.hs`), and the service reads the same form (measured on the merge branch with a `Shape` whose `Circle` carries a `radius`); whether that is the design PR3 was to have is not checked here.
Re-run on the merge branch, with a `Shape` whose `Circle` carries a `radius`, §1.3's disagreement is gone for the readers measured: `l4 batch` and the service's direct path read the tagged form both schemas publish, and refuse the bare name `"Circle"`, which the direct path used to build with no field; the wrapper path was not re-run.
§1.8's failures are gone for the cases re-run: `l4 batch` answers `Box OF NUMBER`, `PAIR OF NUMBER, STRING` and `SET OF NUMBER` inputs written as `jl4-schema` publishes them, and refuses a field of the wrong type naming it (`Expected JSON number for field 'b.contents'`); `Optional` and `Dictionary` were not re-run.
Where a section below says "read, not run" or "not run" (§8.1), §8.1 says which of those A1 has since settled.
It becomes true when pull requests PR1, PR2, PR6 and PR4 of §3.0 are merged into `unstable`; the route is complete for choice types whose alternatives carry data only when PR3, a decoder feature with its own spec, also lands, and for agents only when PR5, the service fix, lands.
Every behaviour quoted here was measured on 2026-12-01 or 2026-12-02, unless the line says "read, not run" or names the red team as the one who measured it.
The probe files are kept in the designer's evidence bundle (§8.3); B1 copies its starting rows from there, and nothing else in the build reads it.

**Related:** `specs/as-built/eval-robustness.md` (lines 21-22, 41, 53 and 108-110 describe behaviour this spec changes), `specs/done/JSON-SCHEMA-CLI-SPEC.md` (the `jl4-schema` command, exit codes at 36-40), `specs/todo/CLI-SURFACE-SPEC.md` (rulings C1-C5, which place the new subcommand), `specs/todo/TYPICALLY-ONE-BEHAVIOUR-SPEC.md` (ruling L7, lines 336-346, which PR3 revisits), `doc/reference/types/TYPICALLY.md` lines 318-329 and `doc/reference/types/DECLARE.md` lines 210-214 (what each reader does today), `etc/canon-pin.json` and `etc/sync-canon.mjs` (slice A2).

**Rulings this spec carries** (source: AskUserQuestion, typed in this session, 2026-12-02 (the lead's session, relayed to the designer)):

- **M1, option (b):** teach the decoder and the service to read an alternative that carries data in the tagged form; the schema keeps its tagged `oneOf`. That is a feature with its own design, PR3 (§3.0), not designed here.
- **M2, option (c):** an `l4` subcommand that calls the same generator; slice E1 designs it.
- **M3, option (b):** file the service's findings now, and fix them in a separate pull request, PR5, with a service-side row differential.

---

## 0. What this is, and what it is not

Meng commissioned a Pydantic exporter on 2026-12-01 as a companion to an agent-guardrail stack in which Pydantic answers "is the data well formed".
A SHACL exporter was considered alongside it and is not being built; this spec does not revisit that.
The ask is small: a reader with an L4 rule should be able to get Python models that accept the same JSON the rule accepts, and should be told plainly where they do not.

The route is the off-the-shelf one: L4 writes JSON Schema for an exported rule's inputs (today with `jl4-schema`; after E1 with `l4 export json-schema`), and `datamodel-code-generator` turns that into Pydantic version 2 models.
No native `l4 export pydantic` is written in slice 1 (§6).
The route works only if the JSON Schema is true of the rule, and today it is not, in five ways, each measured (§1):

1. a type declared in an imported module, or named with a `§` qualifier or an `AKA` alias, gets a `$ref` to a definition the schema does not contain;
2. a type with no JSON input form at all (an opaque or `ASSUME`d type) is published as if it had one;
3. a choice type with an alternative that carries data is published as tagged objects that no reader accepts;
4. a `TIME` is published as `format: "time"`, which means a time with a zone offset, and the decoder refuses exactly that;
5. nothing checks permanently that the schema and L4's decoder agree.

Slice 1 repairs 1, 2, 4 and 5 in the schema, adds the subcommand, and documents the route and its limits.
Item 3 is repaired from the other side, by Meng's ruling on M1: the readers learn the tagged form (PR3), and the schema keeps it.
Until PR3 lands, the disagreement is named in the differential and stated on the doc page.

**What slice 1 does not reach.**
An agent that calls a deployed rule through the decision service gets the service's own schema: the MCP tools' `inputSchema` (`jl4-service/src/McpServer.hs:291`, `mcpToolSchema` at `:315`) and `openapi.json` (`jl4-service/src/Application.hs:360`) are both built by `L4.FunctionSchema`, a second generator that slice 1 does not change (D10).
The only consumers of `L4.JsonSchema` are `jl4-schema`, the golden harness and one unit test (measured with grep for its import), and `jl4-schema` ships in no release (§1.9).
So slice 1 makes true the schema that, today, nobody receives, and leaves the defects of §7 in the one agents use until PR5.
Until PR5 lands, the doc page says near its top to generate models from `l4 export json-schema` and not from `openapi.json` or the MCP tool schemas.

Meng's stated reason for L4's thin data model (records, choice types, computed fields and `TYPICALLY` defaults as the load-bearing idioms) sets the scope: those four idioms are covered and nothing else is added.

## 1. Measurements this spec stands on

### 1.1 Instruments

| instrument                                           | version and source                                                                                                                                                                                                                          |
| ---------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `l4`, `jl4-schema`, `jl4-service`                    | built 2026-12-01 06:08 +08 in the reference checkout's `dist-newstyle`, from `20c959716`; its Haskell, cabal files and libraries equal the worktree base `cc6019c99`'s (`git diff --stat` on those paths is empty); run in place, read-only |
| the decoder                                          | `l4 batch -c` (the `Machine` JSON decoder); the service's wrapper path shares it                                                                                                                                                            |
| the service                                          | the binary above on `127.0.0.1`, store in the scratchpad, `JL4_LIBRARY_PATH` unset; `/deployments/<id>/functions/<f>` and `.../evaluation`                                                                                                  |
| Python                                               | 3.13.10, throwaway venvs, deleted after the runs                                                                                                                                                                                            |
| `pydantic`, `datamodel-code-generator`, `jsonschema` | 2.14.4, 0.106.0, 4.26.0 (with `rfc3339-validator` for format checks)                                                                                                                                                                        |
| ajv                                                  | 8.20.0 with `ajv-formats` 2.1.1 (nested in the reference checkout's `node_modules`, read-only) and with `ajv-formats` 3.0.1 (installed in the scratchpad from the red team's lockfile)                                                      |

### 1.2 The dangling `$ref`

- **Measured:** `jl4-schema` on a module whose input type is declared in an imported module writes `"$ref": "#/$defs/Vehicle"` and no `$defs`, exit 0.
- **Measured:** an input written `` `Alpha`.Vehicle `` gets `"$ref": "#/$defs/Alpha.Vehicle"` with no such definition, exit 0; the red team measured the same for an `AKA` alias (`#/$defs/al.Vehicle`).
- **Measured:** a prelude `PAIR OF NUMBER, STRING` input gets `#/$defs/PAIR` (no entry), and a module's own `DECLARE Box a` used as `Box OF NUMBER` gets a `Box` definition whose field is `#/$defs/a` (no entry), exit 0; the red team measured `EITHER` dangling the same way.
- **Measured:** `ASSUME Widget IS A TYPE` used as an input type gives `#/$defs/Widget` with no entry, exit 0.
- **Measured:** of the 50 `*.schema.golden` files that hold JSON (of 713 in all), 21 contain a `$ref` with no definition.
  Twenty are imported types: eight under `canon/contracts/payments/sg-miles-card`, ten under `canon/sg/penal-code-1871`, one under `canon/il/ofek-hadash-2008`, and `ok/closing-the-loop/fristberechnung`.
  One is a type parameter: `ok/schema-own-optional` (`#/$defs/a`).
  So 19 of the 21 are in the vendored canon mirror (slice A2).
- **Read, not run:** the cause is a context keyed by the bare name as written, built from the entry module alone.
  `jl4/app/Schema.hs:101-116` (`buildContext`) and `jl4/tests/Main.hs:729-744` (`buildSchemaContext`, the golden harness) each build it; the unit tests (`jl4-core/test/SchemaBuiltinNameSpec.hs:143-163`) call `declaresFromModule` (`jl4-core/src/L4/TypeSynonym.hs:19-32`) instead, which `FunctionSchema` and the service also use and which A1 leaves untouched.
  `typeToJsonSchema'` looks the type up by `resolvedToText`, which is the name as written, qualifier included (`jl4-core/src/L4/JsonSchema.hs:208, 225-236, 358-360`).
  A unit test pins the defect on purpose: `SchemaBuiltinNameSpec.hs:240-245`, "an imported type is a reference, never a primitive", with a comment calling the dangling reference a known limit.
- **Measured (generator):** given a schema with a dangling `$ref`, `datamodel-codegen` with default flags exits 0 and writes `class Vehicle(RootModel[Any])`, which accepts any value, and prints a `DanglingRefWarning` on stderr (the warning measured by the red team); with `--strict-refs` it exits 2 and names the reference.

### 1.3 Choice types whose alternatives carry data

For `DECLARE Cover IS ONE OF Basic, Comprehensive HAS level IS A NUMBER`:

| reader                                | `"Basic"`                                                                | `"Comprehensive"`                                                                                | `{"tag": "Basic"}` | `{"tag": "Comprehensive", "level": 3}` |
| ------------------------------------- | ------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------ | ------------------ | -------------------------------------- |
| `jl4-schema`'s schema                 | refuses                                                                  | refuses                                                                                          | accepts            | accepts                                |
| `l4 batch` (measured)                 | accepts                                                                  | refuses: "Comprehensive has fields, and a constructor with fields cannot be given as JSON input" | refuses            | refuses                                |
| service, wrapper path (measured)      | accepts                                                                  | refuses, with the same message                                                                   | not sent           | refuses                                |
| service, direct path (measured)       | accepts                                                                  | accepts, and builds a `Comprehensive` with no `level`                                            | refuses            | refuses                                |
| service's published schema (measured) | `"enum": ["Basic", "Comprehensive"]`, so it advertises `"Comprehensive"` |                                                                                                  |                    |                                        |

- The service's published schema above was read from its function listing; the red team read the same `enum` from `openapi.json`, which is what an agent or `datamodel-codegen` would read.
- The direct path's `Comprehensive` with no field then fails later, with a message about something else: "reached a CONSIDER that has no branch for it" in one rule and "Trying to check equality on types that do not support it" in another (both measured).
  `doc/reference/types/TYPICALLY.md:326` already documents this and adds that a `CONSIDER` with an `OTHERWISE` takes the `OTHERWISE`, which is a wrong answer with status success (read, not run).
- The wrapper path was reached by sending `{}` in a second input, which `requiresWrapperEvaluation` routes there (`jl4-service/src/Backend/Jl4.hs:782-790`).
- So no reader accepts the tagged form `jl4-schema` publishes.
  The decoder's refusal is the documented behaviour: `doc/reference/types/TYPICALLY.md:323-325`, and condition 3 of ruling L7, `specs/todo/TYPICALLY-ONE-BEHAVIOUR-SPEC.md:343`.
- Ruling L7's condition 2 (`TYPICALLY-ONE-BEHAVIOUR-SPEC.md:342`) is "The schema stops listing a defaulted payload field as required (`JsonSchema`, `enumWithPayloads`)": it was built on the tagged form, which M1's ruling keeps (D6).
- **Measured:** three schema goldens hold a `oneOf`: `ok/export-schema-shapes`, `ok/typically-payload-field` and `ok/schema-own-optional`.
  In the first two, every alternative of the choice type carries data, and the type is a required input, so under the decoder's rule no JSON input reaches either rule at all.

### 1.4 `TIME`, `DATE` and `DATETIME`

- **Read, not run:** the decoder reads a `TIME` as `HH:MM:SS`, `HH:MM:SS` with a fraction, or `HH:MM`, after stripping spaces, with no zone (`parseTimeText`, `jl4-core/src/L4/EvaluateLazy/Machine.hs:9577-9585`).
- **Measured:** `l4 batch` accepts `"10:30:00"` and refuses `"10:30:00Z"`; Draft 2020-12 `format: "time"` with format checking on refuses `"10:30:00"` and accepts `"10:30:00Z"` in Python `jsonschema`, because the format is RFC 3339's full-time, which requires an offset.
  The two are inverted.
- **Measured:** validators disagree with each other on `format: "time"`.
  `ajv-formats` 3.0.1 (`mode: "full"`) refuses `"10:30:00"`, `"10:30"`, `"10:30:00.5"` and `"23:59:60"` and accepts `"10:30:00Z"`; `ajv-formats` 2.1.1 accepts `"10:30:00"`, `"10:30:00.5"` and `"23:59:60"`.
  Only `ok/export-schema-shapes` has a `TIME` input among the schema goldens (measured with grep).
- **Read, not run:** the decoder reads a `DATE` in five spellings, `2026-01-31`, `2026/01/31`, `31-Jan-2026`, `31/01/2026` and `Jan 31, 2026`, in any letter case and with spaces stripped (`toDateFormats` and `parseDateText`, `Machine.hs:9405-9435`).
  `format: "date"` accepts only the first (measured in Python `jsonschema` and both `ajv-formats` versions).
  So the schema is narrower than the decoder on `DATE`, and slice 1 keeps it narrower (D8).
- **Measured:** `l4 batch` refuses `2026-02-31`, `2026-1-31` and `2026-01-31T00:00:00Z` as a `DATE`; `format: "date"` with checking on refuses the same three.
- **Read, not run, with the red team's measurements:** a `DATETIME` needs `Z`, a numeric offset, or the word `UTC` or `GMT` written directly after the time, and may use a space for the `T` (`parseDatetimeText`, `Machine.hs:9592-9613`; card Z1b removed it, and a DATETIME is read by `readDatetimeText`).
  The red team measured `T10:30:00UTC` and `T10:30:00GMT` accepted and `T10:30:00 UTC` (with a space) refused (`Machine.hs:9599-9603`), and `T10:30Z` (no seconds) refused.
  Since legalese/l4-ide#860, on `unstable`, the text `2026-01-31 10:30:00 UTC` (a space for the `T`, and a space before `UTC`, the text `jl4-service` answered with until legalese/l4-ide#864) is read as well; `T10:30:00 UTC` was still refused then, and since card Z1b (option B, 2026-12-04) is read too (`jl4/examples/ok/datetime-text-zones.l4`).
  Since then: #860 reached `unstable` on 2026-12-04, and the sync of `main` into `unstable` brought #779's `JSONDECODE` readers, with which `l4 batch` reads a case.
  On the sync's branch on 2026-12-05, `l4 batch` read `2026-1-31` as a `DATE` and refused `2026-01-31T00:00:00Z` and `2026-02-31`, with `Could not parse date string '...'. Expected format: YYYY-MM-DD`; #779's reader reads `2026-01-31T00:00:00Z` as a `DATE` on `main`.
  It read a `DATETIME` as `TODATETIME` does, refusing one with no zone and `2026-01-31T10:30:00 UTC`, which #779's reader reads on `main`; since card Z1b (option B, 2026-12-04) both are read, one with no zone as a clock reading in the document's timezone (`jl4/examples/ok/datetime-text-zones.l4`).
  The rows above are as they were measured before that.
- **Measured:** on `DATETIME`, `ajv-formats` 3.0.1 accepts `+0800` and a space for the `T`, refuses no zone and refuses the `GMT` suffix; Python `jsonschema` refuses `+0800` and the space (its rows re-measured from the red team's table: the `ajv` columns by me, the `jsonschema` column not re-run).
- **Measured (generator):** `format: "date-time"` becomes `AwareDatetime` under the D16 flags of version 1, which accepts the JSON number `1700000000` and `"2026-01-31T10:30Z"`; adding `datetime` to `--strict-types` gives `Annotated[AwareDatetime, Strict()]`, which refuses the number and still accepts `"2026-01-31T10:30Z"`, `+0800` and a space for the `T`.
  Both refuse no zone and the `GMT` suffix.

### 1.5 The row differential, re-run

The review's 38 rows plus its five unknown-field rows (43 in all), against a copy of its module whose export decodes the vehicle and returns `TRUE`, so that every refusal is a decode refusal.
For that module's types (records, choice types, scalars, `MAYBE`, `LIST`; no parameterised type), decoding is forced even when the rule does not read the input (measured: a rule that ignores its input still refuses a string for a `NUMBER` field).
It is not forced for a parameterised type: the red team measured a `PAIR` input under `MEANS TRUE` accepting `{"fst": "x"}`.
`l4 batch -c` exits 1 when any row is refused, so the row count is what shows that every row ran (43 lines out, measured).
The red team did not re-run this table, because the evidence bundle was withheld from it on purpose.

| checker                                                                                            | disagrees with `l4 batch` on |
| -------------------------------------------------------------------------------------------------- | ---------------------------- |
| Draft 2020-12 (`jsonschema`), `jl4-schema` as emitted, formats checked                             | 20 of 43                     |
| the same, the schema with `Cover` hand-patched to `enum ["ThirdParty"]`, formats not checked       | 6 (three dates, three guard) |
| the same, formats checked                                                                          | 3 (the unknown-field guard)  |
| ajv 8.20.0, `ajv-formats` 2.1.1, as emitted                                                        | 20, the same rows            |
| ajv, the patched schema                                                                            | 3, the same rows             |
| Pydantic, generated from the schema as emitted, default flags                                      | 20                           |
| Pydantic, generated from the patched schema, default flags                                         | 9                            |
| Pydantic, patched schema, `--strict-types str bool int float date --strict-nullable --strict-refs` | 3 (the unknown-field guard)  |
| the same plus `--extra-fields forbid`                                                              | 5 (the other way round)      |

ajv's default strict mode refuses to compile the patched schema: `strict mode: unknown keyword: "x-l4-constructors-with-fields"` (measured), so B2 declares every `x-l4-` keyword the schema uses with `addKeyword` (after M1's ruling, only `x-l4-opaque`).
The patched schema is a hand edit standing in for what version 2's withdrawn A3 would have emitted; the numbers in the doc page must come from the oracle (slice C1) run on the repaired binary, not from this table.
Under M1's ruling slice 1 does not patch `Cover`: on the schema as emitted, the three `cover` rows (`01`-`03`) disagree as well until PR3, which is why B1 moves them to `payload.l4`; the rows of the patched schema with the D16 flags are what `vehicle.l4` keeps (measured above).
Pydantic with the D16 flags on the schema as emitted, with its tagged `Cover`, was not measured (§8.1).
The three rows left over are the unknown-field guard: L4 refuses a field name that matches nothing when something left out beside it took its `TYPICALLY` default (`L4.Presumption.unrecognisedMessage`, `jl4-core/src/L4/Presumption.hs:115-134`).
No JSON Schema and no generated model states that rule; `--extra-fields forbid` refuses every unknown name, which L4 does not.

A status-only differential cannot see a value that is accepted and then misread (red team, R10).
The red team measured an export that returns `JSONENCODE v` echoing the decoded value normalised: `31/01/2026` comes back as `2026-01-31`, `1.00000000000000000001` as `1.0`, an omitted `MAYBE` as `null`, a 23-digit integer exactly; I measured `"10:30"` coming back as `"10:30:00"`.
B1 uses that echo.

### 1.6 What a Python program sees, which is where the silent failures are

The 21 rows the strict model accepted (generated from the patched schema of §1.5, which the three `cover` rows do not affect) were sent to L4 twice through the review's original rule (which echoes the numbers it read): once as the original text, once as `model_dump_json(by_alias=True)` of the validated model (measured):

- the 23-digit integer came back as `12345678901234568000000`, and the rule's total changed with it: a different answer, status success;
- the row that left `seats` out lost `"presumed": ["v.seats"]`, because the model filled the default and sent it as if supplied;
- the three guard rows, which L4 refuses as sent, were accepted after the round trip, because the model dropped the unknown name and filled the default: `seets: 4` became `seats` 5, status success.

Also measured:

- with the strict model, validating a Python `dict` (`model_validate`) instead of the JSON text (`model_validate_json`) refuses every valid row, because a strict `date` wants a `datetime.date` object; this one is loud;
- whole numbers of any size are exact through both `l4 batch` and the service (a 23-digit integer echoed unchanged), but a number with a fraction is read through a 64-bit float by both: `1.00000000000000000001` came back as `1`, and `123456789012345678.5` as `123456789012345680`;
- a generated model reads `NUMBER` as `float`, so it loses whole numbers above 2^53 that L4 keeps; `--type-mappings number=decimal` changed nothing, and only a non-standard `"format": "decimal"` on the schema produced `Decimal`.

### 1.7 The service's own schema path, which shares part of the cause

Not changed in slice 1 (D10, M3), but measured, because the brief asked whether `FunctionSchema.hs` shares the cause:

- an imported type is published correctly (the service reads every module: `collectAllDeclares`, `jl4-service/src/Compiler.hs:654-656`);
- an input written `` `Alpha`.Vehicle `` is published as `{"type": "object"}` with no fields, because `typeNameToParameter` looks the name up by the text as written (`jl4-core/src/L4/FunctionSchema.hs:167-174`);
- two imported modules that each declare `Vehicle`, each used bare inside its own module: both inputs are published with the first module's fields, and a correct request for the second is refused with "FnObject but expected type is not a known record";
- `Box OF NUMBER` is published with `content: {"type": "object"}` (smucclaw/l4-ide#1127), and the direct path accepts `"seven"` for that `NUMBER` field and returns `"seven"` as the rule's `NUMBER` answer, status success.
  Corrected 2026-12-02 (measured 2026-12-01 and filed as a comment on smucclaw/l4-ide#1007: https://github.com/smucclaw/l4-ide/issues/1007#issuecomment-7324356416; not re-run here): the second half is not specific to type parameters.
  A plain `NUMBER` input and a plain `NUMBER` record field do the same, and a plain `NUMBER` input also accepts `true`; that is the open smucclaw/l4-ide#1007, not part of F4 (§7).
- a `TIME` is published with `format: "time"` (read, not run: `FunctionSchema.hs:186`).

### 1.8 Parameterised types: no reader handles them

- **Measured, cause not investigated:** `JSONDECODE` into `Box OF NUMBER`, a record with a type parameter, gives `RIGHT OF NOTHING` for a valid object and for one with `"seven"` in the `NUMBER` field.
  `l4 batch` on an export whose input is `Box OF NUMBER`, or prelude `PAIR OF NUMBER, STRING`, stops on the valid row with "The value NOTHING reached a CONSIDER that has no branch for it".
- **Measured, cause not investigated:** a choice type with a parameter fares no better.
  For the corpus file `ok/schema-own-optional.l4` (`DECLARE Optional a IS ONE OF Absent, Present HAS value IS A a`, used as `Optional NUMBER`), `JSONDECODE` reads `"Absent"` as the text `"Absent"`, reads `"Present"`, an alternative with a field, as the text `"Present"` instead of refusing it, and reads `{"tag": "Present", "value": 3}` as `NOTHING`.
  `l4 batch` accepts `"Absent"`, `"Present"`, `{"tag": "Absent"}`, `42` and `{"tag": "Present", "value": 3}` for that field, status success each time.
- **Measured:** prelude `SET OF NUMBER` (`DECLARE SET OF a`, `jl4-core/libraries/prelude.l4:1255`) is misread the same way: `{"elements": [1, 2, 3]}`, `[1, 2, 3]` and `{"elements": ["a"]}` all fail with "reached a CONSIDER that has no branch for it".
  Prelude `Dictionary k v` (`prelude.l4:840`) is a record with parameters of the same kind; not run.
- A value of the wrong type reaches the rule in every case, so the failure is silent unless the rule happens to inspect it.
  That is why slice A1 refuses to describe any such input (D4).

### 1.9 Distribution and documentation

- **Measured:** the shelf's newest prerelease (`unstable-20261130-20c9597`, darwin arm64) ships `l4`, `jl4-lsp` and `libraries/` only.
- **Read, not run:** `.github/workflows/main-tag.yml` packages `exe:jl4-lsp` and `exe:l4` (lines 90-102, 174-188).
  It already builds `jl4-schema`: the `cabal test l4-cli-test` steps at lines 96 and 181 need it, because `jl4/jl4.cabal:200-201` lists `jl4:jl4-schema` under `l4-cli-test`'s `build-tool-depends`.
  So `jl4-schema` is built in every release and reaches no user who did not build it from source (§9, M2).
- **Measured (grep of `doc/`):** no page documents `jl4-schema`, which is already a gap under `CLAUDE.md` §6.
  Pages that mention JSON Schema: `doc/reference/types/DECLARE.md:210` (opaque types), `doc/reference/types/TYPICALLY.md:327`, `:484` and `:702` (the service's schema and defaults), and `doc/exports/catala.md:119` (Catala's own generator).

### 1.10 Computed fields and answers

- **Measured:** for a record with stored fields `item` and `qty` and a computed field `total` (`MEANS qty TIMES 2`), `jl4-schema`'s definition lists `item` and `qty` only, with no note that `total` exists.
- **Measured:** `l4 batch` on a rule that returns that record writes `{"Order": ["pen", 3]}`: the answer is positional, by constructor name, and the computed field is not in it.
  `jl4-schema` describes only inputs, so nothing tells a Python program the shape of the answer.
- **Measured:** a value sent for a computed field (`"total": 99` beside every stored field) is accepted with status success and ignored; the red team measured the rule then using `total` 6.
  Neither the schema nor a generated model refuses it (Pydantic ignores an unknown name by default).
- The reviewer's account of which of the four core idioms the schema layer loses silently today (records: the conditional unknown-field rule; choice types: those with fields; computed fields: omitted with no note; `TYPICALLY`: `presumed`, hard mode and the misspelling guard) agrees with these measurements and with §1.5 and §1.6; slice C2 states each one as a limit.

### 1.11 Types with no JSON input form, and how a generator reads "no value is valid"

- **Measured (by the lead and the red team):** `l4 batch -c` on an input of an `ASSUME Widget IS A TYPE` type, or of a bodiless `DECLARE Widget`, refuses `{}`, `{"x": 1}`, `"s"`, `1` and `null`: no JSON value is an input of that type.
  `jl4-schema` publishes the opaque spelling as `{"type": "object"}` (`JsonSchema.hs:256-262`), the service publishes both as `object` (`FunctionSchema.hs:236-242`), and `doc/reference/types/DECLARE.md:210-214` says so as though it were harmless.
- **Measured (red team):** a type variable (`GIVEN a IS A TYPE; x IS AN a`) gives `x: {"$ref": "#/$defs/a"}`; `l4 batch` cannot run that export at all.
- **Measured (generator, version 1 of this spec's rendering):** `{"not": {}}` and `false` become `RootModel[Any]`, which accepts anything, and `{"type": "string", "enum": []}` becomes `RootModel[str]`; each exits 0 (the empty `enum` prints a `UserWarning`, measured by the red team).
- **Measured (generator, version 2's rendering):** with the D16 flags, a schema in which "no value is valid" is collapsed where the type is used generates, with exit 0 and nothing on stderr:
  - a `MAYBE Badge` field rendered `{"type": "null", "x-l4-constructors-with-fields": [...]}` (a rendering of the first draft of version 2, withdrawn under M1's ruling; the measurement holds for `x-l4-opaque`, D5) becomes `badge: None = Field(None)`;
  - a `LIST OF Badge` field rendered `{"type": "array", "maxItems": 0, ...}` becomes `badges: list[Any] = Field(..., max_length=0)`;
  - the extension keywords are ignored by the generator, and `RootModel[Any]` does not appear.
- **Measured, three readers on the same rows** (`l4 batch` on a module with `Cover` mixed, `Badge` all-data, an opaque `Widget`; ajv 8.20.0 with `ajv-formats` 3.0.1 and the keywords declared; the generated model with `model_validate_json`):
  - all three agree on `null` and absence for `MAYBE Badge` and `MAYBE Widget` (accepted), on `"Gold"` and `{"tag": "Gold", "level": 1}` for `MAYBE Badge` (refused), on `[]` (accepted) and `["Gold"]`, a tagged element and `[{}]` (refused) for the lists, and on `"Comprehensive"` for the mixed `Cover` (refused);
  - one disagreement: `{}` for `MAYBE Widget` is accepted by `l4 batch`, which reads `{}` as "not known" and so as `NOTHING` (ruling T3, `Presumption.hs:33-35`), and refused by both others; that is the narrow, loud direction, and B2 lists it as an exception.
- **Measured (red team):** a never-valid required input is unreachable by JSON, so publishing anything for it is false; v2 refuses (D5).

### 1.12 A `TIME` pattern read by three regular-expression engines

- **Measured (red team):** the pattern `^\s*\d{2}:\d{2}\s*$` is read differently by Pydantic (Rust regex: accepts Arabic-Indic digits `"١٠:٣٠"`, refuses a leading U+FEFF), by JavaScript with the `u` flag as ajv uses it (refuses the digits, accepts U+FEFF), and by `l4 batch` (refuses both, and strips a no-break space).
- **Measured:** the candidate pattern `^[ ]*([01][0-9]|2[0-3]):[0-5][0-9](:([0-5][0-9]|60)(\.[0-9]*)?)?[ ]*$`, with no `\d`, `\s` or `\w`, gives the same answer in ajv (`ajv-formats` 3.0.1 loaded, strict mode) and in the generated model (`constr(pattern=..., strict=True)`) on 20 rows, and the same answer as `l4 batch` on 18 of them.
  All accept `10:30:00`, `10:30`, `10:30:00.5`, `10:30:00.` (a dot and no digits), a 13-digit fraction, `00:00`, `23:59:60`, a leading space and a trailing space; all refuse a leading U+FEFF, Arabic-Indic digits, `9:30`, `24:00`, `23:60`, `10:30:5`, `10:30:00,5`, `10:30:00Z` and `+10:30`.
  The two differences are a leading tab and a leading no-break space, which `l4 batch` accepts and the pattern refuses: the narrow, loud direction.
- **Measured (red team):** the generator writes a `TIME` with a `pattern` as `constr(pattern=..., strict=True)`, a Python `str`, where `format: "time"` gave `datetime.time`; code that reads `.hour` breaks (R11).

## 2. Decisions

Each is labelled RULED (with its source), ASSUMED, NOT RULED (a default chosen here, landed in a commit that can be reverted alone, or in the one pull request named in §3.0), or MENG'S (listed again in §9 and not decided here).

- **D1. Declarations come from the entry module and its whole import closure, keyed by `Unique`.** NOT RULED.
  The service already reads the closure; keying by `Unique` is what makes a `§`-qualified reference, an `AKA` alias and a same-named type from another module resolve to the declaration actually referred to.
  The red team checked that `tcdResolvedImports` is transitive and deduplicated (`jl4-core/src/L4/Import/Resolution.hs:221-266`) and that `Unique` derives `Ord` (`Syntax.hs:43-44`).
- **D2. A definition's key in `$defs` is the declared name, from the defining occurrence (`getOriginal`), and every `$ref` is built from the same key.** NOT RULED.
  In a `$ref`, the key is escaped as RFC 6901 requires (`~` as `~0`, `/` as `~1`) and then `%` as `%25` and `#` as `%23`, because a raw `%` stops ajv compiling and a raw `#` makes `datamodel-codegen --strict-refs` exit 2 (red team, `gen/pct3`; no such name is in the corpus); every other character is written raw.
  This leaves every schema golden without a dangling reference byte-identical: their keys are already the declared names.
  Keys with spaces, non-ASCII letters, apostrophes, commas and parentheses resolve raw in `jsonschema`, ajv 8.20 and `datamodel-codegen` (measured, and by the red team for ajv).
- **D3. Two different declarations with the same name, both reachable from one export's inputs: `jl4-schema` refuses, exit 3, naming the type and, for each declaration, the file name (not the path) and its `§` section path.** NOT RULED.
  Choosing a naming scheme that keeps them apart is the identity question, which is out of slice (§6); refusing is the honest default until it is answered.
  The section path is there because two same-named types in two sections of one file are read correctly by `l4 batch` (red team, `p1/samefile.l4`) and the file name alone would be the same twice.
  A path in the message would reach a golden and break CI forever (`CLAUDE.md` §3.1.1); `Unique.moduleUri` is an absolute URI, so the message takes only the text after its last `/`.
- **D4. An input that reaches a parameterised type applied to arguments is refused, exit 3, naming the input path and the type.** NOT RULED.
  "Parameterised" means either of:
  - a builtin type applied to arguments other than `LIST OF` and `MAYBE` (today `EITHER`, which is a builtin with no declaration: `eitherUnique`, `jl4-core/src/L4/TypeCheck/Environment.hs:987` and `:1112`);
  - a declared record, choice type or opaque type with parameters (a module's own `Box a` or `Optional a`, prelude `PAIR`, `SET` and `Dictionary`).
    No reader decodes these correctly (§1.7, §1.8), so publishing a schema for one would describe an input nothing reads.
    A synonym with parameters is still expanded, as today (`JsonSchema.hs:191-198`).
    This changes behaviour the repository pins today, and A1 lists each place: the `ok/schema-own-optional` golden and the opening comment of its `.l4` (lines 1-3), the `jl4-schema` half of the unit test at `SchemaBuiltinNameSpec.hs:258-273` (its `optionals` fixture, lines 63-76), and the as-built row at `specs/as-built/eval-robustness.md:53`.
    That unit test is the only regression test of `isMaybeOrOptionalType`'s name rule (`JsonSchema.hs:353-356`: a type that is merely named `Optional` or `maybe` is required, unlike `MAYBE`), so A1 keeps the rule tested with fixtures that take no parameter.
    When the decoder is fixed, this becomes an instantiation, keyed by the applied type.
- **D5. A type with no JSON input form is described as "no value is valid", collapsed where it is used; a name with no declaration that is neither `ASSUME`d nor opaque is refused.** NOT RULED.
  A type has no JSON input form when it is opaque (a bodiless `DECLARE`) or named by `ASSUME T IS A TYPE`.
  The first draft of version 2, following the red team's R3, also put a choice type whose every alternative carries data here; under Meng's ruling on M1 such a type will have an input form (the tagged object), so it is not collapsed (D6).
  Where a type with no input form is used:
  - `MAYBE T` is `{"type": "null", "x-l4-opaque": "<name>"}`;
  - `LIST OF T` is `{"type": "array", "maxItems": 0, "x-l4-opaque": "<name>"}`;
  - the rules compose, so `MAYBE (LIST OF T)` is an `anyOf` of the two forms and `LIST OF (MAYBE T)` is an array of nulls;
  - a record with a required field of such a type has no JSON form either, and is collapsed or refused by the same rules wherever it is used (so `MAYBE R` is `{"type": "null"}`);
  - an input of such a type, or a field of it with a `TYPICALLY` default, makes the generator refuse the whole export, exit 3, naming the input path and the type.
    A defaulted field is refused rather than published, because the only valid choice there is to leave it out, and every JSON Schema rendering of "absent only" that a generator can read was measured to become `Any` (§1.11); the record it sits in does have a JSON form (the field left out), so it is not collapsed.
    Such a type gets no `$defs` entry.
    The keyword's name, `x-l4-opaque`, is NOT RULED.
    Any other name with no declaration that is not a builtin, a type variable included, is refused, exit 3.
    Version 1 published opaque and `ASSUME`d types as `{"type": "object"}`; the decoder refuses every value of them (§1.11), so that was a schema that accepts what L4 refuses.
  - **Built in A1, 2026-12-02 (NOT RULED, what the code does):** a choice type with a payload field that has no JSON form is not collapsed: it is refused, exit 3, wherever it is reached, even under `MAYBE` (`GIVEN c IS A MAYBE Cover` names `c.part`), while a record that needs such a type collapses to `null` under `MAYBE`.
    A `MAYBE` of such a record carries `x-l4-opaque` with the record's declared name, where the example above shows a bare `{"type": "null"}`.
    A type is named by its declaration, not by the spelling of the use (`al.Widget` is `Widget`), in `x-l4-opaque` and in a refusal.
    Decided by Claude 2026-12-02, pending Meng's review.
- **D6. A choice type whose alternatives carry data keeps its tagged `oneOf`.** RULED (M1, option (b), source: AskUserQuestion, typed in this session, 2026-12-02 (the lead's session, relayed to the designer)).
  The schema does not change for such a type in slice 1: every alternative, with fields or without, is an object `{"tag": <name>, ...fields}`, as `enumToJsonSchema` and `enumWithPayloads` write it today (`JsonSchema.hs:292-345`); a choice type with no fields at all stays an `enum` of strings.
  What changes is the readers, in PR3, whose own spec decides the grammar (§3.0); if that spec chooses a form other than today's (for example bare names for the alternatives without fields), PR3 changes `enumWithPayloads` to match.
  Until PR3 lands, the schema and the decoder disagree on every value of such a type, the differential names that disagreement (`payload-alternatives-await-pr3`, B2), and the doc page states it as a loud limit.
  A parameterised choice type (`Optional a`) is still refused by D4: PR3 does not make those readable.
- **D7. A `TIME` is published as a string with a pattern that matches what the decoder reads, not as `format: "time"`.** NOT RULED.
  The pattern uses `[0-9]` and an explicit space class only, never `\d`, `\s`, `\w` or lookaround, because those mean different things in Rust's and JavaScript's engines (§1.12).
  The candidate of §1.12 is narrower than the decoder on a tab and a no-break space, which is the loud direction.
  It is a second statement of the decoder's grammar, so the differential, not the derivation, is what is trusted.
  Its cost is that the generated model reads a `TIME` as a `str`, not a `datetime.time` (§1.12); the doc page says so.
- **D8. `DATE` and `DATETIME` keep their formats.** NOT RULED.
  The schema is narrower than the decoder on `DATE` (four spellings it refuses and the decoder reads) and on the `UTC` and `GMT` suffixes of `DATETIME`; a narrower guardrail refuses loudly at the producer and never passes a row L4 then misreads.
  Each is a documented exception in the differential, not a defect.
- **D9. Standalone declarations that no exported input reaches stay out of the schema.** NOT RULED.
  Measured: on the review's `core.l4`, which declares `Shape` and `Order` and exports a rule whose input is an `Order` that does not reach `Shape`, `jl4-schema` writes `$defs` with `Order` only.
  `jl4-schema` describes one export's inputs; its title is the export's name and its root is the input object.
  A schema of a whole module's data model needs a different root and belongs to the native exporter (§6).
- **D10. The service's schema path and its direct path are not changed in slice 1; they are fixed in PR5.** RULED (M3, option (b), source: AskUserQuestion, typed in this session, 2026-12-02 (the lead's session, relayed to the designer)).
  §0 says why this matters more than it looks; §7 lists what PR5 fixes.
- **D11. The decoder of record for the differential is `l4 batch`.** NOT RULED.
  The service's wrapper path shares its decoder (measured on the payload rows); the direct path does not, and is part of M3.
- **D12. The differential lives in two halves: the decoder half in `l4-cli-test` (needs a build), the schema half in a Node script with ajv in its own directory (needs no build).** NOT RULED.
  There is no JSON Schema validator in the Haskell build plan (checked in `dist-newstyle/cache/plan.json`), and a hand-written one would be a second implementation of the thing under test.
  Python is avoided in CI, as the brief asked.
  ajv sits in its own `package.json` and lockfile because the root lockfile hoists ajv 6.15.0, which has no Draft 2020-12 support, and nests ajv 8.20.0 only under `ajv-formats` 2.1.1 (`package-lock.json:7009-7046`, checked by the red team); root workspaces are `ts-apps/*` and `ts-shared/*`, and `etc/bpmn-token-sim` is a precedent for a lockfile of its own.
- **D13. The differential checks formats, and it checks them as ajv reads them.** NOT RULED.
  A validator that treats `format` as an annotation passes three bad dates (§1.5).
  CI therefore pins the schema against the decoder as ajv 8.20.0 with `ajv-formats` 3.0.1 reads it; Pydantic reads formats differently (§1.4: `AwareDatetime` against `ajv-formats` on `DATETIME`), so agreement with Pydantic comes only from C1, which is run by hand (D15).
  The doc page says both, with C1's last run date.
- **D14. Readers get the schema from an `l4` subcommand that calls the same generator.** RULED (M2, option (c), source: AskUserQuestion, typed in this session, 2026-12-02 (the lead's session, relayed to the designer)).
  Its name, flags and the fate of `jl4-schema` are slice E1's (§3), and are NOT RULED beyond what `CLI-SURFACE-SPEC.md`'s rulings already decide.
- **D15. The doc page's oracle is a script run by hand, `etc/pydantic-check/`.** NOT RULED.
  It needs Python and two packages from PyPI; the part that must never regress silently (schema against decoder) is in CI through B.
  This is not quite the Camunda pattern it resembles: `etc/camunda-dmn-check/run.sh` runs in CI, in the `DMN Engine Checks` job (`.github/workflows/pr-checks.yml:1343`), with a Maven cache.
  A CI job for this oracle is out of slice (§6).
- **D16. The documented generator flags are `--strict-types str bool int float date datetime --strict-nullable --strict-refs`, with `--disable-timestamp --formatters builtin`.** NOT RULED; measured (§1.2, §1.4, §1.5, on the patched schema of §1.5; the flags do not touch `Cover`'s rendering, but the union they produce from the tagged form is not measured, §8.1).
  `date` in `--strict-types` closes the datetime-for-a-`DATE` row that the review's flag set left open (measured both ways).
  `datetime` closes the JSON-number-for-a-`DATETIME` hole (§1.4, measured both ways); it leaves `"2026-01-31T10:30Z"` accepted, which L4 refuses, loudly, when the original text is sent (D17).
  `time` is not added: under D7 a `TIME` is a pattern-checked `str`, so the flag has nothing to act on.
- **D17. The doc page tells the reader to pass the original JSON text to L4, not the model's dump.** NOT RULED; measured (§1.6).
- **D18. No code beyond slices A, B and E1 is needed for slice 1.** NOT RULED.
  PR3 (the decoder feature) and PR5 (the service) are code, but each is designed in its own spec.
- **D19. A1 is the first piece of the later data-model walker, not a detour from it, and it is honest about what the walker still has to change.** NOT RULED.
  A shared walker fixes the dangling reference only if it is fed the import closure and keyed by `Unique`; a walker that kept either of today's two causes (a map from the entry module alone, a lookup by the name as written, `jl4/app/Schema.hs:101-116` and `JsonSchema.hs:225-236`) would hand the defect to every emitter at once.
  A1 builds exactly that input, once, in `jl4-core`: `schemaContextFor` takes the entry module and its closure and keys every declaration by `Unique`.
  A1 also separates the walk into three steps, so the later walker can take over the first and keep the others:
  1. collect the declarations reachable from the export's inputs, as a `Map Unique (Declare Resolved)` (and the set of reachable `ASSUME`d types), refusing D4 and D5 cases on the way;
  2. compute the keys, `Map Unique Text`, over that whole reachable set at once, refusing a collision (D3);
  3. render, building every `$defs` key and every `$ref` from that map and nothing else.
     The key map is computed over the whole set because a key that must change only for colliding names cannot be computed from one declaration alone.
     Same-named types from two modules are never merged: D3 refuses them, so no golden records a merged definition that a later key scheme would have to un-merge; when the identity question is answered, step 2 changes for colliding names only, and every golden without a collision stays byte-identical.
     What A1 does not make easier, and the walker must still do:
  - the walker's trigger (§6) is agreement with the service, and the service still keys by the text as written (`Compiler.hs:654-656`, `FunctionSchema.hs:167-174`), so moving the service onto the walker changes the service's lookup, which A1 does not touch;
  - `SchemaContext` today mixes the walk's input (`ctxDeclares`) with its accumulator (`ctxCollectedDefs`, `JsonSchema.hs:53-57`); step 1's result replaces the accumulator, but the type stays `jl4-schema`'s, not a shared model;
  - the walker must also carry the declaring module and `§` path, stored against computed fields, the default as an expression, the reason a field may be absent, and the output encoding, none of which A1 records.
- **RULED, relied on:** the canon mirror is never edited or blessed in place (`CLAUDE.md` §3.1, ruled 2026-09-15 per `etc/canon-pin.json`); the retired vocabulary of `CLAUDE.md` §7; `{}` on a `MAYBE` is "not known" (ruling T3, `Presumption.hs:33-35`); every foreign notation is an `l4 export FORMAT`, named after the notation in lowercase, with its own flags and no aliases (`CLI-SURFACE-SPEC.md` C1, C2, C3, C4, C5, ruled 2026-09-24).
  The earlier ruling that the decoder refuses an alternative that carries data (`doc/reference/types/TYPICALLY.md:323-325`; L7 condition 3, `TYPICALLY-ONE-BEHAVIOUR-SPEC.md:343`) is superseded by M1's ruling when PR3 lands; until then it describes the code.
- **ASSUMED:** that no canon golden reaches a collision, a parameterised type, a type with no JSON form, a choice type with data or a `TIME` (a choice type with data no longer matters to the schema, D6, but the scan looked for it).
  Evidence: the red team's rough reachability scan (`reach.py`, a text scan of `DECLARE` blocks), which I re-ran over the 19 canon goldens with dangling references.
  It reports no choice type with data and no parameterised type (one hit, `` `Month position` ``, is a record whose `HAS` is on the next line), and four names declared in both `ofek-domain.l4` and `ofek-catala.l4`, which never share a closure: no `.l4` file in that directory imports `ofek-catala` (grep), and `ofek-pay.l4:3-4` imports `ofek-domain`.
  A grep of the three canon directories finds no `TIME` field, no `ASSUME ... IS A TYPE`, no bodiless `DECLARE`, and no field typed `PAIR`, `SET`, `EITHER` or `Dictionary`; the one `ok/` golden that gains definitions, `fristberechnung`, reaches `Die maßgebenden Orte` (`feiertage.l4:57-59`) and through it `Land` (`:39`), a choice type with no fields.
  The existing `jl4-schema` CLI tests (`jl4/tests-cli/Main.hs:5662-5683`) use a `NUMBER` input and expect exit 0, or exit 1 for an import ring, so A1 does not change them (read).
  A1's acceptance step is where this is checked for real; a golden that flips to a refusal is reported, not blessed.
  Checked 2026-12-02: no golden reached a collision, a parameterised type, a type with no JSON form or a choice type with data; the only goldens that changed are the 21 of A1 (§4).
- **ASSUMED (the implementation review's question 1, 2026-12-02):** a section `GIVEN t IS A TYPE` is elaborated to an `ASSUME` of a type, so a `MAYBE t` input is published as `{"type": "null", "x-l4-opaque": "t"}` and `jl4-schema` exits 0, under the declared name `t`.
  Measured with the built `jl4-schema` and pinned by a unit test (`a section GIVEN t IS A TYPE is a type with no JSON form`).
  Whether that is wanted, or such a section `GIVEN` should be refused like a rule's `GIVEN a IS A TYPE`, has not been ruled.
  Decided by Claude 2026-12-02, pending Meng's review: it is assumed, not ruled.

## 3. Implementation slices

### 3.0 Pull requests, order, and what each can merge without

| PR  | slices                                                                          | can start                                     | merges after                              | can merge without                                                    |
| --- | ------------------------------------------------------------------------------- | --------------------------------------------- | ----------------------------------------- | -------------------------------------------------------------------- |
| PR1 | A1, A2, their unit tests, the dated notes of A1, the `CLAUDE.md` correction     | now                                           | nothing                                   | all the others (its `CLAUDE.md` line needs M4; the rest does not)    |
| PR2 | A4, B1 and B2                                                                   | now, stacked on PR1's branch                  | PR1                                       | PR3-PR6                                                              |
| PR6 | E1 (`l4 export json-schema`; `jl4-schema` removed)                              | now, stacked on PR1's branch                  | PR1                                       | PR2-PR5 (whichever of PR2 and PR6 lands second repoints B1's helper) |
| PR4 | C1, C2                                                                          | after PR2 and PR6                             | PR1, PR2, PR6                             | PR3 (C2 states the payload limit as it stands), PR5                  |
| PR3 | the payload-alternatives decoder feature                                        | after its own spec, by a fresh designer       | its spec; PR2 (so its rows exist)         | PR4, PR5 (both touch the service's choice schema; see below)         |
| PR5 | the service's schema and direct path (§7), with a service-side row differential | after the findings are filed and its own spec | its spec; PR1 (it can reuse A1's context) | PR2-PR4, PR6                                                         |

PR6 is numbered last because it was added last (M2's ruling); it is not last in order.
E1 is its own pull request, not part of PR2, so that `jl4-schema`'s removal, a visible change, can be reverted alone.

**A1 and A2 are one change, in one pull request, reverted together.**
A1 alone turns `jl4-test` red on the 19 canon goldens, and reverting A2's pin bump alone turns it red again, so neither can be reverted alone.
A2 runs once, right after A1, provided the ASSUMED line of §2 holds; if A1's acceptance shows a canon golden reaching anything A4 would change, stop and report.
Under M1's ruling the canon goldens no longer wait on anything about payload alternatives: the schema keeps their form.
PR1 needs a branch pushed to `legalese/commons` (A2), which is the lead's call, and it edits `CLAUDE.md`, which is M4.
Both are done as of 2026-12-02: the commons branch is pushed, and the `CLAUDE.md` correction is in the pull request (M4, §9).

PR4 is wanted right behind PR2 and PR6, because `CLAUDE.md` §6 already owes a page for the schema generator.
Its limits for choice types with data are written for the code as it stands, and PR3 updates C1 and C2 when it lands; PR5 updates C2's section 2.

**What PR1 and PR2 do about payload alternatives while PR3 is designed.**
Nothing to the schema: the tagged `oneOf` stays as it is published today (D6).
`ok/export-schema-shapes` and `ok/typically-payload-field` therefore keep their `oneOf` goldens: A1 does not touch them (measured 2026-12-02: every `$ref` in each golden resolves in its own `$defs`, and a grep of the two `.l4` files finds no `IMPORT`, no `ASSUME`, no bodiless `DECLARE` and no parameterised type), and A4 changes only the `TIME` field of the first.
The differential puts the payload rows in a fixture of their own, `payload.l4`, whose disagreements all carry one exception id, `payload-alternatives-await-pr3` (B1, B2); B2's stale-exception check fails the moment PR3 makes a row agree, which forces PR3 to delete the exception rather than leave it standing.

**What PR3 must settle (to be designed in its own spec by a fresh designer; not designed here).**

- The JSON grammar of a choice type with at least one alternative that carries data: the key that names the alternative (`tag`, as the schema says today), whether an alternative without fields in such a type is a bare string, a tagged object or both, and that a choice type with no fields at all stays a bare string.
- A payload field that is itself named `tag`.
- Errors: the wording of `choiceExpectation` and `choiceNameMiss` (`jl4-core/src/L4/Presumption.hs:168-192`), which today say such an alternative "cannot be given as JSON input".
- `TYPICALLY` defaults on payload fields (ruling L7, condition 2: the schema already leaves a defaulted payload field out of `required`), `null` and `{}` on payload fields (T3), the unknown-field guard inside a payload object, and `--presumption hard`.
- What `JSONENCODE` writes for such a value, so that input and output agree: on `main` a constructor with fields is encoded as an object of its fields without the constructor's name, which the tagged decoder cannot read back. On `unstable`, card E1b's condition (2) (option (a), Meng, 2026-12-04) has it written tagged, `{"Injury": {"days off work": 3}}`, for a type that is not a record, and that reads back (`jl4/examples/ok/jsonencode-tagged-constructors.l4`).
- Every reader: `l4 batch` and `JSONDECODE` (`Machine.hs:6726-6734` and the choice decoding around it), `l4 batch --validate-only` (`jl4/app/L4/Cli/Batch.hs:797-815`), CSV input to `l4 batch` (`doc/tutorials/getting-started/l4-cli.md:558`), and the service's direct path (`jl4-service/src/Backend/Jl4.hs:676-681`, `:744`) and wrapper path.
- The service's published schema for such a type (`FunctionSchema.hs:228-232` lists every constructor name), which must change with it; PR3 and PR5 both touch it, so whichever lands second rebases on the first.
- How the decision service's own response objects, which already use a `tag` key (`"tag": "SimpleResponse"`, `doc/tutorials/legalese-cloud/openapi-spec.md:45`), sit beside input objects that use one.
- smucclaw/l4-ide#1012, cited at `Machine.hs:6731` as the reason such alternatives have no JSON spelling.

**Places that record the old ruling, and must change in PR3, not before** (`CLAUDE.md` §4: a decision is recorded in its owning document in the same pull request):

- `doc/reference/types/TYPICALLY.md:318-329` (what `l4 batch` and the service do with such an input);
- `specs/todo/TYPICALLY-ONE-BEHAVIOUR-SPEC.md` ruling L7, conditions 2 and 3 (lines 342-343), with a "what review changed" note citing M1's ruling;
- `doc/tutorials/getting-started/l4-cli.md:558-564` ("cannot be given as input: there is no way yet to write one in a case", and the quoted error);
- `doc/reference/builtins/http-json.md:65` (the encoding, if `JSONENCODE` changes);
- `jl4-core/src/L4/Presumption.hs:168-192` (the messages), `jl4-core/src/L4/EvaluateLazy/Machine.hs:6730-6731` (the comment), `jl4/app/L4/Cli/Batch.hs:797-815` and `jl4-service/src/Backend/Jl4.hs:744`;
- `jl4/tests-cli/Main.hs:4678-4684`, which pins "Circle has fields" and "one of: Square." for `l4 batch`;
- `specs/as-built/eval-robustness.md:123` (the service refuses the `tag` shape);
- the `payload-alternatives-await-pr3` exception and its rows in B1 and B2, and C1's and C2's statements of the limit.
  Found by grep of the tree for "cannot be given as JSON", "constructor with fields", "has fields", "FnObject but expected type is not a known record" and `"tag"` in `doc/`; nothing in `skills/` states the refusal.

**What survives of the red team's R3 under M1's ruling.**
The collapse of "no value is valid" where a type is used (`MAYBE` to `null`, `LIST OF` to an empty array, anything else refused) survives, for opaque and `ASSUME`d types (D5).
It is no longer applied to a choice type whose every alternative carries data: under M1 such a type has an input form, the tagged object, which the generator reads as a union (measured with the generator's default flags: `Cover1 | Cover2`, each with a `Literal` tag, `design/rows/m_fresh_default.py`; not measured with D16's flags, §8.1).
The `x-l4-constructors-with-fields` keyword is not introduced.
The C1 post-check for `RootModel[Any]` stays, as a backup against a generator falling back silently.

If M2's subcommand changes its name in review, E1 and C2 change with it; nothing else does.

### 3.1 Conventions

- In slices A, B and C, "`jl4-schema`" means the schema generator; after PR6 (E1) it is reached as `l4 export json-schema`, and the slice text applies unchanged.

Within a pull request, each slice is one commit or a short run of commits.
Run nothing in the reference checkout.
Build only in the worktree, one `cabal` at a time (`CLAUDE.md` §2.1), with `JL4_LIBRARY_PATH=$PWD/jl4-core/libraries` for goldens (`CLAUDE.md` §3.1).
The gate is `etc/verify-branch.sh <absolute worktree path>` (`CLAUDE.md` §3.0).

### A1. One context builder over the import closure, keyed by `Unique` (PR1)

Files:

- `jl4-core/src/L4/TypeSynonym.hs`: add `expandSynonymsWith :: (Resolved -> Maybe (Declare Resolved)) -> Type' Resolved -> Type' Resolved`, the body of `expandSynonyms` (lines 41-52) with the map lookup replaced by the function; keep the unique guard at line 48.
  Redefine `expandSynonyms declares` as `expandSynonymsWith` over the existing text lookup, and leave `declaresFromModule` (lines 19-32) as it is, so `FunctionSchema` and the service are unchanged (D10).
- `jl4-core/src/L4/JsonSchema.hs`:
  - `SchemaContext.ctxDeclares` (line 54) becomes `Map Unique (Declare Resolved)`, and the context gains the set of `ASSUME`d type uniques.
  - Add and export `schemaContextFor :: Module Resolved -> [Module Resolved] -> SchemaContext` (entry module, then its dependencies), collecting every `Declare` in every section of each, keyed by `getUnique` of its `AppForm` name, and every top-level `Assume` (`L4.Syntax`, `MkAssume` at line 223; `TopDecl`'s `Assume` arm at line 900) whose declared type is `TYPE`.
    Confirm with the first unit test that the unique on a record's or choice type's `AppForm` name is the one a `TyApp` naming the type carries (it is for synonyms, `TypeSynonym.hs:48`; not confirmed for records and choice types).
    It is the only builder; `jl4-schema`, the golden harness and the unit tests call it.
  - Split the walk into the three steps of D19: collect (refusing D4 and D5), key (refusing D3), render.
  - In the collect step: look a declaration up by `getUnique name`; a builtin other than `LIST OF` and `MAYBE` applied to arguments is a D4 refusal; a declared type with parameters applied to arguments is a D4 refusal; an opaque or `ASSUME`d type is marked as having no JSON form (D5); any other name with no declaration that is not a builtin is a refusal.
  - In the render step, apply D5's collapse: `MAYBE` of a type with no form is `{"type": "null"}` plus the keyword, `LIST OF` it is `{"type": "array", "maxItems": 0}` plus the keyword, and any other position is a refusal; such a type gets no `$defs` entry.
  - `expandApplied` (line 197) and `isMaybeOrOptionalType` (lines 353-356) use `expandSynonymsWith` over the unique lookup.
  - Make the result fallible: `generateJsonSchema :: SchemaContext -> ExportedFunction -> Either SchemaRefusal JsonSchema`, with `SchemaRefusal` carrying a message that names the input path (`v.badge`) and the type.
  - `SRef` (lines 113-115) renders its key escaped as D2 says; the key comes only from step 2's map.
  - Add and export `danglingRefs :: JsonSchema -> [Text]`, every `$ref` target with no entry in `schemaDefs`; after A1 it must always be empty, and the next two items assert that.
- `jl4/app/Schema.hs`: delete `buildContext` (lines 101-116); call `schemaContextFor tcRes.module' (map (.module') (Rules.transitiveDependencies tcRes))`, which means returning the `TypeCheckResult` from the `oneshotL4Action` block (lines 55-64) rather than only its module.
  On `Left` print `Error: ` and the message to stderr and exit 3.
  If `danglingRefs` is not empty, print them and exit 4: that is an internal error, and it must be loud.
  Exit codes 1 and 2 are the only ones in use today (`Schema.hs:69, 75, 82`, checked by the red team).
- `jl4/tests/Main.hs`: delete `buildSchemaContext` (lines 729-744); in `jl4JsonSchemaGolden` (lines 684-721) build the context the same way from `checkResult` and its `transitiveDependencies`.
  A refusal is written into the golden as `schema refused: <message>` and a newline (named for no command, so that E1's change of command does not re-bless it).
  A non-empty `danglingRefs` fails the test (`expectationFailure`), so a dangling reference can never be blessed again.
- `jl4-core/test/SchemaBuiltinNameSpec.hs`: `jsonProperty` and `jsonDefinition` (lines 143-163) use `schemaContextFor r.tcdModule (map (\i -> i.riTypeChecked.program) r.tcdResolvedImports)`.
  Rewrite the test at lines 240-245: an imported `Text` and `Time` are still references, and now each has its definition (a record with `body`, an enum with `Morning` and `Evening`).
  Rewrite the `jl4-schema` half of the test at lines 258-273 to expect the D4 refusal for its `optionals` fixture; leave the service half (lines 275-282) as it is.
  Add a fixture with the same names and no parameters (`DECLARE Optional IS ONE OF Absent, Present`, `DECLARE maybe HAS v IS A NUMBER`, and a `Holder` with `o IS AN Optional`, `m IS A MAYBE NUMBER`, `w IS A maybe`) and assert `required == ["o", "w"]` on it, so `isMaybeOrOptionalType`'s name rule stays tested.
  Add:
  - a `§`-qualified input and an `AKA` alias each resolve to the definition under the declared name;
  - two reachable `Vehicle`s from two files give a refusal naming both files and their sections, and two in two sections of one file give a refusal naming the file once with two section paths;
  - `Box OF NUMBER`, `PAIR OF NUMBER, STRING`, `EITHER NUMBER STRING` and `SET OF NUMBER` each give a D4 refusal;
  - `ASSUME Widget IS A TYPE` and a bodiless `DECLARE Widget`: a required input of either is a refusal, `MAYBE Widget` is `{"type": "null", "x-l4-opaque": "Widget"}`, `LIST OF Widget` is `{"type": "array", "maxItems": 0, "x-l4-opaque": "Widget"}`, and a field `w IS A Widget TYPICALLY ...` is a refusal if the language admits such a default;
  - a type variable input (`GIVEN a IS A TYPE; x IS AN a`) is a refusal;
  - a type named with `%` or `#` gets a `$ref` with `%25` or `%23` and a `$defs` key with the raw character.
- `jl4-core/src/L4/JsonSchema.hs:256-262`: the `OpaqueDecl` arm no longer writes `SObject []`; delete its comment about `ASSUME` dangling.
- **Built in A1 and not in this file list, 2026-12-02:**
  - `renderParam` recomputes an input's `required` over the import closure (`isMaybeOrOptionalType`), because `getExportedFunctions` decides it from the entry module's own declarations only (`jl4-core/src/L4/Export.hs`, `declaresFromModule`), so an input typed with a synonym for `MAYBE` that an imported module declares stayed required while a record field of that type did not.
    `L4.Export` is untouched.
    Decided by Claude 2026-12-02, pending Meng's review.
  - `SchemaRefusal` has a kind, `Refused` or `Internal`: `jl4-schema` exits 3 on the first and 4 on the second as well as on a dangling `$ref`, and the golden harness blesses the first and fails on the second.
- Dated notes (one line each, "2026-12-xx, PYDANTIC-ROUTE-SPEC A1: ..."), leaving the old text standing:
  - `specs/as-built/eval-robustness.md:21-22`: imported and qualified types now have definitions;
  - `specs/as-built/eval-robustness.md:41` (the `Text` row) and `:53` (the `Optional NUMBER` row): the new outcome for `jl4-schema`; the service is unchanged;
  - `specs/as-built/eval-robustness.md:108-110`: under each of the three Limits bullets, what removed it;
  - `specs/done/JSON-SCHEMA-CLI-SPEC.md:36-40`: exit codes 3 (refused, with the reason) and 4 (internal error: a dangling reference);
  - `doc/reference/types/DECLARE.md:210-214`: rewrite the `jl4-schema` half of the sentence for the reader (an input of an opaque or `ASSUME`d type cannot be given in JSON at all, so `jl4-schema` refuses a rule that requires one, and a `MAYBE` of one can only be left out or `null`); the service half stays as it is.
- `CLAUDE.md` §3.1 (lines 205-206): the sentence "The `Canon Mirror` CI job fails when the mirror and canon at the pin disagree" is true of sources, and of a file that is missing or extra, only; `etc/sync-canon.mjs:341-352` reports differing goldens as "NOT fatal".
  Replace it with: "The `Canon Mirror` CI job fails when a mirror source differs from canon at the pin; a differing golden is printed under `DIFFERING goldens` and is not fatal (`etc/sync-canon.mjs:341-352`), so read `--check`'s output, not its exit code, before believing the mirror is clean."
  This is the same-PR fix that `CLAUDE.md`'s own header asks for; it was drafted here and landed on 2026-12-02 with Meng's word (M4); the landed sentence also says that a file that is missing or extra fails the job, goldens included, which the draft above leaves out.

Goldens that change (measured list, §1.2; §2 ASSUMED), and how each may change:

- the 19 canon goldens: in A2, below.
- `jl4/examples/ok/closing-the-loop/tests/fristberechnung.schema.golden`: `$defs` gains `Die maßgebenden Orte` and whatever it reaches; nothing else moves.
- `jl4/examples/ok/tests/schema-own-optional.schema.golden`: becomes a D4 refusal, because `Optional a` takes a parameter.
  Update the file's opening comment (`jl4/examples/ok/schema-own-optional.l4:1-3`), which says the golden is a schema; its `.ep.golden` reproduces comments (measured: its first three lines are that comment), so it changes by the comment only, and its `.golden` and `.nlg.golden` do not change.
- No other golden: no schema golden has a bare-object definition, an `ASSUME`d input or a type variable today (measured with a scan of all 50 JSON goldens).

Acceptance:

1. `cabal build all` passes with `-Werror`.
2. `cabal test jl4-core-test` passes.
3. With A2 in the same branch, `cabal test jl4-test` passes; run it twice.
4. Every changed golden is read and classed as "definitions added" or "D4 refusal".
   For "definitions added", check with a short script that the old and new files differ only by new keys under `$defs`: `properties`, `required`, `title`, `description` and every pre-existing definition byte-identical.
   Any other kind of change, including a D3 or D5 refusal, is a stop: report it, do not bless it.
5. `grep -c /Users/` on every changed golden is 0 (`CLAUDE.md` §3.1.1).
6. The other 29 JSON schema goldens (50, less the 21 of §1.2) are byte-identical (`git diff --stat -- '*.schema.golden'` lists only the expected files).

### A2. Re-bless the 19 canon goldens in canon, then bump the pin (PR1)

The mirror is not edited and its goldens are not blessed here (`CLAUDE.md` §3.1, "The canon glob is the one exception").
Owner of the push: the lead session, which decides who pushes to `legalese/commons` and on what authority; the implementer prepares the files and does not push.

1. In a clone of `legalese/commons`, make a branch from the pin, `4af67b1875dc8c1c184b74cf090862f7beadbcbf` (`etc/canon-pin.json`, `sha`), named for this change.
2. Regenerate exactly the 19 `tests/*.schema.golden` files listed in §1.2 with the A1 `jl4-test` run (copy each `.schema.actual` the harness writes in the mirror to the matching canon path, through the mapping in `etc/canon-pin.json`, `blessed`), and nothing else.
3. Commit, push the branch, then in the worktree `node etc/sync-canon.mjs --bump <sha> --ref <branch>`.
4. Add a `SIXTH BRANCH PIN` paragraph to `_rebless` in `etc/canon-pin.json`, in the style of the fifth: what moved (19 schema goldens gain `$defs`; no source moved), why, and the caveat about re-pointing at a commons main SHA.
5. Acceptance:
   - `node etc/sync-canon.mjs --check` prints no `DIFFERING goldens` section and no `DIFFERING sources` section; its exit code alone proves nothing, because a differing golden is not fatal (`etc/sync-canon.mjs:341-352`), so a golden blessed by hand in the mirror would pass it;
   - `cabal test jl4-test` is green;
   - the diff of the mirror is exactly the 19 goldens and `etc/canon-pin.json`.

If a canon golden changes in any way other than gaining definitions (for example a D3, D4 or D5 refusal), stop before step 3: that is a finding about a canon encoding and goes to its owner.

### A3. (withdrawn by M1's ruling)

Version 1 and the first draft of version 2 narrowed the schema for choice types with data here.
Meng ruled M1 option (b) on 2026-12-02: the readers change instead (PR3, §3.0), and the schema keeps its tagged form (D6).
The section number is kept so that §10 and the red team's findings still resolve.

### A4. `TIME` as a pattern (PR2)

- `jl4-core/src/L4/JsonSchema.hs:216`: the `timeUnique` arm writes `{"type": "string", "pattern": P}` in place of `SStringFormat "time"`.
  P is the candidate of §1.12 unless reading the `time` library's `%H`, `%S` and `%Q` (`parseTimeM True`, `Machine.hs:9577-9585`) shows it wrong; it uses `[0-9]` and `[ ]` only (D7).
- Golden: `ok/tests/export-schema-shapes.schema.golden`, the `TIME` field only.
- Unit test: `SchemaBuiltinNameSpec.hs:254` (`jsonProperty r "ti" `shouldBe` withFormat "time"`) expects the pattern instead; line 230 (`shape "ti"`) tests the service and does not change.
- The docs: no page quotes `jl4-schema`'s `TIME` output (grep of `doc/` for `"time"`).
- Acceptance: as A1, items 1, 2, 4 and 5, with the change class "`TIME` pattern"; plus every `TIME` row in B1 agrees, or carries the exception `time-other-spaces`.

### B1. The row differential, decoder half (`l4-cli-test`, PR2)

Fixture directory `jl4/tests-cli/fixtures/schema-rows/` (in the `haskell` paths filter, `.github/workflows/pr-checks.yml:79`, and in no `jl4-test` glob, so it needs no goldens of that kind).
It holds two fixtures, each with its export, its committed schema and its rows:

- `people.l4`: `DECLARE Person` as in the review's module, so every row of `vehicle.l4` passes through an imported type.
- `vehicle.l4`: `IMPORT people`; `§ Demo`; `Use`, a bodiless `DECLARE Widget`, and `Vehicle` with the review's fields except `cover`, plus `gadget IS A MAYBE Widget`, `widgets IS A LIST OF Widget`, `opens IS A TIME`, `inspected IS A DATETIME`, and one field whose type is written with its qualifier, `` `Demo`.Use ``.
  The review's `Vehicle` and all 43 of its rows carry `cover` (measured), so B1 removes `cover` from every row and moves the three rows about it (`01-cover-tag-object-nullary`, `02-cover-tag-object-payload`, `03-cover-keyed-payload`) to `payload.l4`'s rows.
- `payload.l4`: `Cover` (`ThirdParty`, and `Comprehensive HAS excess IS A NUMBER`), a choice type `Badge` whose every alternative has a field, and `Policy` with `cover IS A Cover`, `badge IS A MAYBE Badge` and `badges IS A LIST OF Badge`.
- Each export is `GIVEN v IS A <record> GIVETH A STRING`, `MEANS JSONENCODE v`, so every refusal is a decode refusal and every accepted row echoes the value the decoder read (§1.5).
- `vehicle.schema.json`, `payload.schema.json`: the generator's output for each, committed.
- `vehicle-rows.json`, `payload-rows.json`: arrays of `{ "id", "row", "decoder", "echo", "schema", "exception" }`, where `decoder` and `schema` are `"accept"` or `"refuse"`, `echo` is present exactly when `decoder` is `"accept"` and holds the JSON value the rule's answer decodes to, and `exception` is present exactly when `decoder` and `schema` differ.
  Start `vehicle-rows.json` from the 43 rows of §1.5 less the three `cover` rows (`design/rows/rows.json` in the evidence bundle, built from the review's `names.json`, `row-*.json` and `closed.json`, which the bundle also holds under `review-rows/`), each extended with the new fields set to valid values; then add rows for:
  - `gadget`: absent, `null`, `{}`, `{"x": 1}`, `"s"`;
  - `widgets`: `[]`, `[{}]`, `["s"]`;
  - `opens`: the 20 rows of §1.12, including the Arabic-Indic digits, U+FEFF, a tab and a no-break space;
  - `inspected`: `Z`, `+08:00`, `+0800`, `UTC` written directly after the time, ` UTC` after a space, `GMT`, a space for the `T`, no seconds (`T10:30Z`), no zone, and the JSON number `1700000000`;
  - `DATE`: the four other spellings and the lower-case `jan 31, 2026`;
  - a computed field supplied (`"total": 99` beside every stored field; the review's `Vehicle` declares `total` with `MEANS`).
    `payload-rows.json` holds the three moved rows and, for `cover`, `"ThirdParty"`, `{"tag": "ThirdParty"}`, `"Comprehensive"`, `{"tag": "Comprehensive", "excess": 100}`; for `badge`, absent, `null`, `"Gold"`, `{"tag": "Gold", "level": 1}`; for `badges`, `[]` and `[{"tag": "Gold", "level": 1}]`.
    Until PR3, every row of it on which the schema and the decoder disagree carries `payload-alternatives-await-pr3`.
    Fill `decoder` and `echo` from a run of `l4 batch -c`, `schema` from B2's script, and read every row whose two answers differ, and every `echo` that is not the row's own value, before committing.

The test, in `jl4/tests-cli/Main.hs`, for each fixture:

0. Lift the generator lookup (today `schemaGenerator`, a local `let` inside one `describe`, `jl4/tests-cli/Main.hs:5646-5661`) to a top-level helper; after E1 it runs `l4 export json-schema`.
1. The generator's output for the fixture matches its committed schema byte for byte after dropping `'\r'` from both (`expectGolden` in `jl4/tests-cli/CliTest/Common.hs:302-317` is the model; `etc/verify-branch.sh` warns about CLI tests that compare without dropping `'\r'`).
2. `l4 batch -c <fixture> --inputs <all rows>` writes exactly as many JSON lines as there are rows (the exit code is 1 whenever any row is refused, so it proves nothing); line i's `status` is `success` exactly when row i's `decoder` is `accept`.
3. For every accepted row, the line's answer, parsed as JSON, equals the row's `echo`.
4. Every refused row's error is a decode refusal, not an evaluation error: it does not contain `CONSIDER` and does not contain `Trying to check equality`.

Acceptance: `cabal test l4-cli-test --test-options='-m schema-rows'` passes; changing one `decoder` value, and separately one `echo` value, by hand makes it fail (then revert).

### B2. The row differential, schema half (Node, no build, PR2)

- `etc/schema-rows/package.json` and `package-lock.json`, with exact versions `ajv` 8.20.0 (the `ajv/dist/2020` entry point) and `ajv-formats` 3.0.1, and nothing else; the lockfile also pins their four dependencies (`fast-deep-equal` 3.1.3, `fast-uri` 3.1.9, `json-schema-traverse` 1.0.0, `require-from-string` 2.0.2; the red team's lockfile, which I installed from).
- `etc/schema-rows/check.mjs`:
  - validates each row of each fixture's rows against its committed schema with Draft 2020-12 and formats asserted (`addFormats(ajv, { mode: "full" })`), and fails when the answer is not the row's `schema`;
  - keeps ajv's strict mode on and declares `x-l4-opaque` (string) with `ajv.addKeyword`, because strict mode refuses the schema otherwise (§1.5) and `strict: false` would also hide a misspelt keyword;
  - fails when a row has `decoder` equal to `schema` and an `exception`, or different and none (so an exception cannot go stale or be missing);
  - fails when an `exception` is not one of the ids listed in its header, each of which names its cause in one line;
  - has `--selftest`, which runs a small built-in schema and rows where each of the three failures must fire.
- `.github/workflows/pr-checks.yml`: a step in the `repo-wide` job (which already runs `npm ci`, line 507, and has no paths filter), `npm ci --prefix etc/schema-rows`, then `node etc/schema-rows/check.mjs --selftest` and `node etc/schema-rows/check.mjs jl4/tests-cli/fixtures/schema-rows`.
- `etc/verify-branch.sh`: run the same two commands when the diff touches `jl4/tests-cli/fixtures/schema-rows/`, `etc/schema-rows/` or `jl4-core/src/L4/JsonSchema.hs`.

The exception ids expected (to be confirmed by the run; any other disagreement is read before it is listed):

| id                               | rows                                                         | direction                  | why                                                                                                         |
| -------------------------------- | ------------------------------------------------------------ | -------------------------- | ----------------------------------------------------------------------------------------------------------- |
| `unknown-field-guard`            | the three guard rows of §1.5                                 | schema accepts, L4 refuses | L4 refuses an unknown name only when something beside it took its default; no JSON Schema keyword says that |
| `date-other-spellings`           | the five other `DATE` spellings                              | schema refuses, L4 accepts | D8                                                                                                          |
| `datetime-zone-words`            | `UTC` and `GMT` written directly after the time              | schema refuses, L4 accepts | D8                                                                                                          |
| `time-other-spaces`              | a leading tab, a leading no-break space                      | schema refuses, L4 accepts | D7; the pattern's space class is `[ ]` only                                                                 |
| `empty-object-is-not-known`      | `{}` for `gadget`                                            | schema refuses, L4 accepts | ruling T3: L4 reads `{}` on a `MAYBE` as `NOTHING`                                                          |
| `payload-alternatives-await-pr3` | `payload-rows.json`: tagged objects, and bare `"ThirdParty"` | both directions            | D6: the schema publishes the tagged form, which the readers learn in PR3; deleted by PR3                    |

Acceptance: both commands exit 0 in CI; the selftest fails if any one of its three checks is commented out.

### C1. The oracle for the doc page (`etc/pydantic-check/`, run by hand, PR4)

- `README.md`: what it checks, why it is not in CI (D15), how to run it, and the date and versions of its last run.
- `requirements.txt`: `pydantic==2.14.4`, `datamodel-code-generator==0.106.0`, exact.
- `run.sh <worktree>`: makes a venv in a scratch directory, runs the worktree's `l4 export json-schema` on both fixtures of `jl4/tests-cli/fixtures/schema-rows/`, generates the model with exactly the doc page's command (D16), fails if the generator writes anything to stderr, and runs `check.py` with `python3 -I`.
- `check.py`:
  1. the doc page's post-check (no `RootModel[Any]` in the model) passes on the fixture; as a negative control, the same grep run on a model generated without `--strict-refs` from a schema with one dangling `$ref` must find `RootModel[Any]`, which proves the grep can see anything;
  2. validates every row with `model_validate_json` and compares with `rows.json`'s `decoder`; the disagreements must be exactly the rows the doc page lists, by id, and their number is the number the page prints;
  3. for every row the model accepts, runs `l4 batch` on the original text and on `model_dump_json(by_alias=True)`, and prints each row whose status, answer or `presumed` list differs (§1.6);
  4. prints the numbers the doc page quotes.
     Its expected disagreements come from Pydantic's own run, not from B2's table, because the two read formats differently (D13).
     From the measurements of §1.4, §1.11 and §1.12, expect at least: `unknown-field-guard`, `date-other-spellings`, `datetime-zone-words`, `time-other-spaces`, `empty-object-is-not-known`, and `T10:30Z` (Pydantic accepts, L4 refuses); and, until PR3, the `payload.l4` rows (the generated union accepts the tagged objects L4 refuses).
     The payload half of C1's claims waits for PR3, which re-runs C1.
- Acceptance: run once on the repaired build; its output is pasted into the pull request description, and every number in the doc page appears in it.

### C2. The doc page (PR4)

`doc/exports/json-schema.md`, linked from `doc/SUMMARY.md` under Exports (after line 39) and from the formats table in `doc/exports/README.md` like any other `l4 export` format (E1 makes it one); it covers the format and, in a section of its own, the Pydantic route.
Written for the reader of `doc/STYLE.md` §1 (assume no programming), one sentence per line, none of the retired vocabulary of `CLAUDE.md` §7.
Lead with the lay words of `doc/STYLE.md` §4 and introduce each technical one before using it bare: "the list of facts the rule asks for" before **schema**, "a yes-or-no fact" before **Boolean**, "no value at all" before **null**; spell out "application programming interface" if the page needs "API".
Its sections:

1. **What Pydantic is and why you would want it.** Pydantic is the Python library most Python programs use to check that incoming data has the right shape before acting on it; an agent or a web form that sends cases to an L4 rule can refuse a malformed case before it reaches the rule.
2. **Which list of facts to start from.** Generate models from `l4 export json-schema`, not from the decision service's `openapi.json` or its MCP tool schemas, which today advertise values the service then misreads (§7); this sentence stays until PR5 lands, and PR5 changes it.
3. **What JSON Schema is, and `l4 export json-schema`.** It describes one exported rule's inputs; what it covers (the inputs reachable from that rule) and what it does not (other declarations, the answer's shape, computed fields).
4. **The commands.** `l4 export json-schema rules.l4 --function "<name>" -o rules.schema.json`, then the D16 command, then two checks: the generator printed nothing on stderr (a warning is a failure), and `grep -n 'RootModel\[Any\]' rules_models.py` prints nothing, with what to do when either fails.
5. **How to use the model.** Validate the JSON text with `model_validate_json`; send the original text to L4, not the model's dump, and why (§1.6).
   A `TIME` arrives in Python as text, not as a time of day, because the schema checks its spelling with a pattern (D7).
6. **What the model does not check, sorted.** Every number on the page comes from C1's run.
   - Silent (a wrong answer or a lost report, status success):
     - a fraction or a whole number above 2^53 is read as a Python `float` (and L4 itself reads a fraction through a 64-bit float; whole numbers it keeps exact);
     - a `TYPICALLY` default the model fills, if the model's dump is sent, is reported by L4 as supplied, not presumed;
     - an unknown name beside a field left out to take its default: L4 refuses it, the model drops it and, if its dump is sent, L4 takes the default;
     - a value sent for a computed field (`MEANS`): L4 ignores it and answers with the value it computes, and neither the schema nor the model refuses it.
   - Loud (a refusal you will see, when the original text is sent to L4):
     - a choice type with an alternative that carries data: the model accepts the tagged objects the schema describes, and L4 refuses them until PR3 lands (and accepts the bare name of an alternative without fields, which the model refuses); PR3 rewrites this line;
     - an input of a type with no JSON form (opaque or `ASSUME`d), any input whose type takes parameters (`PAIR`, `SET`, `Dictionary`, `EITHER`, a `DECLARE Box a`), and two types with one name reachable from one rule, all make `jl4-schema` refuse;
     - a `DATE` in one of the other spellings L4 reads, a `DATETIME` with `UTC` or `GMT` after the time, a `TIME` with a tab or a no-break space before it, and `{}` for a `MAYBE` field are refused by the model and accepted by L4;
     - a `DATETIME` with no seconds is accepted by the model and refused by L4;
     - presumption set to hard (`--presumption hard`): a field left out is refused by L4 though the model filled it;
     - validating a `dict` instead of the text refuses valid dates.
   - Not carried at all, and not announced by the schema (§1.10):
     - computed fields: not inputs, absent from the schema and the model with no note, and absent from `l4 batch`'s answer too;
     - the shape of the answer: `jl4-schema` describes inputs only, and `l4 batch` writes a record answer positionally (`{"Order": ["pen", 3]}`), so a model of the inputs is no model of the output;
     - `presumed`: which defaults an answer used is reported by L4 and has no counterpart in the schema or the model;
     - a schema validator other than Pydantic does not fill a `default`, so a program that validates with one and then reads the value sees nothing where L4 used the default.
7. **Where the guarantee comes from, and where it stops.** CI checks, on every pull request, that `l4 export json-schema`'s output agrees with L4's own reading of a fixed set of rows as ajv reads the schema (B, with its path); Pydantic's agreement comes only from C1, run by hand, last run on the date its README gives; neither covers the decision service.

Acceptance: `doc/test-docs.sh` passes (links, orphans); `node etc/check-retired-terms.mjs doc/exports/json-schema.md` reports nothing (with no argument it only prints its usage, and CI sweeps only `doc/tutorials doc/courses skills`, `pr-checks.yml:415`); the page names its oracle and the oracle's last run date.

### E1. `l4 export json-schema` (PR6; M2 option (c))

**Name and place.** `l4 export json-schema FILE [--function NAME] [-o FILE]`, a format of `l4 export`, not a new top-level verb.
`CLI-SURFACE-SPEC.md` C2 puts a notation another tool consumes under `l4 export` and keeps top-level verbs for L4's own views of a file; a JSON Schema is consumed by validators and by `datamodel-codegen`, so it is an export (RULED by C2).
C3 names a format after its notation, in lowercase with hyphens: `json-schema` (RULED by C3).
C4 gives each format only its own flags; the two `jl4-schema` has (`--function`/`-f`, `--output`/`-o`, `jl4/app/Schema.hs:35-37`) carry over, and `-o` is already the shared spelling.
It has no fidelity report: its refusals (exit 3) are what a report would say, and a report is out of slice.

**Code.** Move `jl4/app/Schema.hs`'s body into a module of the `l4` executable, `jl4/app/L4/Cli/JsonSchema.hs`, and register `command "json-schema"` in `exportFormats` (`jl4/app/L4/Cli/Main.hs:211-240`; it was `jl4/app/Main.hs:195-222` when this was written) with the progDesc "JSON Schema for one exported rule's inputs, for validators and Pydantic".
Stderr messages are prefixed `l4 export json-schema:`, as C1 requires.

**Exit codes**, carried over from `jl4-schema` and A1: 0 written; 1 the file does not parse or type-check; 2 no `@export`, or the named one is not found; 3 refused, with the reason (D3, D4, D5); 4 internal error, a dangling reference.
The other formats exit 1 for every failure (`exitFailure` throughout `jl4/app/L4/Cli/Catala.hs` and `Docassemble.hs`, by grep; read, not run); E1 keeps 2, 3 and 4 distinct and lists them in `--help`, because a caller of the generator needs to tell "refused" from "broken".

**`jl4-schema` goes away.** NOT RULED, and a visible change: anyone who built `jl4-schema` from source loses the command.
`CLI-SURFACE-SPEC.md` C5 ruled against keeping old spellings alive as aliases for the `l4` surface; a second binary that does the same job is the same thing by another route, and it has no released users (§1.9).
Delete `executable jl4-schema` (`jl4/jl4.cabal:116`), drop `jl4:jl4-schema` from `l4-cli-test`'s `build-tool-depends` (`jl4/jl4.cabal:201`), and point the CLI tests (`jl4/tests-cli/Main.hs:5646-5683`) at `l4 export json-schema`, which removes the `JL4_SCHEMA_BIN` override and the `cabal list-bin exe:jl4-schema` lookup (`:5648-5661`) in favour of the `l4` binary those tests already find.
`specs/done/JSON-SCHEMA-CLI-SPEC.md` gets a dated line at its usage (line 25) naming the new command; the other mentions (`REVIEW-PART1-CODEBASE-MAP.md:83`, `specs/todo/IMPLICIT-PROPS-DESIGN.md:2902`, `specs/as-built/eval-robustness.md`) are records of what was run and are not rewritten, as C5 says of older documents.
If the lead or Meng wants `jl4-schema` kept, the revert is one commit: restore the stanza and the dependency.

**Tests.** The existing three `jl4-schema` CLI tests run against the subcommand unchanged in substance (exit 0 for a plain rule, exit 1 for an import ring; the stderr text they match, "Failed to parse or typecheck", is kept); add one each for exit 2 (no `@export`), exit 3 (a refusal, with the input path in the message) and `--function` with an unknown name; B1 uses the subcommand.

**Doc.** C2's page is the subcommand's page, linked from `doc/exports/README.md`'s formats table and from `doc/SUMMARY.md`.

Mentions left in place, on purpose: comments in four corpus files that name `jl4-schema` as the source of their schema golden (`ok/export-schema-shapes.l4:1`, `ok/schema-synonym-chain.l4:4-5`, `ok/schema-synonym-shapes.l4:4`, `ok/schema-own-optional.l4:3`, each mirrored in its `.ep.golden`), and test descriptions in `jl4-core/test/SchemaBuiltinNameSpec.hs` (`:143`, `:154`, `:233`, `:240`, `:258`, `:285`, `:307`) that name the generator; renaming them would move four `.ep.golden` files for no defect (grep of `.hs`, `.l4` and `.golden`, 2026-12-02).

**Acceptance:** `l4 export --help` lists `json-schema`; `l4 export json-schema --help` lists exactly `--function` and `-o`; the CLI tests pass; `cabal build all` has no `jl4-schema` target; `grep -rn jl4-schema jl4/jl4.cabal jl4/app jl4/tests-cli .github doc` finds nothing.

## 4. Where the goldens change, and the check that they change only where a defect is fixed

| golden                                                    | slice | PR  | change                   |
| --------------------------------------------------------- | ----- | --- | ------------------------ |
| 19 canon `*.schema.golden` (§1.2)                         | A2    | PR1 | `$defs` gains entries    |
| `ok/closing-the-loop/tests/fristberechnung.schema.golden` | A1    | PR1 | `$defs` gains entries    |
| `ok/tests/schema-own-optional.schema.golden`              | A1    | PR1 | becomes a D4 refusal     |
| `ok/tests/schema-own-optional.ep.golden`                  | A1    | PR1 | the opening comment only |
| `ok/tests/export-schema-shapes.schema.golden`             | A4    | PR2 | the `TIME` field only    |
| `jl4/tests-cli/fixtures/schema-rows/*.schema.json`        | B1    | PR2 | new                      |

`ok/tests/typically-payload-field.schema.golden` and the `Shape` definition in `export-schema-shapes` do not change in slice 1 (D6); PR3's spec says whether they change there.
The check is A1's acceptance items 4 to 6, run after each slice: a script that loads the old and new JSON, and allows only the change classes of the table for that file; anything else stops the slice.
After PR1, 29 JSON schema goldens must not have moved (50, less the 21 that dangle); after PR2, 28 (less `export-schema-shapes` as well); the 663 goldens that are not JSON (`No @export annotations found in file`, `Cannot generate schema for module that doesn't typecheck`) never move.

## 5. Failure modes, sorted

**Silent (exit 0, wrong answer).** These are the ones to spend words on.

- Keys computed per declaration instead of over the reachable set would hide a collision; D19's step 2 and the two-`Vehicle` unit tests are the guard.
- `danglingRefs` itself could be wrong (for example missing an escaped key) and so pass a dangling reference; the B2 validator resolves every `$ref` independently, and the C1 generator runs with `--strict-refs`.
- A4's pattern can disagree with the decoder on a spelling no row tries; the rows are the only guard, so B1's `TIME` rows are part of A4's acceptance.
- A pattern written with `\d` or `\s` passes B2 (JavaScript) while the model (Rust) accepts text L4 refuses (§1.12); D7 forbids those classes, and C1 checks the `TIME` rows in Pydantic itself.
- B2 is green while Pydantic disagrees on a format (§1.4); only C1 sees that, and only when someone runs it, so C2 prints its last run date.
- The differential's `schema` column is produced by ajv, and `decoder` and `echo` by `l4 batch`; if they are filled by running the tools and committed without reading, the test pins whatever they said.
  Read every disagreeing row and every echo that differs from its row before blessing it.
- `--check` exits 0 with a hand-blessed golden in the mirror (`etc/sync-canon.mjs:341-352`); A2's acceptance reads its output for `DIFFERING goldens`.
- A golden regenerated from a stale binary (`CLAUDE.md` §3.1, "A binary must be at least as new"); build in the worktree, then regenerate.
- A Python program that sends `model_dump_json()` to L4 gets a different answer or loses `presumed` (§1.6); only the doc page can prevent that.
- A Python program that sends a computed field's value believes it set it (§1.10); only the doc page can say so.
- A generator release that turns a collapsed "no value is valid" form back into `Any`; C1's run and the doc page's post-check are the guard.
- An agent that builds its model from the service's schema instead of `l4 export json-schema`'s inherits §7's defects until PR5; only C2's section 2 addresses it meanwhile.
- PR3 lands and the payload exception rows are deleted, but C2's payload line is not updated; §3.0 lists C2 among the places PR3 must change.

**Loud.**

- D3, D4 and D5 refusals: the generator exits 3 naming the input path and the type.
- A dangling `$ref` after A1: the generator exits 4; the golden harness fails.
- A canon golden that differs: `jl4-test` fails until A2 lands in the same pull request.
- `l4 batch -c` returning fewer lines than rows, or an echo that differs: B1 fails.
- A stale or missing exception id: B2 fails, including the moment PR3 makes a payload row agree.
- A generator warning: C1's `run.sh` fails, and the doc page tells the reader to treat it as a failure.

## 6. Out of slice 1

- **One data-model walker** (`jl4-core/src/L4/DataModel/`): not needed to make the published schema true, and A1 builds its input and separates its steps (D19); trigger: a second emitter (native Pydantic, SHACL), or the service's schema, that must agree with `jl4-schema`.
- **Describing the answer's shape, and marking computed fields in the schema** (`readOnly`, or an `x-l4-computed-fields` list, neither measured through the generator beyond this: an object-level `x-l4-computed-fields` is ignored silently): both belong on the walker, which records stored against computed and the output encoding; trigger: the walker, or a reader who needs to parse answers.
- **A native `l4 export pydantic`**: the generic route with the D16 flags leaves only the unknown-field guard among the review's rows on the patched schema of §1.5 (on slice 1's schema, the `cover` rows too, until PR3); trigger: Meng wants exact numbers, computed fields or the guard in Python.
  A cheaper middle step exists and is also out: `"format": "decimal"` on `NUMBER` makes the generator write `Decimal` (§1.6), at the cost of a non-standard format in every schema.
- **SHACL**: declined after review; nothing here depends on it.
- **The identity spec** (a name for a declaration that is not its text): needed to replace D3's refusal with distinct keys; trigger: a real bundle that hits D3.
- **The ACTUS and FIBO crosswalk**: unrelated to the schema's truth; trigger: a decision to check that crosswalk.
- **A CI job for the Pydantic oracle** (C1), with a pip cache, as the DMN engine checks have a Maven cache: trigger: the route has users, or a generator release changes a result.
- **`l4 batch --validate-only` passing rows the run refuses** (smucclaw/l4-ide#1009, #1086, #951): a separate checker in `jl4/app/L4/Cli/Batch.hs:691-860`, untouched by this slice; trigger: its own issue.
- **Alternatives that carry data as JSON input**: RULED (M1 option (b)); PR3, designed in its own spec (§3.0).
- **Instantiating parameterised types** (replaces D4): trigger: the decoder defects of §1.8 fixed.
- **The service's schema and direct path** (§7): RULED (M3 option (b)); PR5, with its own spec and a service-side differential.

## 7. Findings outside the slice, filed upstream

Measured on 2026-12-01.
Under M3's ruling they are filed in `smucclaw/l4-ide`, and fixed in PR5 with a service-side row differential.
Filed in `smucclaw/l4-ide` on 2026-12-01 at about 20:15 UTC (creation times, and on 2026-12-02 titles and state, OPEN for each, read back with `gh issue view`): F1 is #1124, F2 #1125, F3 #1126, F4 #1127 (with a comment on #1007), F5 #1128 (a decoder defect, not the service's) and F6 #1129.
F7, a seventh, is not filed: PR5's designer will measure it, then comment on #1024.

- **F1.** The service publishes a `§`-qualified input type as `{"type": "object"}` with no fields (§1.7).
- **F2.** Two imported modules that declare one name: the service publishes the wrong fields for one of them and refuses correct requests for it (§1.7).
- **F3.** The service's schema, in its function listing and in `openapi.json`, lists alternatives that carry data, and the direct path accepts their bare names and builds a value without its fields (§1.3); documented on `TYPICALLY.md:326-328` but not fixed. PR3 also touches this (§3.0).
- **F4.** The service publishes a field typed by a record's type parameter (`Box OF NUMBER`'s `content`) as `{"type": "object"}`, whatever the type argument is (§1.7; smucclaw/l4-ide#1127).
  Corrected 2026-12-02: this item said that the direct path accepts `"seven"` for that `NUMBER` field and returns it as the answer, which belongs to no type parameter: a plain `NUMBER` input and a plain `NUMBER` record field do the same, and a plain `NUMBER` input also accepts `true` (measured 2026-12-01 and filed as a comment on smucclaw/l4-ide#1007: https://github.com/smucclaw/l4-ide/issues/1007#issuecomment-7324356416; not re-run here).
  That is the open smucclaw/l4-ide#1007, and F4 carries a comment on it, not a claim of it.
- **F5.** `JSONDECODE` and `l4 batch` misread every parameterised type measured: `Box`, `PAIR`, `Optional a`, `SET` (§1.8). This one is in the decoder, not the service, so it is filed with the others but is not PR5's to fix.
- **F6.** The service publishes `TIME` as `format: "time"`, with the contradiction of §1.4.
- **F7.** The service publishes opaque and `ASSUME`d types as `object`, though no JSON value is an input of either (§1.11).

## 8. How this could be wrong

### 8.1 Not run

- No Haskell was built or run from the worktree; every statement about the code after a slice is a plan.
- Version 2's renderings (D5, D6, D7) were written by hand into a schema and measured through ajv, the generator and Pydantic; no binary has produced them.
- The red team's measurements cited as such, and not re-run by me: the `AKA` and `EITHER` dangling references, `openapi.json`'s `enum`, the type-variable probe, `%` and `#` keys, `DATETIME` `UTC`/`GMT` spellings and `T10:30Z` at `l4 batch`, Python `jsonschema`'s `DATETIME` column, the two-section same-name probe, the regex engine differences on `\d`, the `PAIR` under `MEANS TRUE` probe, and the echo normalisations other than `TIME`.
- `Dictionary` is listed among the misread types by its declaration (`prelude.l4:840`), not by a run.
- The `AppForm` unique of a record or choice type being the unique a `TyApp` carries (A1 says to confirm it first).
- How an `ASSUME`d type appears in the resolved module: A1's reliance on a top-level `Assume` whose type is `TYPE` is read from `L4.Syntax` (lines 222-223 and 900), not run.
- That a value sent for a computed field is ignored is measured (§1.10) but pinned by no test: B1's echo omits computed fields.
- Whether the language admits a `TYPICALLY` on a field of an opaque type; A1's test covers it only if so.
- The corpus may hold a reachable collision, a parameterised input type or a type with no JSON form that the rough scan missed; the ASSUMED line of §2 covers it, and A1's acceptance item 4 is where it would show.
- The 19 canon goldens were not regenerated.
- MCP `evaluate`, the service's batch endpoint, Pydantic version 1, and Windows.
- The generator on today's tagged `oneOf` with the D16 flags: the review measured the union with default flags; C1 measures it with D16's.
- E1's exit codes against the other `l4 export` formats' (read, not run, and not read in full: only `jl4/app/Main.hs:195-222`, `CLI-SURFACE-SPEC.md` and `Schema.hs:32-42` were read).
- The cause of F5.

**Settled by A1, 2026-12-02** (measured on the branch; the bullets above stand as written for version 2):

- The unique on the name a record or a choice type is declared under is the one a `TyApp` naming it carries: yes, by the unit test `the unique on a record's or a choice type's name is the one a use of it carries` (and the red team's Q2 of §10 is answered by it).
- An `ASSUME T IS A TYPE` is a top-level `Assume` whose declared type is `TYPE`, found in a section too; both spellings of a type with no JSON form (a bodiless `DECLARE` and `ASSUME`) behave alike in the unit tests.
- `TYPICALLY` on a field of an opaque type: the checker refuses it (`check/typically-value-not-a-literal` for a term, `check/type-mismatch` for a literal), so there is no refusal test for it.
- The 19 canon goldens were regenerated: each gains `$defs` entries only (pure insertion, no line deleted), and they are one commit (`2ae4fee7d`) on the `legalese/commons` branch `rebless-json-schema-defs-at-pin`, which the pin of pull request legalese/l4-ide#910 named; it is `e98a80e7e` on commons `main` now, and the pin names `main` (`5c5fb2f5a`), `CANON-REGRESSION-CORPUS-SPEC.md` §4.4.

**Known, predating PR1, and not fixed by it:**

- `DECLARE Loop HAS next IS A Loop` gets a schema: one definition that refers to itself (a unit test pins it); no reader was asked whether such a value can exist.
- Eight goldens under `jl4/examples/not-ok/tc/tests/` (`enum-named-number`, `list-missing-cons`, `list-missing-empty`, `missing-ctor-with-args`, `missing-just`, `missing-nested-just`, `pattern-nested-maybe-partial`, `pattern-nested-multibranch-partial`) have no `.l4` beside them and no test runs them, so the count of 713 includes eight that are not run (705 are).
- An input of a function type is described as its return type (the `Fun` arm of `classify`, as in the `typeToJsonSchema` it replaced).
- **Q3, `jl4-schema`'s own output encoding (a gap of this pull request's, closed by the commit "jl4-schema: say any name in a refusal, whatever the locale", but not shown to be a repair).**
  `jl4/app/L4/Cli/Main.hs` (then `jl4/app/Main.hs`) sets UTF-8 as the locale encoding and on stdin, stdout and stderr, so that a refusal naming a `ß` or a `§` can be printed; `jl4/app/Schema.hs` printed its refusals with `hPutStrLn stderr` and read the module with `Text.readFile`, and set nothing.
  Measured on macOS 15 before the fix, with a file declaring `Straße` and refusing it as an input: under `LC_ALL=C`, `LANG=C`, `LC_ALL=POSIX`, `LC_ALL=en_US.UTF-8` and `LC_ALL=de_DE.ISO8859-1`, `jl4-schema` exits 3 and writes the same UTF-8 bytes for `Straße`; nothing fails and nothing prints `?`.
  So the failure the reviewer feared is not seen on macOS, with or without the fix.
  Linux is unmeasured.
  `jl4-schema` now sets the same four things as `l4`, and an `l4-cli-test` runs it under `LC_ALL=C` on that refusal; that test passes on macOS before the fix and after it, so it is not shown to guard the fix, and is the one to run on a Linux runner before anyone relies on it.
- **Two different opaque types of one declared name, both reached only under `MAYBE`, are not refused (the reviewer's edge, now measured).**
  D3 polices the keys of `$defs`, and a type with no JSON form has no `$defs` entry, so it checks nothing here.
  Probe, 2026-12-02: `alpha.l4` holds `DECLARE Widget` and `DECLARE Garage HAS w IS A MAYBE Widget`; `beta.l4` holds `ASSUME Widget IS A TYPE` and `DECLARE Depot HAS w IS A MAYBE Widget`; the entry file imports both and takes `g IS A Garage` and `d IS A Depot`.
  `jl4-schema` exits 0, and the schema has `$defs` entries `Garage` and `Depot` only, each with `w` written as `{"type": "null", "x-l4-opaque": "Widget"}`: the two `Widget`s are not told apart.
  Whether `x-l4-opaque`, which carries a name and not an identity, should refuse such a pair is not ruled and not built.

### 8.2 Where my reading may be wrong

- I read "the decoder" as `l4 batch`'s; the service's direct path is a second decoder with different answers, and agents reach the service, not `l4 batch` (§0); PR5 is where the two are brought together.
- D5 refuses a rule whose required input has no JSON form; a rule author may read that as the generator being broken rather than the rule being uncallable from JSON, so the message must say which.
- D8 treats a narrower schema as acceptable; a reader who validates with Pydantic and then sends dates in another spelling is refused, loudly.
- The doc page's silent list depends on the reader forwarding the model's dump or a computed field's value; a program that forwards the original text and sends only stored fields sees only the loud items.

### 8.3 Evidence

The evidence bundle is outside the repository; the lead holds its path.
Under `design/`: `b1`..`b8` (service bundles), `p/` (parameterised and `ASSUME` probes), `optional/` (the parameterised choice type), `rows/` (the 43 rows, `l4-verdicts.json`, `schema-fresh.json`, `schema-repaired.json`, the generated models, `harness.py`, `ajv-check.cjs`, the round-trip runs `pipe-*`), `never/` (never-valid renderings), `out/` (computed field and positional answer), `v2/g/` (version 2's collapsed renderings, the `TIME` rows, the three-reader comparison and the `DATETIME` models), `time/`, `lazy/`, `dangling.py` and `v2/scan.py` (the golden scans).
Under `review-rows/`: the review's module and rows, as B1's starting point.
The red team's probes are in its own directory, which the lead holds.

## 9. Meng's rulings, and the one call still open

**M1. A choice type with an alternative that carries data.** RULED 2026-12-02, option (b) ("Teach the decoder and service to read tagged objects"), source: AskUserQuestion, typed in this session, 2026-12-02 (the lead's session, relayed to the designer).
This was not the designer's recommendation, which was (a), narrowing the schema to what the decoder reads.
Consequences in this spec: D6 keeps the tagged `oneOf`; A3 is withdrawn; PR3 is the feature, designed in its own spec (§3.0 lists what it must settle and the documents it must change); B1 and B2 carry `payload-alternatives-await-pr3` until it lands.

**M2. How a reader gets the schema generator.** RULED 2026-12-02, option (c), an `l4` subcommand that calls the same generator, source: AskUserQuestion, typed in this session, 2026-12-02 (the lead's session, relayed to the designer).
Consequences: D14; slice E1 (`l4 export json-schema`, and `jl4-schema` removed, a visible change labelled NOT RULED there).

**M3. The service's schema, which is the one agents receive.** RULED 2026-12-02, option (b): file the findings now and fix them in a separate pull request with a service-side row differential, source: AskUserQuestion, typed in this session, 2026-12-02 (the lead's session, relayed to the designer).
Consequences: D10; §7 (filed 2026-12-01T20:15Z: #1124 to #1129); PR5; C2's section 2 stands until PR5 lands.

**M4. The `CLAUDE.md` correction in PR1.** ANSWERED 2026-12-02, option (a), as the lead relayed the owner's word ("Go ahead with M4 as you said"); it is applied, in its own commit on the PR1 branch, and the same over-claim in `jl4/examples/canon/README.md` (two sentences) and the header comment of `etc/sync-canon.mjs` is corrected with it.
The evidence and options below are as they were when the question was open.
Evidence: `CLAUDE.md:205-206` says the `Canon Mirror` job fails when mirror and canon disagree; `etc/sync-canon.mjs:341-352` makes a differing golden non-fatal, and the job runs exactly `--check` (`pr-checks.yml:322`).
`CLAUDE.md`'s own header asks that a stale entry be fixed in the same pull request as the work that revealed it; Meng's standing instructions make any `CLAUDE.md` edit his call.
Options: (a) land the one-sentence replacement of A1 in PR1; (b) land it in its own pull request; (c) leave it.
Recommendation: (a).

## 10. What review changed

Version 2, 2026-12-01, answering the independent red team's findings (`scratchpad/redteam/findings.md`, held by the lead).
Each line: id, verdict, what changed and where, and why.

- **R1.** ACCEPTED. §0 gains "What slice 1 does not reach"; M3 is rewritten around it, and its recommendation moves from filing and fixing later to fixing the service's schema before the doc page ships, because the commission is for an agent stack and agents read the service's schema; M1's options are re-ranked so that the recommendation is the top-ranked option, (b) being a feature rather than a truer schema; C2 gains section 2 (generate from `jl4-schema`, not `openapi.json` or MCP schemas); F3 names `openapi.json`; D10 points at §0. Why: agents receive `FunctionSchema`'s output (`McpServer.hs:291`, `:315`; `Application.hs:360`), and `L4.JsonSchema`'s only importers are `Schema.hs`, `tests/Main.hs` and `SchemaBuiltinNameSpec.hs` (grep, re-run).
- **R2.** ACCEPTED. D5 replaced: opaque and `ASSUME`d types have no JSON form and are collapsed or refused; any other undeclared name, type variables included, is refused; A1's collect step and unit tests changed; F7 added. Why: every JSON value of either type is refused by `l4 batch` (§1.11, reproduced by the lead).
- **R3.** ACCEPTED, and measured further. D5 and D6 now collapse "no value is valid" where used (`MAYBE` to `{"type": "null"}`, `LIST OF` to `maxItems: 0`, anything else refused, defaulted fields included); the `Any` silent item is dropped from C2; C1's post-check becomes a passing check with a negative control. Why: §1.11 measured the collapsed forms through the generator (no `Any`, exit 0, nothing on stderr) and against `l4 batch` and ajv; Q3 answered (`list[Any] = Field(..., max_length=0)`). (Superseded for choice types by M1's ruling, below: A3 is withdrawn and D6 keeps the tagged form.)
- **R4.** ACCEPTED. D7 forbids `\d`, `\s`, `\w` and lookaround; A4 uses the §1.12 candidate; B1 gains the non-ASCII, U+FEFF, tab and no-break-space rows; B2 gains `time-other-spaces`. Why: §1.12, the candidate measured equal in ajv and Pydantic on 20 rows and narrower than `l4 batch` on two.
- **R5.** ACCEPTED. D13 says CI checks as ajv reads; C2 section 7 says Pydantic agreement comes only from C1 with its last run date; C1's expected list comes from Pydantic's own run; `ajv-formats` pinned at 3.0.1 and re-measured (§1.4); D16 adds `datetime`. Why: §1.4, `AwareDatetime` measured accepting a JSON number until `datetime` is strict.
- **R6.** ACCEPTED. §3.0: A1 and A2 are one pull request, reverted together; A2's acceptance reads `--check`'s output for `DIFFERING goldens`; A2 no longer waits for M1; PR1 carries the `CLAUDE.md` §3.1 correction (gated as M4). Why: `etc/sync-canon.mjs:341-352` (read); the reachability scan re-run, with the `ofek` names confirmed never to share a closure (§2 ASSUMED).
- **R7.** ACCEPTED. D4 covers a builtin applied to arguments other than `LIST OF` and `MAYBE`; A1's unit tests add `EITHER NUMBER STRING`. Why: `eitherUnique`, `Environment.hs:987` and `:1112` (read).
- **R8.** ACCEPTED. A1 adds a parameter-free `Optional`/`maybe` fixture asserting `required == ["o", "w"]`; D4, §1.8, C2 and F5 list `SET` and `Dictionary`. Why: `42` and the tagged object accepted for `Optional NUMBER`, and `SET OF NUMBER` misread, both re-run (§1.8); `Dictionary` by declaration only.
- **R9.** ACCEPTED. A1 adds dated notes to `eval-robustness.md:21-22, 41, 53, 108-110`, `JSON-SCHEMA-CLI-SPEC.md:36-40` and a reader-facing rewrite of `DECLARE.md:210-214`; A3 adds notes to `JSON-SCHEMA-CLI-SPEC.md:116-148` and `eval-robustness.md:100`; §1.9's claim about `doc/` corrected. Why: each line read; `eval-robustness.md:100` found while checking A3's corpus edit. (Superseded for choice types by M1's ruling, below: A3 is withdrawn and D6 keeps the tagged form.)
- **R10.** ACCEPTED. B1's export is `JSONENCODE v`, with an `echo` column and a test step comparing it; §1.5 scopes "decoding is forced" to the types measured. Why: `JSONENCODE` measured echoing a normalised value (`"10:30"` to `"10:30:00"`); the red team's `PAIR` probe.
- **R11.** ACCEPTED. D7 states the cost; C2 section 5 says a `TIME` arrives as text. Why: §1.12 (red team's generator run).
- **R12.** ACCEPTED. `defKey` replaced by D19's three steps with a `Map Unique Text` over the reachable set; D19 now lists what the walker still has to change (the service's text lookup, the mixed `SchemaContext`). Why: a function of one declaration cannot see collisions.
- **R13.** ACCEPTED. §1.10 adds the ignored computed value (re-measured: status success); C2's silent list gains it; hard presumption moves to the loud group; B1 gains a `total` row on which all three readers accept (measured in the three-reader run), so it is an agreement, not an exception; B1's echo omits computed fields, so CI cannot pin that the value is ignored, and C2's claim rests on §1.10's run. Why: §1.10.
- **N1.** ACCEPTED. D2 escapes `%` and `#`; A1 adds a unit test. Why: the red team's `gen/pct3` (not re-run).
- **N2.** ACCEPTED. §1.1 says the binaries were built from `20c959716`. Why: `git diff --stat 20c959716 cc6019c99` on `*.hs`, `*.cabal` and `jl4-core/libraries` is empty (re-run).
- **N3.** ACCEPTED. `TYPICALLY.md:326` for the `OTHERWISE` behaviour and `:323-325` for the refusal; L7 cited as 336-346; A3's insertion point "after line 346". Why: lines read. (Superseded for choice types by M1's ruling, below: A3 is withdrawn and D6 keeps the tagged form.)
- **N4.** ACCEPTED. §1.2 says two builders plus `declaresFromModule` in the unit tests; A1 leaves `declaresFromModule` untouched. Why: `SchemaBuiltinNameSpec.hs:143-163` read.
- **N5.** ACCEPTED. B1 step 0 lifts `schemaGenerator` to a top-level helper. Why: it is a local `let` at `tests-cli/Main.hs:5646-5661`.
- **N6.** ACCEPTED. C2's acceptance names the page file for `check-retired-terms`. Why: `pr-checks.yml:415` sweeps only tutorials, courses and skills.
- **N7.** ACCEPTED. B2 pins exact versions and names the four transitive packages; the "two weeks old" phrase removed, as it is no rule of this repository. Why: the red team's grep; the lockfile I installed from.
- **N8.** MODIFIED. D3 still refuses, but its message names the `§` section path beside the file name; the section-qualified key the red team suggests for one file is left to the identity spec. Why: keeping one rule for one file and many files keeps D19's key step simple until identity is decided.
- **N9.** ACCEPTED. §1.4 and B1's rows carry `UTC` with and without a space. Why: `Machine.hs:9599-9603` (red team's run).
- **N10.** ACCEPTED. C2 section 4 treats a generator warning as a failure; C1's `run.sh` fails on stderr output. Why: `DanglingRefWarning` and the empty-`enum` `UserWarning` (red team); the version 2 renderings produce none (measured).
- **N11.** ACCEPTED. §1.9 and M2 state that every release already builds `jl4-schema`, so M2(b) costs a copy line per platform. Why: `jl4/jl4.cabal:200-201` and `main-tag.yml:96`, `:181` read.
- **N12.** ACCEPTED. §4 and A1 item 6 say which slice each of 29 and 27 counts.
- **N13.** ACCEPTED as checked; no change.
- **Q1.** Answered in §1.5: the 43-row table stands on my run alone.
- **Q2.** Not answered by a run; A1's first unit test settles it (§8.1).
- **Q3.** Answered by measurement in §1.11.
- **Not from the red team:** the `{}`-on-`MAYBE` disagreement (`empty-object-is-not-known`) was found while measuring R3. The first draft of version 2 also edited `ok/export-schema-shapes.l4` to add `Dot`; that edit is withdrawn with A3.

**Meng's rulings, 2026-12-02** (source: AskUserQuestion, typed in this session, 2026-12-02 (the lead's session, relayed to the designer)), and what they changed in version 2:

- **M1 = (b).** D6 rewritten (RULED: the tagged `oneOf` stays); D5 no longer covers choice types; A3 withdrawn; §3.0 gains PR3 (to be designed in its own spec), what it must settle, and the documents that record the old ruling; B1 splits into `vehicle.l4` and `payload.l4`, B2 gains `payload-alternatives-await-pr3`; C1 and C2's payload statements are interim; §4 loses the A3 rows. This reverses the red team's R3 for choice types (its correction assumed M1 (a)), and keeps R3 for opaque and `ASSUME`d types.
- **M2 = (c).** D14 RULED; the distribution slice becomes E1 (`l4 export json-schema`, placed by `CLI-SURFACE-SPEC.md` C1-C5; `jl4-schema` removed, labelled a visible NOT RULED change); C1, C2, B1 and §5 name the subcommand; the doc page becomes `doc/exports/json-schema.md`.
- **M3 = (b).** D10 RULED; §7 says the findings are being filed, drops "not filed", and leaves F7's filing to the lead; PR5 added to §3.0; C2's section 2 points at PR5; the designer's earlier warning to the lead (in a message, not in this file) that pushing the spec would publish unfiled findings no longer applies.

**Implementation of A1 and its independent review, 2026-12-02** (nothing below changes a ruling; each line is what the built code does or what the review found):

- A1 is built; the unit tests and the 21 goldens of §4 agree with this file's lists.
- The review found nine points, C1 to C9, all applied as new commits on the branch: a type is named by its declaration and not by the spelling of a use (C1); `SchemaRefusal` has a kind, so a generator bug is exit 4 and never a golden (C2); the dangling-reference decoder is strict about a raw `%`, `#`, `/` and `~` (C3); the D4 tests assert the reason, and `Dictionary` is in them (C4); the D3 message decodes the file name's URI (C5); tests for records that contain themselves and for exit 3 from the command line (C6); dated notes in `eval-robustness.md` (C7) and `DECLARE.md` (C8); and this section, §1.7, §2, §7 and §8.1 (C9).
- Q1 (the review's) is recorded as ASSUMED in §2; Q2, Q4 and Q5 are in §8.1 as known and not fixed.
- The F4 misattribution of §1.7 and §7 is corrected, and the filing numbers are in §7.
- `CLAUDE.md` section 3.1 and two other places said the `Canon Mirror` job fails when a golden differs; it fails when a source differs or any file is missing or extra (goldens included), and does not fail when a golden merely differs. The owner approved the correction (M4) on 2026-12-02, as the lead reported, and it is in its own commit.
