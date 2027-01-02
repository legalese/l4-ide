# l4 redeploy

Updates a deployment with a new version of the file. It refuses a change that would break the apps and agents that already use it.

```bash
l4 redeploy FILE
```

## Example

After you change a rate in the file:

```bash
l4 redeploy late-fee.l4
```

```
Redeploying 'late-fee' to Legalese Cloud org 'acme' (as you@example.com): late-fee.l4
Compiling…
Deployed 'late-fee' (version 1.0.1) with 1 function:
  late fee
API: https://api.legalese.cloud/acme/late-fee
```

The address stays the same, and callers get the new answers from now on. Run your tests first: `l4 run late-fee.l4 && l4 redeploy late-fee.l4`.

If you deployed with `--name`, give the same name again.

## When the update is rejected

Here, the input `days overdue` was renamed to `days late`:

```
Update rejected — it would break existing integrations: late fee parameter days overdue removed; late fee has a new required parameter days late
To apply it anyway, run `l4 redeploy late-fee.l4 --force`.
```

The old version stays live. You can:

- **keep the old name,** if the change isn't worth breaking callers for;
- **publish it as a new deployment** beside the old one, with `l4 deploy late-fee.l4 --name late-fee-v2`, and let callers move over;
- **force it,** after you have told everyone who calls it: add `--force`.

[Redeploy when a merge changes a live API](../version-control-for-rules.md#redeploy-when-a-merge-changes-a-live-api) lists which changes break callers.

## Contracts that the service keeps

A service can keep running contracts of a deployment, each as [the list of what has happened in it](../../../reference/regulative/ledger.md).
New rules are read over that list from its beginning, so they can change what a contract came to, and not only what comes next.
While the service keeps a contract, a finished one included, it therefore refuses an update in which any rule file differs.
A comment is enough, because L4 reads the layout of a file.

Here the price in `sale.l4` went from 100 to 200:

```
Update refused: this deployment keeps 2 contracts, and the update changes its rules. Nothing has been saved.
Any difference in a rule file counts, a comment too.
What differs:
  sale.l4 is changed, first at line 9:
    old "    HENCE PARTY Buyer MUST pay amount PROVIDED amount >= 100 WITHIN 1000"
    new "    HENCE PARTY Buyer MUST pay amount PROVIDED amount >= 200 WITHIN 1000"
The ordinary way is to deploy the new rules under another name. The contracts kept here then go on under the old ones.
To put the new rules here all the same, send applyToKeptContracts=true with them: 2 contracts (s1, s2) are then read under them, the past too, and can come to another answer or to none. Which would has not been worked out.
With this command, the first is `l4 deploy sale.l4 --name NEW-NAME`, and the second `l4 redeploy sale.l4 --apply-to-kept-contracts`.
```

You can:

- **publish the new rules as a new deployment** beside the old one, with `l4 deploy sale.l4 --name sale-v2`: new contracts are made there, and the old ones keep their rules;
- **apply the update all the same,** if the new rules are meant for the contracts that are kept: add `--apply-to-kept-contracts`.
  Every one of them, its past too, is then read under the new rules and can come to another answer, or to none.
  The command names them.
  An update that [breaks callers](#when-the-update-is-rejected) is rejected even so, and then only the first way is left.

`--force` does not help here: the service refuses to replace a deployment while it keeps contracts of it.
`--json` has the contracts and the files that differ in [`keptContracts`](../../../reference/regulative/ledger.md#new-rules-for-a-deployment-with-contracts), which is `null` when the service did not speak of any.

## Changed defaults

An update that changes the default of an input, the value a rule uses when a caller leaves that input out, is applied and not blocked. The command lists each change after the deployed functions (an input inside a record is named by its path, `cfg.retries`, and one inside a list of records is written with `[]` for the elements, `jobs[].retries`), and `--json` carries the same list as `notices`. In `--json`, `notices` is `[]` when the service said that no default changed, and `null` when the service did not say, as an older service does not; a script should read `null` as "not reported", not as "nothing changed":

```
Deployed 'late-fee' (version 1.0.1) with 1 function:
  fee
Changed default (reported, not blocking): a caller that leaves it out now gets the new value.
  fee, input grace days: 5 -> 7
```

If the same update also breaks an integration and is rejected, the rejection lists the changed defaults too, except for an input whose type changed: that is reported as the break, and its old and new defaults are not compared. The report covers only a default that is a plain value on both the old and the new version. It does not see a rate or threshold written in the body of a rule, and two numbers that differ only beyond about 16 digits count as equal. See [Manage rules in git and CI](../version-control-for-rules.md#redeploy-when-a-merge-changes-a-live-api).

## Version numbers

In a version such as `1.2.7`, the last number goes up with every update, and the middle one with every update that breaks callers.

## Options

| Option                      | What it does                                                                                                    |
| --------------------------- | --------------------------------------------------------------------------------------------------------------- |
| `--force`                   | applies the update even if it breaks callers                                                                    |
| `--apply-to-kept-contracts` | applies the update even if the service [keeps contracts](#contracts-that-the-service-keeps); not with `--force` |
| `--name NAME`               | the deployment to update, if it isn't named after the file                                                      |
| `--description TEXT`        | changes the description; without it, the old one stays                                                          |

`--no-wait`, `--json`, `--server` and `--api-key-file` work as in [l4 deploy](deploy.md#options).

## Exit status

| Status | Meaning                                                                                             |
| ------ | --------------------------------------------------------------------------------------------------- |
| 0      | updated, or accepted with `--no-wait`                                                               |
| 1      | not updated: rejected, the file has an error, there is no such deployment, or you are not signed in |

With `--no-wait`, you don't see whether the update was rejected later, while it compiled.

## Related pages

- [Manage rules in git and CI](../version-control-for-rules.md): redeploy as part of a release
- [l4 deployments](deployments.md): see which version is live
