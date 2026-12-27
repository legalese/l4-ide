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

## Version numbers

In a version such as `1.2.7`, the last number goes up with every update, and the middle one with every update that breaks callers.

## Options

| Option               | What it does                                               |
| -------------------- | ---------------------------------------------------------- |
| `--force`            | applies the update even if it breaks callers               |
| `--name NAME`        | the deployment to update, if it isn't named after the file |
| `--description TEXT` | changes the description; without it, the old one stays     |

`--no-wait`, `--json`, `--server` and `--api-key-file` work as in [l4 deploy](deploy.md#options).

## Exit status

| Status | Meaning                                                                                             |
| ------ | --------------------------------------------------------------------------------------------------- |
| 0      | updated, or accepted with `--no-wait`                                                               |
| 1      | not updated: rejected, the file has an error, there is no such deployment, or you are not signed in |

With `--no-wait`, you don't see whether the update was rejected.

## Related pages

- [Manage rules in git and CI](../version-control-for-rules.md): redeploy as part of a release
- [l4 deployments](deployments.md): see which version is live
