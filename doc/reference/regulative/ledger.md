# The instance ledger

A contract is more than its rules: once it is running it has a history, who did what and when.
The **instance ledger** is the part of the L4 decision service that keeps that history for one running contract.
It works out what the contract's rules make of each new act, with the history exactly as it stands at that instant, and it records the act together with the answer.
You want it when two parties can act at the same time and the order in which their acts are recorded decides who is in the right.

**Status (2026-10-26):** built, in the decision service (`jl4-service`).
Each behaviour below was read off the code, and each sentence that says "measured" was run against the service built from the code this page describes.
The Postgres store is the exception: it is built only when the service is built with the cabal flag `postgres`, which is off by default, and it has been run against one server, PostgreSQL 17.11 on the machine that built it, and no other (see [Where the rows are kept](#where-the-rows-are-kept)).

## Why it exists: the dinner race

Alice and Bob each mean to buy dinner tonight, and neither wants to if the other already has.
Each checks whether dinner has been bought, finds that it has not, and buys.
If their checks and purchases interleave, two dinners are bought.
Neither rule is wrong.
The fault is that the check and the purchase are two steps, and the world moves between them.

The cure is to make them one step, taken by whoever holds the record.
Alice does not buy on what she last read.
She asks the ledger to buy, and the ledger looks at its own record at that instant and, in the same step, either records her purchase or does not.
That is the design in [`d3-atomic.l4`](../../../jl4/examples/explore/brief/d3-atomic.l4).
Its two neighbours in that folder, `d1-naive.l4` and `d2-reread.l4`, are the versions in which the race can happen, kept wrong on purpose.
The rest of this page uses the dinner contract as its example.

## Words used here

An **"instance"** is one running copy of a contract: this evening's dinner, with its own history.
An **"act"** is one thing a party does, such as `Alice buys dinner`.
A **"row"** is one entry in an instance's history, numbered from 1.
The rows in order are the instance's `#TRACE` (see [Testing with #TRACE](README.md#testing-with-trace)).
The **"head"** is the number of the last row, and says where the history stands.
A **"proposer"** is whoever asks for an act to be recorded: a person, a program, or an AI agent calling for Alice.
A running contract also keeps notes.
A party's own notes are written with `RECORD`, and the one shared **"official record"**, which every party is bound by, is written with `COMMIT`.
The dinner contract commits the status of the dinner (`opened`, then `taken`) and the dinners bought, and keeps Alice's belief and plan as her own notes.
A **"retry key"** is a label the proposer puts on a proposal so that sending it twice has the effect of sending it once; programmers call it an idempotency key, and the request field is `idempotencyKey`.

## The two call sites

The same rule is evaluated in two places, and the two do not carry the same weight.

**Asking.**
A proposer asks where the instance stands and what may be done now.
There are two ways to ask.
One is a web request (HTTP, the Hypertext Transfer Protocol) to `GET /deployments/{id}/instances/{instance}/position`.
The other is the ledger's tool for AI agents, `what-may-I-do-now`, offered over the Model Context Protocol (MCP) beside the service's decision tools.
Given a party and an act, the tool also says what the ledger would do with that act were it proposed now.
Either answer is **advisory**.
It names the head it was computed at, and by the time the proposer acts it may be out of date.
It appends nothing (measured: the head was the same before and after the tool previewed an act).

**Proposing.**
`POST /deployments/{id}/instances/{instance}/events` hands the ledger an act.
The ledger reads the instance's rows, replays the contract with the proposed act as its newest event, and appends the act as the next row only if the head is still the one it read.
If another proposal landed first, it starts again from the read, on the new history.
It retries a lost race up to 8 times, and then answers `unknown` and appends nothing.
This is the only evaluation that counts.
The ledger holds no lock while L4 evaluates; what makes the step safe is that the store refuses an append made against a stale head (see [Where the rows are kept](#where-the-rows-are-kept)).
So the step that records Bob's purchase and the step that handles Alice's buy can never both be decided against the same stale head.

A proposer that trusts an answer from the first call site and acts without going through the second is the race again.

The service's decision routes and decision tools are neither call site.
They evaluate what the caller sends in the request, keep nothing between calls, and neither read nor write the ledger.
A test calls a decision tool with no ledger, and with a ledger whose store cannot be opened, and it answers both times.

## The routes

`{id}` is the deployment's id.
The routes exist in the long form only, because a short `/{id}/instances` would read as a function name.

| Method | Path                                          | What it does                                                                                                                                      |
| ------ | --------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------- |
| `POST` | `/deployments/{id}/instances`                 | Creates an instance. The body names the `instance` and the `contract`, the contract expression to run, as L4 source.                              |
| `POST` | `/deployments/{id}/instances/{name}/events`   | Proposes an act. The body has `party`, `action` and `idempotencyKey`, and optionally `decidedAgainst`, `strict`, `cells` and `claimedAt`.         |
| `GET`  | `/deployments/{id}/instances/{name}/position` | Says the head, whether the contract is finished, the next deadline, and what is owed, would discharge, or would breach, in the words of `l4 lts`. |

The position differs from `l4 lts` in two places, and this is the first.
A deadline written as a name or as arithmetic (`` WITHIN `ten days` ``, `WITHIN 5 PLUS 5`), which `l4 lts` works out when nothing in it is left to a run, is not worked out here until its obligation has seen an event.
Until then the reply's `nextDeadline` does not count it (it is `null` when this is the only deadline), and its `deadlinePassed` does not reflect it: it stays `false` when this is the only deadline, however late the clock stands, because the reply says a deadline has passed only of a `nextDeadline` it has (read from the code: with another live obligation's literal deadline, `nextDeadline` is that one, and `deadlinePassed` follows it).
Its `position` lists the obligation under `deadlineNotKnown`, and the ledger does not tick past it.
This is how the position and the ticks read such a deadline before smucclaw/l4-ide#1107, and the `what-may-I-do-now` tool says the same, since it gives the position's own reply (measured 2026-11-29, over HTTP and over MCP, by `jl4-service/test/LedgerMcpSpec.hs`: a fresh instance, the clock at 100000, a deadline of `` WITHIN `ten days` ``: `nextDeadline` `null`, `deadlinePassed` `false`, one obligation under `deadlineNotKnown`; with `WITHIN 10` instead, `nextDeadline` 10 and `deadlinePassed` `true`).
Meng ruled on 2026-11-29 (card S4, Explore Deadline Rulings) that it stays so for now, and that reading it as `l4 lts` does is the target, to land, or be ruled out, before the instance ledger first reaches `main`.
Once the obligation has seen an event the contract holds its deadline as a number, and the position dates it as `l4 lts` does: a `` WITHIN `ten days` `` armed by a `HENCE` is not known just after the event that arms it, and is dated after one more event.
Review measured both on a running service on 2026-11-25: on a fresh instance `nextDeadline` was `null` and the obligation was under `deadlineNotKnown`, with no tick; and the `HENCE` case as just described.
`l4 lts` of `unstable`, which reads deadlines as the position does (read from the code), shows the `HENCE` case too: Bob's ``WITHIN `ten days` `` is not known after the `pay` that arms it, and is due by 10001 after one more event (measured 2026-11-25).

The second place is an act that reads a section's `GIVEN` (``PARTY Alice MUST pay `the price` ``).
`l4 lts` and `l4 explore` list it as not tried when no `WITH` in the file, or in any file it imports, names the `GIVEN`, because nothing supplies it.
The position does the same: it lists the act as not tried, a `WITH` supplying the `GIVEN` or not, because it holds open every read of a section `GIVEN` of the deployed file itself.
Card S1 of Explore Deadline Rulings, condition 4, ruled by Meng 2026-11-29, left `/position` to hold it open; it is pinned by `jl4-core/test/LtsListSpec.hs`, cases 9 and 9b, and not measured on a running service.
A section `GIVEN` of a file the deployed file imports is not among those it holds open.
Where the imported file supplies that `GIVEN` with a `WITH` (the shape of `jl4/tests-cli/fixtures/explore-imported/section-supplied.l4`), the position's answer is silently wrong: see [Silent](#silent).

The tool `what-may-I-do-now` takes the `instance`, the `deployment` (left out on a deployment's own endpoint), and optionally a `party` and an `action` to try.
Given an act, the answer's `ifProposedNow` carries the `commits` the act would make, with `applied` `false`.
A request that carries `X-Include-Functions: false` or `X-Include-Evaluate: false` is not shown the tool (measured: it is absent from `tools/list` with the second header).
An instance name is letters, digits, hyphens and underscores, at most 128 of them.

The contract a deployment runs is its one `.l4` file that no other `.l4` file of the bundle imports; the others are its imports.
A bundle with two such files is refused with `422`, naming them.

An instance is created with the first of these, and only that way.
An append or a read on an instance the ledger does not hold is `404`, never a fresh instance.

```text
POST /deployments/dinner/instances
{"instance": "evening", "contract": "`the arrangement`"}

POST /deployments/dinner/instances/evening/events
{"party": "World", "action": "`Alice buys dinner` TRUE", "idempotencyKey": "evening-4"}
```

## Write tools over MCP

An agent can append over MCP, on a service started with `--ledger-mcp-write` (environment `JL4_LEDGER_MCP_WRITE`).
The flag is off by default, and it stays off until who the caller is (D-O2 of the operational spec) and who may call the ledger at all (D-O11) are decided.
With it off, no write tool is listed and a call to one is an unknown tool; a test lists and calls with the flag off, and finds nothing listed and nothing appended.

With it on, a deployment's own endpoint, `/deployments/{id}/.mcp`, lists one tool for each act the caller's party may perform.
The org-wide endpoint lists none.
The tool is called `act-` and the act's name with every character that is not a letter, digit, underscore or hyphen turned into a hyphen, so the act `Alice buys dinner` is `act-Alice-buys-dinner`.
It takes the `instance`, an `idempotencyKey` that is required and has no default, optionally `decidedAgainst`, and one argument for each field of the act, named the same way (the field `ledger answered` is the argument `ledger-answered`).
Only BOOLEAN, NUMBER and STRING fields are taken.
Each call is the same function as the events route, `appendIf`, on the true head, and its reply is the events route's reply: `appended`, `refused`, `conflict` or `unknown`, with the row, the head and the ticks, and for `appended` the `commits`.
The tool's description says what `appended` means, and a reader of the tool result should read `commits` before it concludes that the act took effect.
The tool result carries `isError` unless the act was appended.
Giving `decidedAgainst` makes the call strict against the whole head, so it is a `conflict` if anything has been appended since.

The party is not an argument.
It is the `X-L4-Party` request header, which a proxy or the client's own configuration sets beside `X-Include-Functions`.
It is a claim and not an authentication, like the `party` of the events route.
With no header there is no write tool, and a call to one is refused.

Which acts a party may perform is read from the deployment's source, once for each version of the source.
A clause that names its party and names an act, such as `PARTY Alice MUST` followed by the act `Alice quotes`, offers that act to Alice.
A clause that names its party and takes any act of the contract (`PARTY World MAY act`) offers every act of the contract's action type to that party.
A clause whose party is a variable (`EVERY`) offers nothing, because binding a party by a variable is the party binder, which is not built.
On the dinner fixtures every clause is `PARTY World MAY act`, so a caller who is `World` is offered all five acts and a caller who is `Alice` is offered none; the scoping separates parties only on a contract whose clauses name their actors, which `jl4/examples/explore/ledger/two-party.l4` does for the tests.

What the tests show, in `jl4-service-test` (`LedgerMcpSpec`), run on the ledger branch (`mengwong/lowering-ledger`) before it was merged with the explorer:
Sequence B over MCP is the buy as row 3 committing the dinner, Bob's purchase as row 4, and a retry under the same key reading back row 3 with `replayed` false.
In Sequence A a strict buy decided against head 2 is a `conflict` with the head left at 3, and the same buy without `decidedAgainst` is row 4 and commits no dinner, as over HTTP.
A caller that is not the act's party, and a caller that names no party, are refused and nothing is appended.
A call with no key, a field of the wrong type, or an argument the tool does not take (a `party`, for one) is refused and nothing is appended.
An act with a NUMBER and a STRING field is appended as the source `(`Alice quotes` 12.5 "hello")`, a negative number is written in parentheses, and a string holding a quote is refused.

## A walk through the dinner

The service's tests drive the dinner contract with the ledger's clock set to the fixture's own times, where 18:00 is 64800.
The real clock is another matter, and [The clock](#the-clock) says why.
The party is `World`, as the fixture spells it, and every act goes in under a retry key of its own.

**Sequence A: Bob's purchase is recorded first.**

| Row | Time  | Act                                     | What to notice                                                                                                                  |
| --- | ----- | --------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------- |
| 1   | 18:00 | (the instance is created)               | The opening writes `COMMIT` of `dinner status record` as `opened`: dinner is unbought.                                          |
| 2   | 18:05 | `Alice checks whether dinner is bought` | Alice's check.                                                                                                                  |
| 3   | 18:06 | `ledger records Bob's purchase`         | The status record becomes `taken`.                                                                                              |
| 4   | 18:07 | `` `Alice buys dinner` TRUE ``          | The reply is `appended`, verdict `advancing`, and the step wrote only that Alice's belief is `taken` and her plan is `stopped`. |

Row 4 is appended, and no dinner is bought.
Alice's buy reached the ledger after Bob's purchase was recorded, and the rule's own step, reading the official record at that instant, found it and bought nothing.

**Sequence B: Alice's buy comes first.**

| Row | Time     | Act                             | What to notice                                                 |
| --- | -------- | ------------------------------- | -------------------------------------------------------------- |
| 3   | 18:05:30 | `` `Alice buys dinner` TRUE ``  | The step commits `dinners bought` as `dinner for two`.         |
| 4   | 18:06    | `ledger records Bob's purchase` | The status becomes `taken`, and no second dinner is committed. |

Rows 1 and 2 are as in A.
One dinner stands, and Alice's purchase is not undone by Bob's later one, because rows are only ever added.
When `Alice is done` is proposed at 75700, after the contract's `closing` of 75600, the ledger first appends a tick row, which records that a deadline passed with nobody acting (row 5, at 75601), and then the act (row 6), and the instance is fulfilled with one dinner.

Row 4 of sequence A comes back as HTTP `200`, `result` `appended`, verdict `advancing`.
Nothing in the status or the verdict says that no dinner was bought.
The `wrote` list does: it holds no `COMMIT` of `dinners bought`.
The position's `ledger` list, which has every entry at the head, tells the same story at any later time.

## Reading a reply

Every reply from these routes is JavaScript Object Notation (JSON), and every one says `applied`: `true` if it appended the proposed act, `false` if it did not.
A reply with `false` has not appended the act, and as a rule it has left the instance as it was.
It may have written down missed deadlines all the same, and then lists them under `ticks`: "Missed deadlines without their act" under [Silent](#silent) says when.
Every reply also says which store answered (`store`), and the in-memory store adds a `warning`.

| HTTP status              | `result`                   | `applied` | What it means                                                                                                                       |
| ------------------------ | -------------------------- | --------- | ----------------------------------------------------------------------------------------------------------------------------------- |
| `200` (`201` for create) | `appended`                 | `true`    | The act is now row `seq`. The row's `verdict` says what the rule made of it, and `commits` what it did to the official record.      |
| `422`                    | `refused`                  | `false`   | The proposal cannot be an event of this contract, or is malformed, or no instance can be made of this contract. `because` says how. |
| `422`                    | `not applied`              | `false`   | The deployment failed to compile, or has no single contract file to run.                                                            |
| `409`                    | `conflict`                 | `false`   | A `strict` proposal whose versioned cell moved since the head it decided against.                                                   |
| `409`                    | `refused`                  | `false`   | Create only: the instance already exists.                                                                                           |
| `404`                    | `not found`                | `false`   | No such instance. A deployment that does not exist is also `404`, with the result `not applied`.                                    |
| `503`                    | `unknown` or `not applied` | `false`   | The ledger could not decide, or a limit or a failure stopped the request. Nothing was applied, and `Retry-After: 1` is set.         |
| `400`                    | (an `error` text)          |           | The instance name is not one.                                                                                                       |

An act whose guard reaches a [`REFUSE`](../control-flow/REFUSE.md) is one the ledger could not decide: it comes back as `503`, with the result `unknown`, and `because` holds the refusal's text: `The model refuses to answer:` and the reason.
Unlike an answer to an evaluation request, it is not a `200`: nothing was appended, and a client that read only the status must not take the act for one that was.

A row holds the act (`event`), the two times (`at` and `txTime`, see [The clock](#the-clock)), the time the proposer claimed (`claimedAt`, `null` where none was), the `verdict`, the head the proposer says it decided against (`decidedAgainst`), the retry key, and the `ruleVersion`, which is the deployment version the row was appended under.
The `verdict` is one of four: `discharging` (the contract ended fulfilled), `breaching` (it ended in breach, naming the party), `advancing` (it moved to another position) and `passed over` (no obligation in force took the act, and `because` says why).
Every act that evaluates is appended with its verdict, a breach included, because the record of a breach is part of the history.
No per-deployment list of acts to refuse is built.

The reply to an append also has `wrote`, the entries the act's own step added to the contract's ledgers, in the words `l4 run` uses; `ticks`, the tick rows this call appended before the act, oldest first; and `steps`, how many rule steps the act caused.
A `refused`, `conflict` or `unknown` reply has `ticks` too, and the list is as a rule empty.
A reply to an act that counts later than it claims has `late` (see [An act reported late](#an-act-reported-late)).
A reply that comes from a limit or a failure rather than from the ledger (`not applied`) has `ticks` only where some were written, and `not found` has none.

The reply to an append also has `commits`, the part of `wrote` that went to the official record, as a list of `cell` and `value`.
`appended` says the attempt was recorded as a row, and nothing more.
A late buy that the contract's own step blocks is `appended` too, with `applied` `true` and status `200`, and its `commits` is the empty list.
An agent that wants to know whether its act did what it meant reads `commits`, and not the status.
`commits` says what the step wrote to the official record, and cannot say whether that was what the agent was after, because a contract may commit a refusal as readily as an acceptance; the agent looks for the cell it wanted.
It covers the act's own step only: the tick rows under `ticks` are rows, and do not list what they wrote.
A missed deadline that has no tick, because its limit has a name, is first shown by the act, and then what it wrote is in the act's `commits`.
The reply that creates an instance has it too, and lists what the opening committed.
Measured over HTTP, over MCP and in the library on the dinner: Sequence A's late buy is row 4, `appended`, `commits` empty; Sequence B's buy lists the cells `dinners bought` and `open at acceptance`; the opening lists `dinner status record`.
In the library test alone, Bob's purchase lists `dinner status record` as well.

### Refused

An append is refused, and the act is not written, when the act or the party is not one the contract has, when either text cannot stand as one line of a `#TRACE`, or when the proposal has no retry key.
Creating an instance is refused in the same way when the contract expression is not one the deployment can run.
Texts with a line break, a tab, `--`, `{-`, `-}`, a `^`, an unbalanced parenthesis or an unterminated name are in the second group, because each would make the generated line say something else than what was sent.
A `strict` proposal is also refused if it names no head to decide against, or names one the instance never had.
Measured: proposing `` `Alice sings` `` to the dinner is `422`, and the reply is the type checker's own message about the identifier.

### Retries

The ledger looks the retry key up before it replays anything.
On a hit it returns the original row, with `replayed` set to `false` and the same `seq`, so a retry after a lost reply reads "done", never "forbidden" (measured, and measured again after a restart).
A retry is always safe to send: the act is never written twice.
If the first try wrote the row, the retry reads it back; if it did not, the retry proposes the act again.
Two answers can differ from what the first try would have given, where it was stopped after it had written some of the deadlines that were missed before the act: see [Missed deadlines without their act](#silent).
The reply to a retry that finds its key has no `commits` at all: its step is not replayed, so what it committed is not known, and an empty list would say that nothing was committed.
To learn what the first try committed, keep the first reply, or read the position.

### Strict proposals

By default the rule is the only guard: an act is appended if it evaluates, and `decidedAgainst` is kept as a record of what the proposer had seen.
A proposer can also ask for a version check on top.
Send `strict: true`, the head in `decidedAgainst`, and in `cells` the official-record cells whose version matters, such as `dinner status record`.
If any of those cells has been written to since that head, the answer is `conflict` and the act is not appended.
With no `cells`, any new row at all is a conflict (measured: a strict proposal against head 1 on an instance at head 3 is `409`, "the head moved from 1 to 3").
The rows compared are those that were there when the proposal arrived, so the tick rows that are written with the act itself are no conflict.
A cell's version is the number of entries recorded in it, not the number of different values, so a status that was recorded and then reversed has still moved.

## The clock

Each row carries two times.
`txTime` is the ledger's clock when the row was appended, and it never decreases along the rows.
`at` is when the act counts as having happened, and the contract's deadlines run from it.

For an act whose step writes to the official record with `COMMIT`, such as Alice's buy when it is accepted, `at` is `txTime`, whatever the proposer claims.
Whether the step writes there is asked at the time claimed, and of the act's own step: what a missed deadline writes there is not the act's, also where the act is the first to show that the deadline was missed.
A purchase made in time and reported late therefore counts in time, also in a contract that would write down a late one.
For an act a party reports having done in the world, the proposer may send `claimedAt`, and `at` is that time, but no earlier than the previous row's `at` and no later than `txTime`.
So an act that was done in time and is reported after its deadline is in time: Ann must buy within 4 seconds, buys after 1, and it is reported after 7, and the contract is fulfilled.
It works against her too: where she must not leave within 4, leaves after 1, and it is reported after 70, she has broken the ban.
Such a report counts then however late it comes, if no row that is already there counts at a later time, and if it does not write to the official record.

A deadline that passes with nobody acting writes nothing by itself: nothing in the ledger watches the clock in the background.
When an act is appended, the ledger writes a tick row for each deadline that was missed before the act's `at`, ahead of the act, and lists them under `ticks` in the reply.
A deadline between the act's `at` and the clock is left to the next act, because one reported later may have met it.
An act that is refused, conflicts or cannot be decided writes no tick.
All of them are worked out, and the act after them, before any is written.
If a limit of time or memory stops the request before that, it writes the ones it had worked out, so that the same act, sent again, has fewer before it.
That is so too where the act, once its turn comes, is a conflict or has no answer, because nothing is known of it yet; a misspelt act is refused before any is worked out.
Until then the position shows the instance as it stood at its head, and says `deadlinePassed` once the clock is past `nextDeadline`.

The service's clock is whole seconds since the Unix epoch, 1 January 1970 UTC.
What one unit of a contract's time means, and where its start sits against wall time, is not decided.
A contract written for another unit or starting point runs with every deadline shifted, and nothing says so.
The dinner contract counts seconds from midnight, and closes at 75600.
Measured, on the real clock: creating a dinner instance stamped its opening at 1792969219, Alice's first check came back `appended` with verdict `discharging`, because 75600 was long past, and the position then read `fulfilled`.
That is why the tests set the clock themselves; the service has no setting for it.

## An act reported late

A report cannot be placed before what the ledger already holds.
So where a row that counts at a later time than the act is already there when the report comes, the act counts from that row's time, later than it happened, and that can change who is in breach.

Ann must buy within 5 seconds, and Bob must pay 10 within 90.
Ann buys after 2, Bob pays after 7, and Ann's purchase is reported after 8.
Bob's payment brought the missed deadline with it, so the contract is in breach, and it stays so.
The reply to Ann's report, `200` and `appended`, then has `late`:

```json
{
  "claimedAt": 2,
  "countedAt": 7,
  "stands": { "standing": "in breach", "parties": ["Ann"] },
  "ifCountedWhenClaimed": { "standing": "fulfilled" }
}
```

`standing` is `fulfilled`, `in breach` (with the `parties` in breach) or `open`.
Where it is `open`, `owed` says who owes what, in the form of the position's own `owed`.
Read it: a contract can be open both ways and the wrong person owe.
If Ann must buy within 4, and Bob then owes 100, and Ann owes a fee of 10 if she does not buy in time, a purchase that is counted too late leaves the contract `open` either way, with Ann's fee under `stands` and Bob's price under `ifCountedWhenClaimed`.
Every position after it has `late` as well, worked out afresh, with `rows` in place of the two times: the `seq`, `claimedAt` and `countedAt` of each late report of the contract.
The position that an agent reads through `what-may-I-do-now` has the same.

`ifCountedWhenClaimed` answers one question: if every act of this contract that was reported late had been kept at the time claimed for it, with all other acts where they are kept and the missed deadlines worked out again, how would the contract stand at the time of the last row?
A time claimed from before the contract began is taken as its beginning.
Acts of one instant are taken in the order of their rows.

Where that has no answer, the act is kept all the same, and the field is `{"standing": "not worked out", "because": "…"}`.
The mark is worked out after the act is appended, so a mark that runs into a limit does not put the act in doubt.
`stands` and `ifCountedWhenClaimed` are each worked out under limits of their own, so a limit that stops one leaves the other.
The reason is a limit of time or memory, a [`REFUSE`](../control-flow/REFUSE.md) that the other history meets, or an act that would then have written to the official record: such an act counts when it is appended, so there is no history in which it counted when claimed.

What the mark does not do:

- It changes no row, and takes back nothing that was answered.
  Bob was told that Ann is in breach, and that is still how the contract stands.
- It does not say that the claim is true.
  The time is the proposer's word, as the party is.
- It tells nobody who does not ask.
  Ann's reply has it and the position has it; Bob, whose reply came before, learns of it only if he reads the position again.
- It is not on a retry: the same key gives the first row back, without `late`, and the position still has it.
- It is not on rows that were written before the ledger kept the time claimed.
  Their `claimedAt` is `null`, and nothing says whether they were late.
- It is not on an act that counts when it is appended because it writes to the official record, or would have at the time claimed.
  No claim moves such an act, so it can be late though it was done in time; its row shows the time it claimed.
- It can miss a report that arrives in the same second as a tick row that another request left behind without its act, and that is held back by that row: the rows do not show which of the two requests the tick belonged to.

Decided by Claude on 2027-01-02, pending Meng's review; what was not chosen is in the [record of what is built](../../../specs/as-built/kept-contracts.md#open-mengs-to-say).

## Where the rows are kept

The rows live in a store, which is a small interface of two operations: read an instance's rows in order, and append a row as number `n` only if the instance's head is `n - 1`.
Any store that can make that one conditional append qualifies.
If the append is refused because the head moved, the ledger's step starts again from the read.
Two proposals that saw the same head therefore cannot both become the next row, and no row is ever skipped.
In the two database stores that rule is one statement and the key `(deployment, instance, seq)`, so the database enforces it.

A store made before the ledger kept the time claimed gains the column `claimed_at` when it is opened, empty on the rows it holds.
In PostgreSQL that needs a role that owns the table: see [PostgreSQL: the column claimed_at](../../../jl4-service/README.md#postgresql-the-column-claimed_at).
An older version of the service still reads and writes such a store; the rows it writes have no time claimed.

| `--ledger-store`   | What it is                                                                                | Use it                     |
| ------------------ | ----------------------------------------------------------------------------------------- | -------------------------- |
| `sqlite` (default) | A SQLite database, which lives in one file: `ledger.sqlite3` in the service's store path. | For one process.           |
| `postgres`         | A Postgres database server, reached by `--ledger-postgres-url`.                           | For more than one process. |
| `memory`           | The service's own memory.                                                                 | In tests only.             |

The same choices can be made with the environment variables `JL4_LEDGER_STORE`, `JL4_LEDGER_POSTGRES_URL` and `JL4_LEDGER_ALLOW_NONDURABLE`.

**SQLite, the default.**
It needs no configuration beyond the store path, `--store-path`, where the deployments already live.
The file is created by the first request that needs the ledger, not at start (measured: a service that has served only deployments has no `ledger.sqlite3`).
It lasts across restarts, as the deployments do (measured: after a restart the same instance was still at head 3).
It is for **one process**.
The lock that keeps an instance from being created while its deployment is being deleted is held in the process's memory, so a second process sharing the file would not take part in it.
The file must not sit on a network filesystem, where SQLite's own locking cannot be trusted.
The store tests race eight threads of one process against one file; no test runs two processes.
The default store path is `/tmp/jl4-store`, and many systems clear `/tmp` when they restart, so set `--store-path` to a directory that lasts.

**Postgres, for more than one process.**
A hosted deployment may run more than one process serving the same instances, and then every process must share one store: configure Postgres.
How many processes a particular host runs is not something this page can say.
Postgres is compiled in only when the service is built with the cabal flag `postgres` (`cabal build -f postgres jl4-service`), which needs the `libpq` library.
Without the flag, `--ledger-store postgres` stops the service at start, saying how to get the adapter (measured).
With the flag but no connection string it stops the service too.
The adapter runs the same statements as the SQLite store.
It has been run against SQLite standing in for a server, against a port with no server, where opening the store fails cleanly, and, on 2026-10-26, against PostgreSQL 17.11 on the same machine (localhost, connecting without a password).
There the store's contract, the concurrency item over eight connections, the idempotency items and a restart passed; the tests run against a server when `JL4_LEDGER_TEST_POSTGRES_URL` names one, and say they were not run when it is unset.
It has not been run against a server that needs a password or TLS, one that drops the connection mid-run, or another version.
It holds one connection, with no pool and no reconnection, so a lost connection fails every call after it, loudly.

**Memory, for tests.**
`--ledger-store memory` is refused at start unless `--ledger-allow-nondurable` is given too (measured: the service exits with status 1).
Every instance is lost when the process ends, while the deployments reload from disk.
Every reply from it carries a `warning` saying so, and the log says so at start.
It is one process's memory, so two processes would each have their own ledger.

Redis, ZooKeeper and etcd could be built behind the same two operations, and none is built: naming one in `--ledger-store` is refused.

## New rules for a deployment with contracts

A contract that is kept is its rows, and every request reads them under the rules that are deployed then.
So new rules do not only say what happens next: every kept contract is read under them, its past too.
With a price of 200 for 100, a sale that was paid and fulfilled owes its payment again.

A `PUT` is therefore refused while the deployment keeps a contract, a finished one included, and any rule file differs from what is deployed.
The answer is `409`, before anything is compiled; nothing is saved, and the old rules stay live.

**The ordinary way** is to deploy the new rules under another name, with a `POST` or [`l4 deploy --name`](../../tutorials/getting-started/l4-cli/deploy.md).
New contracts are made there, and the contracts kept under the old name go on under the old rules.
Choose a name that differs by more than capital and small letters, because some disks take `sale` and `Sale` for one folder (see the table below).

**What counts as a difference.** The `.l4` files of the deployment are compared as text, character by character.
A file that is changed, added, removed or renamed counts, also one that no other file imports.
A comment is enough for a refusal: L4 reads the layout of a file, so that only a comment differs is not something that the service can promise.
A finished contract counts because its position is worked out from its rows, with the live rules, each time that somebody asks for it.
The service does not work out which contracts would come to another answer, and says so, because a guess that missed one would be worse than a refusal too many.
The same files again go live as before, and so does any update while no contract is kept.

This is the `error` of the answer when the price goes from 100 to 200 and two sales are kept:

```
Update refused: this deployment keeps 2 contracts, and the update changes its rules. Nothing has been saved.
Any difference in a rule file counts, a comment too.
What differs:
  sale.l4 is changed, first at line 9:
    old "    HENCE PARTY Buyer MUST pay amount PROVIDED amount >= 100 WITHIN 1000"
    new "    HENCE PARTY Buyer MUST pay amount PROVIDED amount >= 200 WITHIN 1000"
The ordinary way is to deploy the new rules under another name. The contracts kept here then go on under the old ones.
To put the new rules here all the same, send applyToKeptContracts=true with them: 2 contracts (s1, s2) are then read under them, the past too, and can come to another answer or to none. Which would has not been worked out.
```

Beside it, `keptContracts` has the same as fields:

| Field       | What it holds                                                                                                                                                                                          |
| ----------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `held`      | how many contracts are kept, or `null` if the store could not say                                                                                                                                      |
| `instances` | their names, the first 100                                                                                                                                                                             |
| `files`     | each file that differs, and its `difference`: `added`, `removed` or `changed`; for a changed one the `line` where it first differs, and up to three lines each of `old` and `new`, long ones cut short |
| `notKnown`  | what could not be read, if anything                                                                                                                                                                    |

`files` is left out for a caller whose request has `X-Include-Files: false`, and so is the reason why a stored file could not be read.
If the stored files cannot be read, the update is refused too, with `409`, and if the ledger's store cannot say which contracts it keeps, with `503`, as for a `DELETE`.

**To insist**, send `applyToKeptContracts=true`, as a query parameter or as a field of the upload, or run [`l4 redeploy --apply-to-kept-contracts`](../../tutorials/getting-started/l4-cli/redeploy.md#contracts-that-the-service-keeps).
This does not pass the check of the published functions: an update that breaks a caller is still rejected, and the way left is another name.
Otherwise the update is applied, and every kept contract is read under the new rules, its past too: it can come to another answer, or to none if the new rules cannot read what has happened in it.
`keptContracts` in the job names the contracts, and so does the service's log.

**A contract that is made while an update compiles.** The service looks again just before the new rules go live, and no contract can be made in between.
That holds within one process: where several share a store, a contract that another one makes in the last moment is not seen.
The job of the update is then `rejected`, with the same text and the same fields.

Every way in which the rules of a deployment can change, and what stands before it:

| The rules change by                                                                                             | While a contract is kept                                                                                                                              |
| --------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------- |
| `PUT`                                                                                                           | refused if a rule file differs, unless the caller insists                                                                                             |
| `POST` with the deployment's `id`                                                                               | refused if the upload differs at all, and it cannot be insisted on                                                                                    |
| `DELETE`, and then `POST`                                                                                       | the `DELETE` is refused                                                                                                                               |
| editing the files in the store                                                                                  | nothing: the service reads them at each request                                                                                                       |
| a new version of the service                                                                                    | nothing: a library that comes with the service can change, and is not compared, because it is no file of the deployment                               |
| a `POST` or `DELETE` for `Sale`, where `sale` is kept, on a disk that ignores case (usual on macOS and Windows) | nothing: the two names are one folder there, and the service does not notice ([legalese/l4-ide#1773](https://github.com/legalese/l4-ide/issues/1773)) |
| a service started on the same store with another ledger, or without the ledger's file                           | nothing: it knows of no contracts                                                                                                                     |

The MCP tools and the batch routes change no rules.

This is meant for the time until a running contract keeps the rules that it was made under, which is not built ([legalese/l4-ide#1632](https://github.com/legalese/l4-ide/issues/1632)).

## What goes wrong, loud and silent

A failure is **loud** when the caller is told and nothing wrong is left behind.
It is **silent** when the reply looks like success, or when it is the caller's own reading of a reply that goes wrong.
The silent ones are the ones to build around.

### Loud

- **`refused` (`422`) and `conflict` (`409`).** The act is not appended, and the reply says why.
- **`not found` (`404`).** No instance is made up in its place.
- **`unknown` and `not applied` (`503`).** The act was not applied and the reply says so.
  The ledger gave no answer because the evaluator could not decide, because the request ran past `--eval-timeout` (60 seconds by default) or the ledger's memory limit, because every one of the ledger's evaluation slots was in use, or because the store failed or could not be opened.
- **A contract with a period in days, weeks, months or years.** `WITHIN 2 months` is refused when the instance is made, `422`, and no instance exists afterwards, because the ledger's time is a number of seconds and not a date ([legalese/l4-ide#1639](https://github.com/legalese/l4-ide/issues/1639)).
  The reply names the rule and the line where the period stands, for example: `` `monthly` (line 4) says WITHIN 2 months, a period that is counted from a day. ``
  Write such a period as a number of seconds, or run the contract with `l4 run` and a `#TRACE` that starts `AT` a date.
  The period is found by reading the contract and every rule that it names, in its own file and in the files it imports, and nothing is run.
  So a contract is refused even if the part with the period could never be reached, and another contract in the same file, which does not use that part, is still made.
  An instance that an earlier version made of such a contract stays as it was: its position is still worked out, its events are kept up to the part with the period, and from there every event is `503`.
- **A contract with a limit that names a day.** `BEFORE (YMD 2090 6 1)`, `AFTER` a date, `WITHIN 30 OF` a date, `AFTER 30 OF` a date and `EXPIRES ON` a date, on an act, a ban or the line that joins a group, are refused in the same way when the instance is made, `422`, because which day a second is on is not decided for a contract.
  A day that was turned into a number first is not found (see [Silent](#silent)).
  The same rules apply: the contract is read and not run, and a limit that could never be reached is refused too.
  Write the day as its seconds since the start of 1970, such as `WITHIN 0 OF 3799958400` for a limit at the start of 1 June 2090 (UTC), `AFTER 0 OF` the same number for what opens then, or run the contract with `l4 run` and a `#TRACE` that starts `AT` a date.
- **A contract that reads the day.** `TODAY`, `NOW`, `CURRENTTIME` or `` `RULES EFFECTIVE DATE` ``, which is today where no date is set for it, anywhere in the contract, or in a rule that it uses, is refused when the instance is made, `422`, because what has already happened would change with the day on which it is read ([legalese/l4-ide#1707](https://github.com/legalese/l4-ide/issues/1707)).
  Let the act say its day, such as ``pay HAS `paid on` IS A DATE`` with ``PROVIDED `paid on` AT MOST (YMD 2027 6 1)``, or give the day as an input when the contract is made.
  Here too the contract is read and not run, and another rule of the same file may read the day.
  An act whose own words read the day, such as `pay TODAY`, is refused when it is proposed; write the day itself.
- **A misconfigured store at start.** `memory` without `--ledger-allow-nondurable`, `postgres` on a binary built without the flag or with no connection string, and a name the service does not know, each stop the service before it listens (measured for the first two: exit status 1).
- **A tool error.** The MCP tool answers with `isError` for a deployment or instance that is not there, or a store that cannot be opened.
- **A refused write tool.** A write tool answers with `isError` and `applied` false when the connection names no party, when the act is not offered to its party, when an argument is missing, of the wrong type or not the tool's, or when the instance is not there; and the ledger's own `refused`, `conflict` and `unknown` come back as `isError` too.
- **A guarded deployment.** `DELETE` on a deployment that has held an instance, and an overwriting `POST` to it, are `409`, naming the instances (measured), and `503` when the store cannot say whether it holds any.

### Silent

- **An `appended` that is not a yes.** The ledger records every act that evaluates, so a blocked purchase, an act no obligation took (`passed over`), and a breach are all `200`.
  Read the verdict and the `wrote` list, not the status; `commits` is the part of `wrote` that went to the official record, empty for a blocked purchase.
  The MCP tool says `would be appended` in the same way.
  A write tool is the same: an act no live obligation takes is appended as `passed over`, with `isError` false.
  Measured: asked about `` `Alice buys dinner` TRUE `` on a finished instance, it said `would be appended`, with verdict `passed over` and nothing written.
- **A missing `commits` read as an empty one.** A retry that finds its key has no `commits`, and a reader that takes a missing list for an empty one reads a purchase that committed as a purchase that was blocked.
  Absent means not known; `[]` means the step ran and committed nothing.
  Tested over HTTP, over MCP and in the library: the retry of Sequence B's buy has no `commits`, and its first try has two.
- **A proposer that ignores `unknown` and acts anyway.** The ledger answered `503` and appended nothing, and a proposer that reads that as permission and buys outside the ledger has built the race again.
  The right reading is the one the dinner rule already has: pause, and check again.
  Resending the same proposal under the same retry key is safe.
- **A retry key used for a different act.** The ledger finds the key first and returns the row it already holds, without comparing the new act with it.
  Measured: sending `Alice is done` under the key already used for Alice's check returned `200`, `appended`, the check's row, and added nothing.
  A new act needs a new key.
- **The clock.** A contract written for another unit or starting point runs with its deadlines shifted, with no error (see [The clock](#the-clock)).
- **A limit that names a day, in an instance that an earlier version made.** The ledger reads the day as its day number, which a clock of seconds passed long ago.
  So a duty due `BEFORE` a day in 2090 is in breach at its first event, a ban until that day is over at once and breaking it is no breach, and a permission `AFTER` that day is open at once.
  Such a contract is refused now, but the instances that an earlier version made still answer so.
- **A day that was turned into a number, or a count of days.** To the ledger a number is a number of seconds, and nothing says so when it was meant in days.
  `WITHIN 30 OF (DATE_SERIAL d)`, or the same with the `Day` of the [date library](../libraries/daydate.md), is long past, and goes wrong as a limit that names a day did.
  A number of business days counted from `THE JOIN` comes out as so many seconds.
  A [lasting duty](../libraries/lasting.md) with dates is accepted in a later part of a contract, and when the contract comes to it every event is `503`.
- **A `PROVIDED` that compares `THE TIME OF THE ACTION` with a day's number.** The time is a number of seconds here, and so later than `DATE_SERIAL` of any day.
  Such a contract is not refused.
- **A contract that reads the day, in an instance that an earlier version made.** Every position is worked out from all the events again, and `TODAY`, `NOW`, `CURRENTTIME` and `` `RULES EFFECTIVE DATE` `` are then those of the request and not those of the act.
  A payment that was in time under `PROVIDED TODAY AT MOST (YMD 2027 6 1)` is owed again when the position is read in July 2027, and a ban that was broken is no longer broken.
  Such a contract is refused now; the instances that an earlier version made still answer so.
- **A contract that reads its own record as of a day.** `` `EVAL AS OF SYSTEM TIME` `` or `` `EVAL UNDER VALID TIME` `` around a `RECALL`, and `EVER BETWEEN` over one, ask when an entry was written, and the entries are written anew each time the contract is worked out.
  So what they answer changes with the day of reading, and such a contract is not refused.
- **A `503` that hides a write.** If a time or memory limit fell after the row was written, the reply cannot tell.
  The reply says as much in `retry`, and a retry under the same key then reads the row back.
- **A deadline that passes unnoticed.** No tick row is written until the next proposal, so an instance whose deadline has passed still shows its obligations at its head.
  The position's `deadlinePassed` is the sign, except for a deadline written as a name or as arithmetic before its obligation has seen an event: the position has no `nextDeadline` for it, so `deadlinePassed` does not reflect it: it stays `false` when it is the only deadline, however late it is (see [The routes](#the-routes)).
- **An act on an imported section `GIVEN` that the imported file supplies.** The position tries the act and lists the act the contract awaits as "not the act awaited", with nothing under not tried and a `200`, where a run takes the supplied amount, and `l4 lts` and `l4 explore` list the act as not tried.
  The deployed file cannot supply an imported `GIVEN` itself (a `WITH` for it is refused with `check/not-a-function`), so only a `WITH` inside the imported file reaches it.
  Measured through the code the service calls (`jl4-core/test/LtsListSpec.hs`, case 9c), not on a running service; and the same on `unstable`.
- **A late report.** An act that counts later than it claims, because another row came first, is a `200` and `appended` like any other, and may put in breach somebody who was in time.
  The reply's `late` and the position's say so, and how the contract would stand otherwise; a reader of the verdict alone does not learn it, and nobody is told who does not ask (see [An act reported late](#an-act-reported-late)).
- **An act in time that writes to the official record.** It counts when it is appended, whatever it claims.
  So a purchase made in time, whose step would `COMMIT`, and reported after its deadline, can be a breach, with no `late` and with nothing in the record.
  The `claimedAt` on its row is the only sign.
- **Missed deadlines without their act.** A tick is a row of its own, written just before the act, and it stays if the act does not follow.
  That can happen in three ways:
  another request won the race for the next row; the store failed, or the service stopped, between the two; or a limit of time or memory stopped the request, which then wrote those it had worked out.
  The instance's head has then moved although `applied` is false.
  The reply lists the ticks that its request wrote under `ticks`, and a `refused` or `conflict` reply's `head` is the head past them; only where the service stopped is there no reply to say so.
  Send the act again, with the same key and the same `claimedAt`: the ticks that are there are not written twice, and the next try goes on from them.
  Without a `claimedAt` the act counts when the new try arrives.
  Read the position first if the act is one of these two, because the answer can differ from what the first try would have given:
  - An act that leads to a `COMMIT`.
    Such an act counts when it is appended, but the new try does not know that the first one had found this out.
    It asks again at the last tick that was written, or at the time claimed if that is later, and where the step no longer writes to the official record, the act counts there.
    Bob must pay within 12,000 seconds, which is recorded, or else within another 12,000; he pays after 2,000, and it is reported after 25,500.
    Sent once, the payment counts at 25,500, and Bob is in breach; stopped after the tick at 12,001 and sent again, it counts there, as the second payment, and nobody is in breach; the reply then has [`late`](#an-act-reported-late).
    Stopped after the second tick, at 24,001, it comes too late for both.
  - A `strict` proposal.
    It is a `conflict` if it named no `cells`, or if a missed deadline wrote to one of them, because the head it was decided against is no longer the head.
    Decide again, against the new one.
    An act of somebody else that was done before one of those deadlines and is reported only now counts after it, and is marked as [reported late](#an-act-reported-late).
    Until 2027-01-02 every refusal could leave ticks behind, so that an act in time, misspelt in its first report, was late in its second.
- **An advisory answer that went stale.** It is not an error at all.
  It names the head it was computed at, so a proposer can see how far the instance has moved.
- **The rule changing under a live instance**, once a caller has insisted on [new rules](#new-rules-for-a-deployment-with-contracts), or through a new version of the service.
  The rows replay against whatever is deployed.
  Each row records its `ruleVersion`, and nothing compares it with the version now live.
- **An act with no write tool.** An act whose fields are not all BOOLEAN, NUMBER or STRING is missing from `tools/list`, with no word there.
  The read tool names every such act under `writeTools.notOffered`, with the reason, and says so when the deployment's acts could not be read, in which case no write tool is listed at all.
- **A party taken as sent.** The service checks no credentials, on these routes or any other.
  The MCP write tools take the party from the `X-L4-Party` header, which is no stronger.
  The ledger checks that the party is one the contract has, not that the caller is that party, so anyone who can reach the routes can propose as any party.
  Where a deployment has access control, it sits in front of the service, and this page cannot say how a particular arrangement protects these routes.
- **The wrong store for the job.** An in-memory ledger loses its instances at a restart while the deployments return, so an act the rule refused can be proposed again and accepted, and a retried key can be appended twice.
  An in-memory ledger behind more than one process forks, with each process holding its own history, and so does a SQLite ledger whose processes do not share one file.
  A SQLite file shared over a network filesystem cannot be trusted to lock.
  Nothing in the ledger detects any of these; the choice of store is the only protection.

## Limits and what is not here

- Each append replays the instance's whole history and type-checks the contract again, so the cost of an append grows with the number of rows.
  On the dinner contract, creating an instance allocates between 96 and 128 MB and an append between 192 and 256 MB, once the libraries it imports have been checked (measured on 2026-12-23: under a smaller limit the request is stopped, and the reply names the limit).
  A decision is allowed 256 MB; the ledger has its own limit, `--ledger-max-eval-memory-mb`, 8192 by default, so that a longer history or a larger contract has room.
- Each missed deadline that an act has before it costs one more replay.
  A request that a limit stops writes those it had worked out, and there is at least one, so the same act, sent again, gets further, however many were missed.
  If not even the first of them fits, the reply says so and has no `retry`: under that limit the contract cannot take the act, and whoever runs the service can raise the limit.
  Where no deadline was missed, or all are written, a stopped request has nothing more to write, and its reply has `retry` all the same, because the row itself may have gone in.
  If two such replies in a row list no `ticks`, trying again is of no use: raise the limit, or, if the act leads to a `COMMIT`, send it without its `claimedAt`, which costs less and counts at the same time.
  That happens where the file is so long, or the rows so many, that two replays do not fit in one request.
  It can happen once or twice after the service has started, where the limit is low, because the first requests also check the libraries that the contract uses; then another try does get further.
  An act that leads to a `COMMIT` can need up to two replays more when it has a `claimedAt`; it counts when it is appended in any case, so it can be sent without one.
- Measured on 2027-01-02 over HTTP, under the 8,192 MB that are the default, on contracts with a payment due in every second.
  In a file of 2,014 lines an act with three missed deadlines before it was appended at the first try, in one of 3,994 lines at the 2nd, and in one of 5,974 lines at the 4th.
  In a short file with 1,000 rows each try wrote eight missed deadlines, with 3,000 rows two, with 5,000 rows one, and with 6,000 rows none; an act with none before it was still appended at 7,000 rows.
  An act that leads to a `COMMIT` counts when it is appended, so the deadlines missed between two tries come before it too: in the file of 5,974 lines each try took more than two seconds and wrote one, and the act was not in after 12 tries.
- No cap on the number of instances or rows is set.
- The ledger has its own small pool of evaluation slots, at most half of `--max-concurrent-requests`.
  A request that finds none free is answered at once with `503`, not queued.
- No route removes an instance, so a deployment that has held one cannot be deleted through the service.
  The overwrite guard looks when the `POST` arrives; an instance created while the new bundle compiles is not looked for again.
- The tool `what-may-I-do-now` appends nothing.
  An agent appends through the events route or, on a service started with `--ledger-mcp-write`, through a write tool (see [Write tools over MCP](#write-tools-over-mcp)).
- Two instances with two owners have no shared step, and no cross-instance transaction is offered.

## See also

- [What is owed now: `l4 lts`](lts-list.md), whose words the position uses, except for a deadline written as a name (above).
- [Deadlines and consequences](consequences.md), for `WITHIN`, `HENCE` and `LEST`, which the deadlines and verdicts above come from.
- The routes, flags and limits as the service lists them: [jl4-service README, Instance Ledger](../../../jl4-service/README.md#instance-ledger).
- The reasons and the open questions behind the design: [OPERATIONAL-LOWERING-SPEC.md](../../../specs/proposals/OPERATIONAL-LOWERING-SPEC.md).
