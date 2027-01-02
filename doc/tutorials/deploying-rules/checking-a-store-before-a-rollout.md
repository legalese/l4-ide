# Checking a Store Before You Switch Versions

When you run your own `jl4-service`, the rules you deployed are kept in a folder on disk, called the **store**. Each time the service starts, it reads every deployment in the store and compiles it again. This page shows how to find out, before you switch to a new version of the service, which of your deployments would stop working, whole or in part.

**Prerequisites:** a running `jl4-service` with deployments in its store ([Exporting Rules for Deployment](exporting-rules-for-deployment.md) shows how rules get there), and the new version of `jl4-service` installed beside the old one.

---

## Why check

A new version of the service can be stricter than the one before it. It may check a rule differently, a library your rules use may have changed, or a deployment may be too big for the time and memory the new version allows. You would not find out when you install it. You would find out when the service starts, when each deployment it refuses is marked `failed` and stops answering.
A deployment can also start and have lost something: one of its functions is no longer there, or a function is there and its calls fail because a name it reads is gone.

`--check-store` lets you find out first. It runs the same compile that starting the service would run, with the new version and on your real store, and tells you what it found. It does not start a server, and it does not change anything in the store.

---

## Step 1: Run the Check

Point the new `jl4-service` at the store. Use the same limits the service will run with, because the check compiles under them:

```
jl4-service --check-store /var/lib/jl4-service/store --compile-timeout 120
```

The check prints one line for each deployment, then a summary. Each line has the deployment's name, `ok` or `failed`, and then how many functions it publishes or why it failed, separated by tabs:

```
sales-rules	ok	3 functions
claims-pilot	failed	Compilation timed out or exceeded memory limit
travel-policy	failed	I found a problem while checking the definition of `is big`: There are multiple definitions for the identifier `__GT__` and I do not have sufficient information to make a choice between them. The options are: ...
3 deployments: 1 ok, 2 failed
```

The first deployment is fine. The other two were refused, and each line says why: `claims-pilot` took longer to compile than the time limit allows, and `travel-policy` has a mistake in one of its rules. (The names are yours; the `...` marks where the real line goes on.) An error that runs over several lines is joined onto one line here. If you want the error exactly as the compiler wrote it, ask for JSON (Step 3).

A deployment that the new version compiles is `failed` too if something in it would stop working.
The line then starts with how many functions it would have, and goes on with what is lost:

```
fees	failed	2 functions. `base fee` is read in fees.l4 and never declared, so it has no value, even when the call gives it one. Declare it in fees.l4 and deploy again. A call of `fee` may fail, because it can need the name. That was not so before.
two	failed	1 function. `second` was served before and is refused now: ...
```

- **A function that is gone.**
  `second` was a function that you could call, and the new version refuses to publish it, for the reason on the line.
  Your other functions would go on working.
- **A name that is gone.**
  `fee` reads `base fee`, and nothing declares that name: perhaps it came from a library, and the library of the new version does not have it.
  The line names the functions that may fail: some of their calls, or all, need the name.

The check knows what worked before from a file called `metadata-cache.json`, which the service writes beside your rules each time it compiles them.
If that file does not show whether something worked before, the deployment is `failed`, and the line says `not recorded`.
If the file shows that it did not work before either, the line mentions it at the end, and the deployment is `ok`.

---

## Step 2: Read the Exit Status

The command also tells a script whether to go on:

| Exit status | Meaning                                                                                                                      |
| ----------- | ---------------------------------------------------------------------------------------------------------------------------- |
| `0`         | No deployment is `failed`. A store with no deployments also gives `0`, and prints `0 deployments`.                           |
| `1`         | At least one deployment does not compile, or would lose something that worked. Read the lines marked `failed`.               |
| `2`         | The check could not be made: the folder does not exist or cannot be read, or the command line is wrong. Nothing was checked. |

Stop the rollout on anything but `0`. A `2` is not a verdict on your rules, only on the command, so fix the command and run it again.

---

## Step 3: Get the Report as JSON (Optional)

Add `--json` and the report is one JSON document, with each error exactly as it is:

```
jl4-service --check-store /var/lib/jl4-service/store --json
```

Each deployment has an `id`, a `status` of `ok` or `failed`, a `functions` count (or `null`), an `error` (or `null`), an `importsBelowHeading` list (see below), a `bundleCbor` entry (see below), a `functionsNotServed` list and an `undeclaredNames` list.
The last two hold what Step 1 describes: each function that is gone, with the `reasons`, and each name that is gone, with the `functions` and the `contracts` that need it. The `summary` has the totals.

---

## What the Check Does Not Do

- **It does not change the store.** It does not create the folder, remove the leftovers of an interrupted deploy, or write the version numbers and caches that starting the service writes. You can run it on the live store while the old version is serving.
- **It compiles; it does not run your rules.** A deployment that is `ok` can still answer a call differently under a new version. Compare a few answers from both versions before you rely on it.
- **It does not try the contracts you have running.** If you use the [instance ledger](../../reference/regulative/ledger.md), a contract that the service keeps could stand differently under the new version, or have no position any more, and the check says nothing about it ([legalese/l4-ide#1633](https://github.com/legalese/l4-ide/issues/1633)). It does say when a name is gone that a contract needs.
- **A function that the check says may fail can still answer some calls, or all of them.** The check reads your rules, and does not call them. It names a function if some call of it may need the name that is gone. If only one branch of an `IF` reads that name, a call that takes the other branch is answered. If the name is gone from a file that your file imports, nothing in that file works any more, and the check names every function that has an input of a type from there, even if it never looks at the value.
- **It does not find everything that could be lost.** A contract that the new version's [instance ledger](../../reference/regulative/ledger.md) no longer starts, for a reason other than a name that is gone, is not named. Neither is an input whose type has changed, so that a request which was right before is refused ([legalese/l4-ide#1774](https://github.com/legalese/l4-ide/issues/1774)).
- **It uses the same limits as starting the service.** The compile time and memory limits are the ones you pass (`--compile-timeout`, `--max-compile-memory-mb`; the defaults are 60 seconds and 256 MB). A deployment that is slow enough to fail the check would fail when the service starts. The memory limit rarely stops a compile in practice, so a deployment is more likely to fail the time limit than the memory limit.
- **An `ok` is not a promise that a new deploy of the same files would be accepted.**
  L4 does not read an `IMPORT` that stands below a `§` heading, and a new deploy of rules that hold one is refused (see [An IMPORT below a § heading](../../reference/errors/README.md#import-under-heading)).
  A deployment that holds one and was stored by an earlier version keeps serving when the service starts, and the check compiles it the same way, so it is `ok`.
  The line says which `IMPORT`s are involved, after the number of functions: for example `; 1 IMPORT below a § heading, not read, which a new deploy would refuse: rules.l4 line 7 (rates)`.
  In the JSON they are the `importsBelowHeading` list, each with a `file`, a `line` and a `module`, and the list is empty when there are none.
  Move such an `IMPORT` to the top of its file before you update the deployment: an update that still holds it is refused.
- **It does not read an old `bundle.cbor`.** Earlier versions of the service left a file called `bundle.cbor` beside the sources of each deployment. The service no longer reads it, and the check does not touch it. If the folder is there, the line says `bundle.cbor present, written by an unknown build`, because nothing in the file says which version wrote it. In the JSON, `bundleCbor.present` is `true` and `bundleCbor.writtenBy` is `null`.

---

## Where to Go Next

- [jl4-service](../../../jl4-service/README.md#checking-a-store-before-a-rollout) has the reference for every option, including the limits.
