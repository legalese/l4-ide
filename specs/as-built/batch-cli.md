# `l4 batch`: one export, many input rows (as built)

As built on `main` by this PR.
Source spec: `specs/todo/BATCH-PROCESSING-SPEC.md`, which `main` already has (on `unstable` the same file is `specs/done/BATCH-PROCESSING-SPEC.md`).
Differences from the source spec: the CLI is `l4 batch FILE --inputs PATH`, not `jl4-cli --batch BATCH_FILE L4FILE`; the default output is NDJSON, not "same format as input"; `--parallel`, `--verbose`, `--simple` and `--trace` are not built; with several exports and no `@export default`, the first export is used instead of reporting an error; CSV dates stay strings; `--validate-only` reads each value by the declared type, as evaluation does, and does not warn about extra fields; a failing row carries `diagnostics` (or `errors`), not an `error` field, and no aggregated error summary is printed.
The work came from `unstable`; this page describes only what `main` has.
Line numbers are in this PR's tree, on `main` at `a80bc4d86`.

Source: PR #47 (`tier2/batch-processing`; branch commits `582b956c6`, `291cd0051`; batch merge `eeb432e7d`, landed on unstable through #77), for the third commit of this PR, #625 (`0af1211a7` on unstable), which makes `l4 batch` read each value by the type its input declares, and for the tests, fixtures and `doc/` text of the fourth, #632 (merge `3fa87dee6` on unstable), with the blank-cell reading of the ruling T3c adapted to `main` (see below), and, for the fourth commit's CSV reader, unstable's `csvRows` (a ruling, below), and #635 (`af06ea470` on unstable) for a CSV cell for a choice or a date, and #646 (`78f1268af` on unstable) for the line named in a CSV error, the unclosed quote, and the synonym inputs, and, for the exact quoting of a row in the wrapper, #51 and #632 (`cli-quoting.md`).
The `batch` verb existed before #47 (`74efdc5d7`, 2026-04-12), and `main` already had it; #47 completed it: output formats, `--output`, `--continue-on-error`, `--validate-only`, CSV type inference, and runtime exceptions counted as row failures.
Spec history: `BATCH-PROCESSING-SPEC.md` was added as `doc/todo/…` by `18215e82d` (2025-12-12), moved to `specs/todo/` by `09fbfd41f` (smucclaw/l4-ide#730), and on unstable moved to `specs/done/` by `b4469830a` (PR #85), whose status line names PR #47.
`specs/todo/batch-json-output.md` (moved to `done/` on unstable by `ba95f0cdc`, "#46") specifies the JSON encoding of result values, which predates #47; it is not this PR's spec.
On `main` both files are under `specs/todo/`.

## What it does

`l4 batch FILE --inputs ROWS` type-checks FILE once, picks one `@export` function, and evaluates it once per input row from a JSON, YAML or CSV file (or stdin).
Each row yields a result envelope; by default the envelopes stream out as NDJSON, one line per row, as each row completes.

## Where it lives

- `jl4/app/L4/Cli/Batch.hs`; wired as the `batch` command at `jl4/app/Main.hs:91-97` and dispatched at `:159`.
- Options: `BatchOptions` and `batchOptionsParser`; `OutputFormat` = `FmtNdjson | FmtJson | FmtCsv | FmtYaml`.
- Driver: `batchCmd`; row loops `streamRows` and `bufferRows`; per-row `processRow`, whose first clause answers a refused CSV record.
- Input: `BatchRow` and `RowSource`, `parseBatchInput`, `declareInputs` with `declaredInputs`, `expandSynonyms`, `throughMaybe`, `typeSynonyms`, `moduleDeclares`, `allDependencies`, `jsonNumber` and `jsonBool`, the CSV reader `CsvRow` and `csvRows` with `unclosedQuote`, and `inferCsvCell`.
- `jl4-core/src/L4/EvaluateLazy/Machine.hs:1564-1593`: `expandTypeSynonyms` and `substituteTypeParams`, which `jsonValueToWHNFTyped` (`:1384-1546`) calls for a type and for each record field, so that a synonym decodes as what it stands for (#646).
- Validation: `validateRow`, `primKind`, `unwrapMaybe`.
- Output: `writeBuffered`, `encodeJsonArray`, `encodeCsv`, `orderedEnvCols`, `flattenEnvelope`.
- Wrapper generation: `generateBatchWrapper` and helpers; the row's JSON is quoted into the wrapper by `escapeAsL4String`, which `cli-quoting.md` describes; entrypoint choice `findExportFunction`.

## Behaviour and rules

Options: `--inputs/-i PATH` (`-` = stdin), `--input-format json|yaml|csv` (else inferred from `.json`, `.yaml`, `.yml`, `.csv`), `--entrypoint/-e NAME`, `--format/--output-format/-f ndjson|jsonl|json|csv|yaml|yml` (default `ndjson`), `--output/-o FILE`, `--continue-on-error/-c`, `--validate-only`, and the shared `--fixed-now`.
Input: a JSON or YAML array gives one row per element, and any other single value is one row; CSV needs a header row, and is read record by record by `csvRows` (below), not by cassava's `decodeByName`.
CSV reading (`csvRows`, `CsvRow`): the file is read record by record, not by cassava's `decodeByName`, which drops every record that parses to one empty field and so dropped both a blank line and a line holding only `""`.
A UTF-8 byte-order mark before the header is skipped; it used to become part of the first column's name, so that input was missing from every row.
A blank line, and an unquoted line of only spaces or tabs, is not a record, in a one-column file too; a quoted `""` or `"   "` is a record whose one cell is blank, so absent.
A record with fewer or more cells than the header is refused, naming its line (`Line 3 has 2 cells, but the header has 3, so the row is refused: …`): the row is `RefusedRow`, with the cells it had under the header's names, typed by how they look, as its `input` (a cell beyond the header's width has no name and is dropped), status `error` (`invalid` under `--validate-only`), no output, and it counts as a failure like any other.
Line numbers count physical lines, so a quoted cell that holds a line break moves the next record's number.
Ruled by Meng on 2026-10-13 (recorded for unstable in `legalese/l4-ide#653`): the refusal of a ragged record stands, and in a one-column file an unquoted line of only spaces or tabs is a blank line and not a case; to give an empty value, write `""`, which is a record whose cell is blank, so absent.
Ruled 2026-10-12: that a cell of spaces and a quoted `""` are blank, and that `l4 batch` takes `csvRows` whole.
The byte-order mark skip is a plain bugfix and needed no ruling.
Typing (`parseBatchInput`, `declareInputs`): a CSV cell is read as text, except that a blank one is left out of the case; every case is then typed against the export's inputs, whichever file it came from.
A blank CSV cell (empty, spaces only, or a quoted `""`) is absent, exactly as if its column were missing from the file, for every type of input.
This is ruling T3c, `specs/todo/TYPICALLY-ONE-BEHAVIOUR-SPEC.md:313` on `unstable` at `f48a0ed75`: "In `l4 batch` CSV input, an empty cell is absent, not `null`", RULED 2026-10-02.
T3c says "empty"; that a cell of only spaces and a quoted `""` are blank too was ruled on 2026-10-12, together with taking unstable's `csvRows` whole.
An input that has to be given is then reported as `Missing required field '<p>' in JSON object` (status `error`; `--validate-only` says `Missing required field: '<p>'`), and a `MAYBE` input is `NOTHING`.
A NUMBER or BOOLEAN input (a `MAYBE` one too) given as text is read as the number or boolean the text spells, with aeson's JSON number grammar and `true`/`false` in any case, so `"25"` in a JSON file and a `25` cell in a CSV file both arrive as the number 25; text that does not spell one is left alone, so the decode error names that value.
An input declared through a synonym without a type parameter (`DECLARE Year IS A NUMBER`) is read as the type the synonym stands for, by the CSV cell reader, the JSON decoder and `--validate-only` alike, and so is a synonym for a `MAYBE` (#646): text that does not spell a number is refused as it is for a plain NUMBER, and a case is `valid` exactly when a run accepts it.
A synonym that takes a type parameter (`DECLARE Optional OF a IS A MAYBE a`, used as `Optional OF NUMBER`) is not covered by this: see Limits.
A STRING input keeps a non-blank CSV cell as the text written, so `123456`, `018956`, `1.50` and `1e3` arrive as the codes they are; a JSON or YAML number sent for a STRING input stays an error, because those files already say which values are strings.
Every other declared input keeps a non-blank CSV cell as the text written (#635): a choice named `True` receives the name and not a boolean, and a `DATE` receives `20261013` as text, so the decoder reports it as a bad date.
Only a column that no input declares, and an input whose type the export does not give, is typed by content (`inferCsvCell`): `true`/`false` in any case become booleans, a cell containing `e` or `E` stays a string, and otherwise aeson's JSON number grammar decides, so `42` and `3.5` become numbers while `007`, `1,000` and `+5` stay strings.
A JSON or YAML value for an input of another type is left alone.
The typed case is what validation, the generated wrapper and the echoed `input` all see (`:374`).
Entrypoint: `--entrypoint` names the export exactly; else the `@export default` function; else the first export; else the error `no @export functions found in module`.
Parameters: the export's GIVENs become call arguments.
Evaluation pipeline, read in code: the checked module goes through `filterIdeDirectives` (dropping every `#EVAL`/`#ASSERT`) and is re-emitted as source by `prettyLayout` (`:218-219`).
A string literal in that printed source has its line breaks, tabs and carriage returns written as escapes (`escapeSourceStringLiteral`, `jl4-core/src/L4/Print.hs:1017-1022`, used at `:701`), because a raw newline would become a layout line break that takes the body's indentation (smucclaw/l4-ide#1028, from #595).
Per row, a generated wrapper is appended to that text: `DECLARE InputArgs HAS …`, a `decodeArgs` function using `JSONDECODE`, `DECIDE inputJson IS "<row JSON>"`, and one `#EVAL` of `CONSIDER decodeArgs inputJson` applying the export.
The combined text is registered as the virtual file `<FILE>.batch<N>.l4`, next to FILE, and evaluated with `Rules.EvaluateLazy` in a fresh one-shot build (`processRow`).
Envelope (evaluate mode): `{input, output, status, diagnostics}`; `output` is the array of directive results, e.g. `[{"result":20,"trace":null}]`.
The status is `error` if the wrapper failed to check (then `output` is `null`) or any directive raised an evaluation exception other than a refusal, else `refused` if a directive refused (the reason under the result's `refused` and in `diagnostics`; `specs/as-built/refuse.md`), else `success` (`processRow`).
Envelope (`--validate-only`, no evaluation): `{input, status: valid|invalid, errors}`.
Validation gives the typed case to the wrapper's own `decodeArgs`, so a case is `valid` exactly when a run gets past its facts, whatever their types; the rules are checked and loaded once for all the cases (`caseReader`).
A case it refuses is reported by the name of the input where the export's schema shows what is wrong (`validateRow`), and otherwise in the words of the run.
Failure and exit: a row with status `error` or `invalid` is a failure, and so is a refused CSV record (below); a row with status `refused` is not; without `-c` the run stops after emitting a failing row; with `-c` every row is processed; the exit code is 1 if any row failed, else 0.
Output: NDJSON is written and flushed row by row without keeping the list of envelopes; `json` is an array with one compact envelope per line; `yaml` is a YAML sequence; `csv` has sorted `input_<field>` columns, then `output`, `status`, `errors`, `diagnostics` where present, with compound cells encoded as compact JSON.

## Diagnostics

Fatal errors, printed to stdout (not stderr) before any row, with exit code 1: `Error: --input-format is required when the extension can't be inferred (e.g. reading from stdin)`, `Error: failed to parse inputs: <parser message>`, `Error: type checking failed` (after the check diagnostics), `Error: no @export function named '<n>' found`, `Error: no @export functions found in module`.
An unknown `--format` is rejected by the option parser: `Invalid output format: <x> (expected ndjson|json|csv|yaml)`; an unknown `--input-format` surfaces as `Error: failed to parse inputs: Unsupported format: <x>`.
Validation messages (`:387-415`): `Missing required field: '<p>'`, `Field '<p>' is null but required`, `Type mismatch for field '<p>': expected <KIND>, got <KIND>`, each followed by ` (<@desc text>)` when the parameter has one; and `Input record is not a JSON object: <kind>`.

## Tests and fixtures that pin it

- From #47: `jl4/tests-cli/Main.hs:622-710` (NDJSON default, CSV cells typed by declared type, `--format json`, `--format csv`, `--output`, stop-on-error, `--continue-on-error`, `--validate-only`, an exponent cell kept as a string, `MAYBE` validation at `:912`); the case at `:901`, a line break and a tab inside a string literal, is #595's, and the nested `describe "reads a value by the type its input declares"` at `:999-1149` is #625's, with #635's, #632's and #646's cases added to it.
- From #625 (`:807-863`): text for a NUMBER or BOOLEAN input is read as a number or boolean in JSON and in YAML and passes `--validate-only`; a CSV cell for a STRING input keeps the text written (`123456`, `018956`, `1.50`, `1e3`); a JSON number for a STRING input is still an error; text that is not a number is left alone, so the error names it.
- From #635 (`:865-896`): a CSV cell for a choice input is the name written (`True`), also for a `MAYBE` choice with a blank cell left out; a cell for a `DATE` input is text, so `20261013` is reported as a bad date; a synonym of NUMBER or BOOLEAN is still read as one (a pin, not a regression test) (fixtures `batch-declared-text.l4`, `batch-declared-text-answers.csv`, `-optional.csv`, `-dates.csv`, `-synonyms.csv`).
- From #632, as adapted to `main`:
  - `:898-910` a `MAYBE` NUMBER input given as text is read as the number it spells, and text that is not one is an error that names it (fixture `batch-maybe-text.json`);
  - `:712-726` a CSV cell in a column no input declares is typed by how it looks, and `1E5` stays text (fixture `batch-undeclared-column.csv`; this is the one test that reaches `inferCsvCell`, so the two tests before it, `:629` and `:701`, are renamed for what they do: they read by the declared type);
  - `:959-977` the step `l4 trace` prints for a string literal holds a backslash and an `n`, where `main` broke it across lines (fixture `evaltrace-line-break.l4`);
  - `jl4-service/test/IntegrationSpec.hs:987-1008` the same for the `exampleCode` of the reasoning tree, and that `explanation` keeps the line break (`lineBreakJL4` in `jl4-service/test/TestData.hs`).
- Written for this PR's reading of T3c: `:728-771` a blank CSV cell is absent, for a required STRING input (`Missing required field 'code'`), a `MAYBE` STRING input (`NOTHING`) and a required NUMBER input, and `--validate-only` says `Missing required field: 'income'` (fixtures `batch-blank.l4`, `batch-blank.csv`, `batch-blank-income.csv`); and `:643-649` a cases file holding one object is one case (`batch-single-object.json`).
- Written for the ruled CSV reader, `describe "the CSV reader"` at `:773-855`: a one-column file with `alice`, `""`, `bob` is three cases and the `""` case is missing its input (`batch-onecol.l4`, `batch-onecol.csv`); a line of spaces, and a blank line, is not a case (`batch-onecol-spaces.csv`); a byte-order mark is not part of the first column's name (`batch-bom.csv`); a record with too few or too many cells is refused naming its line, with the sentence that says what would otherwise have happened, in `--validate-only` too (`batch-ragged.csv`); and CRLF line ends with a quoted cell holding a line break are read as before (`batch-crlf.csv`, a no-change pin).
- From #646 (port): `:1104-1149` an input declared through a synonym without a type parameter (`DECLARE Year IS A NUMBER`, a BOOLEAN, a `MAYBE`) is refused or accepted exactly as the plain type is, in JSON and in CSV, under `--validate-only` and in a run, and a case is `valid` exactly when it is accepted (fixture `batch-synonym.l4` with plain controls, `batch-synonym-year.{json,csv}`, `batch-synonym-flag.{json,csv}`); `:857-899` a CSV file that cannot be read names its line, an empty file says it is empty, and a quote that opens a cell and is never closed is refused at its line in five shapes, with the control of a cell that closes at the end of the file (fixtures `batch-csv-bad-quote.csv`, `batch-csv-empty.csv`, `batch-csv-open-quote-{eof,mid,crlf,doubled,header}.csv`, `batch-csv-quote-closes-at-eof.csv`).
- `describe "--validate-only calls a case valid when a run can read it"`: a mistake inside a record, a list or a choice, a wrong date and a synonym with a type parameter are `invalid`, as a run refuses them, and a case on which only the rule fails is `valid` (fixtures `batch-facts.l4`, `batch-facts.json`, `batch-facts-members.json`, `batch-facts-share.json`).
- From #595: `jl4-core/test/PrintRoundtripSpec.hs:27` (a string with a line break and a tab prints with its escapes and re-parses) and the fixtures `jl4/tests-cli/fixtures/batch-string-line-break.l4` and `.json`.
- Fixtures (#47): `jl4/tests-cli/fixtures/batch-elig.l4`, `batch-data.json`, `batch-data.csv`, `batch-mixed.json`, `batch-code.l4`, `batch-exponent.csv`, `batch-maybe.l4`, `batch-maybe-bad.json`.
- Fixtures (#625): `jl4/tests-cli/fixtures/batch-declared-strings.json`, `batch-declared-strings.yaml`, `batch-declared-string-cells.csv`, `batch-declared-bad-number.json`, `batch-declared-number-for-string.json`.
- Other `l4 batch` tests on `main` are not part of this change: the printer-bracket and grouping cases `describe "l4 batch keeps the grouping the rule wrote"` and `describe "l4 batch agrees with l4 run"` (`jl4/tests-cli/Main.hs:1257` and `:1276`).
- Run against `main`'s own `l4` (`L4_BIN`), `main` at `a80bc4d86`, 56 of the 115 tests in that file fail (0 fail against the `l4` built from this branch).
  Most of them fail because `main` has no `--format`, `--output`, `--continue-on-error` or `--validate-only`, and the new cases pass `--continue-on-error`; that says nothing about the behaviour.
  The ones that fail for the behaviour itself, with only options `main` has, are the single-object case (`:643-649`), the string-literal step in `l4 trace` (`:1151-1169`), the line-break case (`:901`), and the unreadable-file and unclosed-quote cases (`:857-899`), which use no option `main` lacks.
  The other behaviours were each measured by hand with `main`'s own options, as listed under "What changes against `main`".
- Run against the `l4` built from this branch before #646, 11 of the 78 fail (measured when the file had 78 tests): the two cases of an unreadable CSV file, the five shapes of an unclosed quote, and four of the synonym cases (the control of a cell that closes at the end of the file passes there, as its comment says).

## Limits and known defects

- A CSV cell in a column that no input declares, or for an input whose type the export does not give, is typed by its content (`inferCsvCell`); the undeclared-column case is pinned by `:712-726`.
- A CSV file cannot carry empty text, or text of only spaces, as a value, because a blank cell is absent (ruled 2026-10-12); to give an input that value, use a JSON or YAML file.
- A CSV file must be UTF-8. In the default streaming output, rows before the first bad byte still run and print; then a Latin-1 file stops the command with the runtime's `Cannot decode byte` message and a backtrace, exit 1, and no `Error:` line (`main` too).
- A synonym that takes a type parameter (`DECLARE Optional OF a IS A MAYBE a`, used as `GIVEN y IS AN Optional OF NUMBER`) is expanded by the JSON decoder, and not by the CSV cell reader or by the checks `--validate-only` makes itself, so the CSV reader can disagree with the other two.
  Measured at this head: in a run, the CSV cell `2020` and the JSON text `"2020"` are refused (`Expected JSON number but got: String "2020"`), where a plain `MAYBE NUMBER` reads both as 2020; `--validate-only` used to call `"abc"` and `true` valid, which a run refuses, and `{}` invalid (`Missing required field: 'y'`), which a run answers with 0.
  Since legalese/l4-ide#1485 a row that passes its own checks is also decoded by the run's decoder, and on `"abc"`, `true`, `{}`, `2020` and `"2020"` it agrees with the run (measured 2026-12-29).
  The JSON number 2020, `"abc"`, `true` and `{}` give the right answers in a run.
  A synonym without a type parameter is right throughout.
  Expanding such a synonym in the cell reader is for unstable first; it is not done here.
- A line of empty cells, such as `,,`, is a case with nothing given: if any input has to be given it is an `error` row, and without `--continue-on-error` the run stops there.
- The message that refuses a record of the wrong length says what the reader would otherwise have done: "a cell missing from a short row would otherwise be read as left out (NOTHING for a `MAYBE` input, a missing field for any other), and a long row's extra cells would be dropped".
  Unstable's message says "would otherwise take its default" instead, because unstable has `TYPICALLY` defaults and `main` has none; the wording is changed here because the unstable sentence would be false on `main`, and the rest of the message ("Line 3 has 2 cells, but the header has 3, so the row is refused") is the same.
  Pinned in `describe "the CSV reader"`.
- `--validate-only`'s own checks judge NUMBER, BOOLEAN and STRING inputs (and a `MAYBE` of one), `EITHER` inputs and choice types only; a row that passes them is then decoded as the run decodes it, so it is `valid` only when the run would get past its inputs (legalese/l4-ide#1485).
  For any other type, such as a DATE, a list or a record, those checks let whatever is given pass and the decoder judges it: with an `@export` taking a DATE, the case `2024-01-15` is `valid` and `not a date` is `invalid` (`Could not parse date string 'not a date'`, the run's own sentence).
  Validation evaluates none of the file's own directives and none of its imports'; a directive that fails fails the run and not the validation, so a case can be `valid` where the run says `error` for that reason alone.
- An `@export` whose input is an enum, a record or a list of one may fail to batch when the file declares another type of the same name in a different section, depending on where the sections fall.
  The wrapper is appended after the printed module (`filteredSource <> wrapperCode`, `processRow`), so it is written inside the file's last section, and the input type's name is looked up from there (the same placement as L6 in `TYPICALLY-ONE-BEHAVIOUR-SPEC.md`).
  The failure is loud: the exit status is 1, and without `--continue-on-error` the run stops at the first row, so two cases give one line.
  The cause is read in code and not traced, only the arrangements below were measured, and nobody has ruled whether it should be fixed or documented, so this is a recorded limit (2026-12-04), not a decision.
  The measurements are on an unstable-line binary and not on `main`; `main`'s `Batch.hs` builds the wrapper the same way (`combinedProgram = filteredSource <> wrapperCode`, read and not run).
  Measured 2026-12-04 on an `l4` built that day (`dev`), with two cases per run and the same file under `l4 run` answering each time:
  - `Colour` declared above the first `§` heading, and a later `§` section that declares `Colour` again and is the file's last section: every row `error` with `check/type-mismatch`; the same with a `Person` record, and with `LIST OF Colour`.
  - The same file with one more section after the redeclaring one, declaring another type name: both rows succeed.
  - `Colour` declared in an early section and again in the section that holds the export, with nothing after it: both rows succeed; with one more section after it, declaring another type name: every row `error` with `check/ambiguous-type`.
  - Any of the failing files with one of the two types renamed: both rows succeed.
- A module that contains an inert string (a bare quoted string in a boolean expression, such as `a AND "and also" AND TRUE`) cannot be batched: the printed module does not re-parse, and every row has status `error` with the parser's message (loud, exit 1).
  `main` does the same, so this PR neither adds nor fixes it.
- An `@export` whose `MAYBE` input is followed by another input cannot be batched: the generated wrapper has an indentation error, and every row has status `error` (loud, exit 1; `main` too).
  Put the `MAYBE` input last.
- Every row re-parses and re-type-checks the whole printed module in a new one-shot build (read in code; cost not measured).
- Correctness rests on `prettyLayout` reproducing the module's meaning; the printed text is the program that runs.
- Fatal errors go to stdout, not stderr, as one line starting `Error:` (a cases file or rules file that does not exist is the exception: the operating system's message goes to stderr).
- The wrapper adds the top-level names `InputArgs`, `decodeArgs` and `inputJson`; a module that already defines one was not probed.

## What changes against `main`

Every item below was measured with the `l4` built from plain `main` (`00298eb60`) and the one built from this PR, on the cases named; the tests that pin them are listed above, and each of them fails on `main`'s `l4` except where the item says otherwise.

**Reading by declared type, which restores what the first commit broke.**
`main`'s own `l4 batch` coerced string values to the declared NUMBER/BOOLEAN types on every input row (`coerceInputTypes`, `f6ebc282e`).
This PR's first commit (#47) replaced that with typing by cell content, which broke two inputs that work on `main`: a JSON or YAML row with `"age": "25"` for a NUMBER input, and a digits-only CSV cell such as `123456` for a STRING input.
The third commit (#625) reads each value by the type its input declares instead (`declareInputs`), which restores both and also covers `MAYBE` inputs and YAML.
That reading still typed a CSV cell for a choice or a `DATE` by how it looked, which broke a third input that works on `main`; #635 (commit 10) keeps those cells as text.
With `batch-declared-text.l4`: the cells `True` and `False` for a choice input answer `"yes"` and `"no"` on `main`, were errors in this PR before #635 (the cell had become the boolean), and answer `"yes"` and `"no"` now.
`batch-elig.l4` with the row `{"age":"25","income":"50000","hasViolations":"false"}` answers `true` with status `success` in both, and `batch-code.l4` with the CSV cells `123456` and `018956` returns them unchanged in both.

**What differs from `main`, all of it deliberate:**

1. **The run stops at the first failing row** unless `--continue-on-error` is given; `main` processed every row and has no such option.
   On `batch-mixed.json` (three rows, the second with `"income":"NOT_A_NUMBER"`) `main` writes three lines; this PR writes two and exits 1, and with `--continue-on-error` writes three and exits 1.
2. **A row whose evaluation raises an error has status `error`, and the exit code is 1.**
   `main` reports the same row with status `success`, the error as an object in `result`, and exits 0.
   Same file, second row: `main` `"status":"success"` with `{"error":"…"}` as the result; this PR `"status":"error"` with the message in `diagnostics`.
3. **A blank CSV cell is absent, not text** (T3c, see Typing above).
   `main` read an empty or spaces-only cell as the text it held.
   With `batch-blank.l4` (a STRING input `code`, a `MAYBE STRING` input `note`) and `batch-blank.csv`: an empty or spaces-only `code` is `""` or `"  "` on `main`, and `Missing required field 'code' in JSON object` (status `error`) here; a blank `note` is `JUST ""` or `JUST "  "` on `main`, and `NOTHING` here.
   With `batch-elig.l4` and `batch-blank-income.csv`, a blank NUMBER cell gave status `success` with `{"error":"Expected JSON number but got: String \"\""}` as the result on `main`, and is `Missing required field 'income' in JSON object` (status `error`) here.
4. **The CSV file is read by `csvRows`.**
   Ruled 2026-10-12: it is taken whole, and a cell of spaces or a quoted `""` is blank.
   Ruled by Meng on 2026-10-13 (`legalese/l4-ide#653`): the refusal of a ragged record, and the skipping of a line of spaces in a one-column file.
   A one-column file with the lines `alice`, `""`, `bob` is three cases: `main` dropped the `""` line and wrote two lines, both `success`; this PR writes three, and the `""` case is `Missing required field 'name'` (status `error`).
   A line of only spaces in that file is not a case: `main` read it as the case `{"name":"   "}` and answered `success`; this PR skips it.
   A file that starts with a byte-order mark: `main` named the first column `\ufeffage` and the rule answered `Missing required field 'age'` under status `success`; this PR reads `age`.
   A record with the wrong number of cells is refused, naming its line, in `batch-ragged.csv` (`30,40000` under a three-column header, and a record with a fourth cell): `main` ran the short one with its last input missing (a decode error under `success`) and ran the long one as `success`, dropping the extra cell; this PR makes both `error` rows.
   The refusal and the skipped line of spaces were ruled by Meng on 2026-10-13, as the Typing section says.
5. **A `MAYBE` NUMBER or BOOLEAN input given as text is read as what the text spells.**
   `batch-maybe.l4` with `{"premium":"25"}`: `main` returned status `success` with `{"error":"Expected JSON number but got: String \"25\""}` as the result; this PR returns `25`.
   Text that is not a number (`"abc"`) is an error here, naming the text.
   An input declared through a synonym (`DECLARE Year IS A NUMBER`) given the CSV cell `2026` is read as the number 2026; `main` answered `Internal error: …` under status `success` (`batch-declared-text.l4`, `-e "echo year"`).
6. **A cases file that holds one JSON object is one case.**
   `main` stopped with `Error: failed to parse inputs: Error in $: parsing [] failed, expected Array, but encountered Object`.
7. **A CSV cell in a column that no input declares is typed by its content in the echoed `input`**, so `true` is `true` and `123456` is `123456` there.
   `main` echoed every such cell as text.
   `batch-undeclared-column.csv` against `batch-elig.l4`: `main` echoes `"flag":"true"`; this PR `"flag":true`.
   The cell is not used by the rules in either; only the echo differs.
8. **The REPL keeps a line break inside a string literal.**
   `:load` a file with `greeting MEANS "line\nnext"`, then `greeting`: `main` prints `"line` and `  next"` (the second line takes the body's indentation); this PR prints `"line` and `next"`.
   This is the printer fix from #595 (smucclaw/l4-ide#1028), and it is what lets `l4 batch` re-print a module that holds such a string (see Evaluation pipeline above).
9. **A string literal in printed source is spelled as source**, with `\n`, `\t` and `\r` for a line break, tab and carriage return, wherever the system prints an expression or pattern.
   Ruled 2026-10-12: printed string literals stay escaped on every surface, on condition that every such surface is listed in the PR body; the list is the one below, checked against this tree.
   Where a client sees both forms in one answer, the steps are escaped and the values are raw.
   `jl4-service/README.md` says so for the service, under "Trace Output" and "Query Planning".
   "Probed" means run with the `l4`, `jl4-service` or `jl4-repl` built from `main` and from this PR on a rule that holds `"line\nnext"`; "read in code" means the printer call was read and not run.
   - Escaped, as source:
     - `l4 trace`: the step text on standard error, which is the same text the editor shows for `#EVALTRACE` (probed: `IF (x GREATER THAN 0) THEN "line\nnext" ELSE "tab\there"`; `main` broke the line inside the literal).
     - The REPL's `:traceascii` steps (probed), including a step that is just the literal.
     - `l4 trace` GraphViz node labels (probed): a step is no longer cut at the first line of a literal, which `main` did (`t OF "a`); Graphviz draws the written `\n` as a line break, as it drew the raw one, and shows a tab as `\t`.
       `l4 state-graph` labels (probed) are byte for byte the same on both, because the DOT writer already wrote a line break as `\n`.
     - `jl4-service` `reasoning.exampleCode` (probed, with `?trace=full`).
     - `jl4-service` `/query-plan` (probed): an atom's `label` is rule source, so a literal in it is escaped, and the atom's `atomId` (a UUID over the function name, the label and the input references, `jl4-core/src/L4/Viz/Ladder.hs:476-495`) changes when the label holds a line break, tab or carriage return inside a string literal; the `impactByAtomId` keys move with it. On `check s b MEANS s EQUALS "a\nb" AND b` the atom `s EQUALS "a\nb"` goes from `f4b0a98a-f1a8-5cf0-8abf-c9a3906139b8` on `main` to `7809d60b-0147-5d08-8d8b-3b934e5da3c4`, and the atom `b` keeps `07f78b9c-53af-58ac-947b-022366f8ee04` on both. No atom without such a literal changes its id.
     - `jl4-service` for a function that returns a `DEONTIC` contract (probed): the contract in `explanation` (its `Result:` line prints the rule as source), each obligation's `action`, and the party, operands and deadline of an obligation that has not been evaluated (`Backend/Jl4.hs:1311`, `:1300`, `:1306`, read in code).
     - Error text that prints an expression: type-check diagnostics such as "The expression being matched here is" (probed), and the evaluation error for an infinite loop (`L4/EvaluateLazy/Exceptions.hs:94`, read in code); the division-by-zero and non-integer errors print only the operator (`Print.hs:856-878`) and are unchanged.
     - Editor only (read in code): the ladder diagram's node labels (`jl4-lsp/src/LSP/L4/Viz/Ladder.hs:392`, `:450`) and the outline entry for a directive (`jl4-lsp/app/LSP/L4/Handlers.hs:559`).
   - Raw, as values:
     - The value a trace ends in, the `Result:` block and the REPL's `Result:` line (probed: the line break is a real one).
     - The `explanation` of the service's reasoning tree for an ordinary value (probed).
     - The GraphViz result label, which is also cut at its first line.
     - The text of a value in an evaluation error ("expected a STRING but got …").
   - Not escaped on this branch: an inert string (`"..."` in a boolean expression), because this PR leaves out #595's change to the `Inert` arm (`Print.hs:561`).
   - Not applicable here: `l4 run` prints no trace steps on `main` ("no trace captured"), and the deontic forms for an opening and for `EVERY` are not on `main`.
10. **The `batch` summary in `l4 --help`** says `(json|yaml|csv in, NDJSON streaming out)`, where `main` said `(NDJSON streaming)`.
11. **A CSV file that cannot be read names its line, and a quote that is never closed is refused (#646).**
    `batch-csv-bad-quote.csv` (a quote inside `ab"c`) stops with ``Error: failed to parse inputs: line 2 of the CSV file is not valid CSV, near `"c` ``, where `main` said `parse error (Failed reading: satisfy) at "\"c\nok\n"`.
    An empty file says `the CSV file is empty: its first line has to name the inputs`, where `main` said `parse error (not enough input) at ""`.
    A quote that opens a cell and is never closed is refused at the line where it opens, `line 2 of the CSV file is not valid CSV: a quote that opens a cell there is never closed`, and no row is run.
    `main` has a bug here: it reads `"abc` at the end of a file as the text `ab` with status `success`, and takes every row after an unclosed quote in the middle of a file into one cell with a `null` result, also `success`.
12. **An input declared through a synonym without a type parameter is read, and validated, as the type it stands for (#646).**
    With `DECLARE Year IS A NUMBER`, text that is no number for a `Year` is refused as for a NUMBER (`Expected JSON number but got: "abc"`, which the message wrote `String "abc"` until legalese/l4-ide#779); `main` answered `Internal error: I encountered …` under `success`, and `--validate-only` called it `valid`.
    A synonym for a `MAYBE NUMBER` given 25 is accepted; `main` refused it (`The value 25 reached a CONSIDER that has no branch for it`).
    This changes the JSON decoder in `jl4-core` (`Machine.hs`), which `main` shares with the service and with a program's own `JSONDECODE`: a type is expanded at its head, and so is a record field's before it is judged a `MAYBE`.
    A synonym that takes a type parameter is read by this decoder, and so by `--validate-only` after its own checks, but not by the CSV cell reader: see Limits.
    `batch-synonym.l4` with plain controls, in JSON and in CSV, run and validated.
13. **A row is quoted exactly when it is put into the generated wrapper (#51, #632).**
    `main` escaped only the double quote, so a value with a backslash, a tab, a line break or a carriage return came back as `null`, or as a different string, under `success`, and a value with a double quote failed to lex.
    Now the rule is handed the text that was sent, for JSON, YAML and CSV alike: `cli-quoting.md` has the measurements, and the tests are listed there.

The command, the options it had, the output keys and `main`'s backtick-quoting of natural-language export and parameter names (`quoteIdent`, also from `f6ebc282e`) are otherwise as on `main`.
`doc/tutorials/getting-started/l4-cli.md` (under `l4 batch`; since split up, now `l4-cli/batch.md`) is rewritten to describe reading by declared type, blank cells, `--format` and `--output`, what each line says, stop-at-first-failure with `--continue-on-error`, `--validate-only` and its limits, and where fatal errors go.

## Later changes on unstable that `main` does not have

- #214: `prettyLayout` made to re-emit parseable, re-checkable source. (Its `batch` help text, which says input is json|yaml|csv, is written here independently.)
- #595: its change to the `Inert` arm of the printer is not here; `main` prints an inert string as `"..." <+> dquotes (pretty txt)` (`Print.hs:561-562`), which needs its own change first.
- #328: read ASSUMEs are bound by name via `rewriteModuleAssumes`, not passed as positional arguments.
- #330: an `#ASSERT` that raises counts as a row exception.
- #440: `restoreMixfixPatterns` runs before printing, so operators sharing a head keyword survive the re-print.
