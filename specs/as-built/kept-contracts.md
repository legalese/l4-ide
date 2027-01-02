# Running contracts kept by the service, and a check of its store

Checked against `unstable` 3e958e4345 on 2026-12-30: code, tests, and runs of a `jl4-service` built from that code.
B2, B5, B6 and B8 say what the change for #1631 does (2027-01-02; read from its code and run in its tests, on its branch).
`main` has neither part (its code at ce4249398b read, not run).
A rule says what is right; "Ours", under it, says where our build does something else, with the issue.

## Part 1: a contract that is kept

After the delivery a program asks what is owed.
The service keeps a running contract, an _instance_, as its events, and works out what each did.

```l4
DECLARE Person IS ONE OF Seller, Buyer
DECLARE Act IS ONE OF
    deliver
    pay HAS amount IS A NUMBER

GIVETH A DEONTIC Person Act
`the sale` MEANS
    PARTY Seller MUST deliver WITHIN 1000
    HENCE PARTY Buyer MUST pay amount PROVIDED amount >= 100 WITHIN 1000
```

```text
POST /deployments/sale/instances            {"instance": "s1", "contract": "`the sale`"}
POST /deployments/sale/instances/s1/events  {"party": "Seller", "action": "deliver", "idempotencyKey": "k1"}
GET  /deployments/sale/instances/s1/position
```

The event's answer is 200 and the verdict `advancing`; the position then has `"head": 2`, and the buyer's duty under `position.owed`.

### The rules

- B1. Only the first request makes an instance, 201: row 1, from which all time runs.
  A name in use is 409, also for a repeat, which has no key; an unknown one, 404.
  The contract's file is the one `.l4` that no other of the deployment imports; two such are 422.
  It needs no `@export`.
- B2. An event is tried after all earlier ones and kept, with 200 and a verdict: `discharging` (the contract is fulfilled), `advancing`, `breaching` (who) or `passed over` (why, and for good).
  Read `ticks` too, the rows for missed deadlines (B8) that the request wrote: who must buy within 4 and buys at 8 is `passed over`, and only `ticks` says `breaching`.
  `breaching` is how the contract stands, whoever sent the event; it gives one name, and the position all, under `position.standing.breach.names` (on `main` one).
- B3. What cannot be an event is 422: an unknown party or act, `pay` without an amount, a text with `--`.
  Where the rules give no answer (`REFUSE`, a missing input, a limit), 503.
  Neither is kept, but a limit can strike just after the writing: repeat with the same key.
- B4. The same `idempotencyKey` again gives the first row again and adds nothing, also after a restart, or if both come at once.
  Only the key is compared.
- B5. With `"strict": true, "decidedAgainst": 2`, an event is 409 if a row came after row 2; a row that this request itself writes for a missed deadline does not count.
- B6. An event may say when it happened (`claimedAt`), and counts then, but not before the last row nor after now; so the claim is looked at before a missed deadline is written.
  Ann must buy within 4, buys on 1, reports on 7: fulfilled.
  She must not leave within 4, or else pay, leaves on 1, reported on 70: the payment is owed.
  An event that leads to a `COMMIT` at the time claimed counts now, whatever it claims.
  The row keeps the claim (`claimedAt`) beside the time it counts at (`at`).
  Where another row came first, so that the event counts later than claimed, it is a late report, and nothing that was answered is taken back.
  The event's answer then has `late`, and so has every later position: `claimedAt`, `countedAt`, how the contract `stands`, and how it would stand `ifCountedWhenClaimed` (#1631, the first question below).
  Where it is open, each of the two has `owed`, who owes what, as the position has it.
  That last field says: if every act of this contract that was reported late had been kept at the time claimed for it, with all other acts where they are kept and the missed deadlines worked out again, the contract would stand so at the time of the last row.
  Where that cannot be worked out, the event is kept all the same and the field says why: a limit, a `REFUSE`, or an act that would then have led to a `COMMIT`, which could not have counted at the time claimed.
- B7. The clock is whole seconds since 1970, also for a contract meant in days.
- B8. A missed deadline is kept only when the next event is, as a row before it.
  Each gets its own, the oldest first, until the contract is at an end: 1 after the deadline (on it, nothing would change), or half-way to the next if nearer than 1.
  Until then the position is the last row's, and lists payment as what would fulfil the contract; only `"deadlinePassed": true` says otherwise.
  An event that is 409 or 422, or that the contract has no answer to, writes nothing, so a timely purchase, misspelt in its first report, can be reported again.
  A missed deadline can stay without its event in three cases: two requests race, and the slower one had written it; the store fails, or the service stops, between the two; or a limit stops the request, which then writes those it had worked out.
  The answer, if there is one, lists them in `ticks`, and the same event sent again goes on from them, however many there are; where a limit left not even one, the answer says that another try gets no further.
  Sent again so, a strict event can be a 409, and one that leads to a `COMMIT` can count at the last missed deadline that was written and not now; the answer's `retry` says to read the position first.
  A deadline between the time an event counts at and now is not written with it: an act reported later may have met it.
  Ours: `WITHIN days` (an input) or `` WITHIN `the limit` `` (a definition) can be unknown until its duty has seen an event; `deadlinePassed` is then `false`, and a breach the event's own verdict.
- B9. The position is what `l4 lts --json` says of the same rows, `(WAITUNTIL t)` for a missed deadline.
- B10. Rows outlast a restart or a kill, in `ledger.sqlite3` beside the deployments.
- B11. While a deployment has an instance, even a finished one, `DELETE`, and `POST` with other rules, are 409.
  Nor may `PUT` change the rules under one silently.
  Ours did (#1632): with 200 for 100, a fulfilled sale owed its payment again, and the answer said nothing.
  Since 2027-01-02, with the change for #1632, a `PUT` is 409 while a contract is kept and any `.l4` file of the deployment differs as text, a comment included; the answer has the contracts and the files that differ.
  Nothing is worked out about which contracts would come to another answer: a comparison that tried missed a case three times, the last a second name given with `AKA`.
  With `applyToKeptContracts=true` it is applied, and every contract, its past too, is read under the new rules; the answer and the log name them.
  It is asked again under the lock that an instance is made under, just before the new rules are saved; so it is for a `POST`.
  Not covered: a library that comes with a new version of the service, files edited in the store by hand, and an instance made by another process on the same store in the last moment.
  Tested in `jl4-service/test/KeptContractsSpec.hs`.
- B12. No request lists or removes an instance.

`main` has no `COMMIT`; until it has, B6's sentence on it does not apply there.
When it has `UNCURED` and its like, or `periods`: a contract with these is 422 at B1, for replay passes over acts that count under the first, and time here is no date.
Ours took `WITHIN 2 months`, and then every event was 503 (#1639); since #1725 it is 422 when the instance is made.
What was chosen there, assumed and not ruled: the refusal is at B1 and not at the deployment, which may hold good rules beside such a contract; it is found by reading the contract and every rule it names, so one that could never reach the period is refused too; and an instance that an older build made answers as it did.
A limit that names a day was worse, and silent: on the service's clock a duty due `BEFORE` a day in 2090 was in breach at its first event, a ban until that day was over at once, and a permission `AFTER` that day was open at once (run on 2027-01-02).
Since #1725 it is refused like a period, also assumed and not ruled.
Still wrong there, and silent: a day that was turned into a number first (`WITHIN 30 OF (DATE_SERIAL d)`), since a number of days looks like a number of seconds; and a `PROVIDED` that compares `THE TIME OF THE ACTION` with a day's number.
A contract that reads `TODAY`, `NOW`, `CURRENTTIME` or `RULES EFFECTIVE DATE` was judged by the day of reading, so that a fulfilled contract could owe again (#1707); on a branch of its own it is refused in the same way (decided by Claude 2027-01-02, pending Meng's review).
Still let through there: a `RECALL` as of a day, because the entries are written anew at each replay.
The better mend, not built: run each event on the day on which it was told, which its row has as `txTime`.

### Open: Meng's to say

1. Does a late report count if another row was written before it?
   Ann must buy within 5, Bob pay within 90; Ann buys on 2, Bob pays on 7, Ann reports on 8.
   B6's bounds are ruled, and its reason, that a timely act reported late is not late; here they part.
   Decided by Claude 2027-01-02, pending Meng's review: option C.
   Her purchase counts on 7, and she is in breach; the answer and the position have `late`, which says that the contract would be fulfilled had it counted on 2.
   Not taken: A, the order of reports wins and nothing says so; B, what happened wins and the service takes back what it said, which is the aim once the service checks who is speaking (D-O2).
   What stays: a late report counts, however late, if nothing was written since (R-O1).
2. Which rules does a running contract keep after a `PUT` (B11)?
   Decided by Claude 2027-01-02, pending Meng's review: the ones it was made under, which is not built; until then a `PUT` of other rules is refused unless the caller insists (D-O9).

### Who decided, and what it needs

Meng ruled on 2026-10-25: a breach is kept like any event; the key comes before the rules; B6, for a payment of the last day reported on the next; no silent delete or overwrite (B11).
On 2026-11-29: before this reaches `main`, `` `the limit` `` is read as `unstable`'s `l4 lts` reads it (`main`'s does not), or this is ruled out.
The rest was chosen in building, but B8's first sentence follows from B6's reason.
The marks of B6 (`late`) and the two rules that a refused event writes nothing and that a strict one is not stopped by its own request's deadlines: decided by Claude 2027-01-02, pending Meng's review.
So are `owed` in the mark, and that a request which a limit stops writes the missed deadlines it had worked out: without that, a contract with very many was stopped at the same place at every try, and could never take an event again.

It needs `l4 lts`; `main`'s lacks `confirmProposed`, which tells an act taken from one passed over.
Tests: `jl4-service/test/LedgerRoutesSpec.hs`, `LedgerStoreSpec.hs` (restart, kill, races, keys), `jl4-core/test/LedgerSpec.hs` (the reports of B6 with their random histories).
Their `d3-atomic.l4` is not read on `main` (`RECALL ALL`, `COMMIT`).

## Part 2: a check of the store before a new version

A restart compiles every stored deployment with the program that starts.
`jl4-service --check-store DIR` does it beforehand, with the new program on the store in use, and starts no service.

```text
$ jl4-service --check-store store
fee	ok	1 function
sum	failed	I found a problem while checking the definition of `x`: The second input of PLUS is expected to be of type NUMBER but is here of type BOOLEAN
2 deployments: 1 ok, 1 failed
```

- B13. One line for each deployment, by name, on standard output, the log on standard error; `--json` gives one document.
  The limits are those of a restart (`--compile-timeout`, `--max-compile-memory-mb`).
- B14. Exit status 0: none failed; 1: one failed; 2: no such folder, or a wrong command line.
  A folder with no deployment is `0 deployments` and 0, also one deployment's own folder, named by mistake.
- B15. The store is the same afterwards, byte for byte.
- B16. A stored file with an `IMPORT` below a heading still starts, but would be refused if deployed again: `ok`, and the line says so.
- B17. `ok` should mean that what worked still works.
  Ours means only that a restart would take it (#1633), and a restart
  - takes a file that reads a name which is gone: after `base fee` was renamed in an imported file, `fee` was `ok`, and after the restart each call was an error (422);
  - leaves out a function that the new program refuses, and serves the rest: `two`, with two functions, was `ok`, `1 function`, and the other was then 404; neither the line nor `--json` says that one is missing;
  - does not try the instances: with `deliver` renamed, `sale` was `ok`, and its instance answered only 503.

The record names nobody who ruled this.
It needs nothing that `main` lacks; `main` too takes a file with an unknown name.
Tests: `jl4-service/test/CheckStoreSpec.hs`, which writes its own stores.

## The design record

- [OPERATIONAL-LOWERING-SPEC](../proposals/OPERATIONAL-LOWERING-SPEC.md): §3 the parts, §10 the rulings, §11 what is open (D-O8 the clock, D-O9 the rules of B11).
  Its §3.4 says how `claimedAt` and the row for a missed deadline go together.
- Part 2 has none.
- For users: [the instance ledger](../../doc/reference/regulative/ledger.md), also on agents (MCP); [checking a store](../../doc/tutorials/deploying-rules/checking-a-store-before-a-rollout.md).
