# l4 deployments

Lists what is deployed in your organization.

```bash
l4 deployments
```

## Example

```
Deployments in Legalese Cloud org 'acme' (as you@example.com):
NAME      STATUS  VERSION  FUNCTIONS  DESCRIPTION
late-fee  ready   1.0.1    1          Late fees for overdue invoices
```

| Status      | Meaning                                                |
| ----------- | ------------------------------------------------------ |
| `ready`     | live: its rules can be called                          |
| `pending`   | stored; it is compiled when it is first needed         |
| `compiling` | being compiled                                         |
| `failed`    | it could not be compiled, so its rules can't be called |

`FUNCTIONS` is the number of rules it offers. A 0 usually means that the file has no `@export`.

To see a deployment's rules and their inputs, run `legalese schema late-fee`, or open the **Deployments** tab in VS Code.

## Use it in a script

```bash
l4 deployments --json | jq -r '.[] | [.id, .status, .metadata.deploymentVersion] | @tsv'
```

```
late-fee	ready	1.0.1
```

## Options

| Option                | What it does                                                            |
| --------------------- | ----------------------------------------------------------------------- |
| `--json`              | prints everything the service knows, including each rule's inputs       |
| `--server URL`        | lists what is on [your own server](deploy.md#deploy-to-your-own-server) |
| `--api-key-file FILE` | a file with the key for that server                                     |

## Exit status

| Status | Meaning                                               |
| ------ | ----------------------------------------------------- |
| 0      | listed, also when there is nothing deployed           |
| 1      | you are not signed in, or the server can't be reached |

## Related pages

- [l4 deploy](deploy.md), [l4 redeploy](redeploy.md), [l4 undeploy](undeploy.md)
