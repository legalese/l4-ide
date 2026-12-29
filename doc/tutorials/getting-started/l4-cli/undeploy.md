# l4 undeploy

Deletes a deployment. Every app and agent that calls it stops working, and there is no undo.

```bash
l4 undeploy NAME
```

It takes the deployment's name, not a file. [l4 deployments](deployments.md) lists the names.

## Example

```bash
l4 undeploy late-fee
```

```
This deletes 'late-fee' from Legalese Cloud org 'acme' (as you@example.com). Anything calling it will stop working.
Type the deployment name to confirm: late-fee
Undeployed 'late-fee' from Legalese Cloud org 'acme' (as you@example.com).
```

Your `.l4` file is not touched, so you can deploy it again.

## Options

| Option                | What it does                                                           |
| --------------------- | ---------------------------------------------------------------------- |
| `--yes`               | doesn't ask; a script needs this                                       |
| `--server URL`        | deletes it from [your own server](deploy.md#deploy-to-your-own-server) |
| `--api-key-file FILE` | a file with the key for that server                                    |

## Exit status

| Status | Meaning                                                                            |
| ------ | ---------------------------------------------------------------------------------- |
| 0      | deleted                                                                            |
| 1      | not deleted: not confirmed, no deployment with that name, or you are not signed in |

## Related pages

- [l4 redeploy](redeploy.md): change a deployment instead of deleting it
