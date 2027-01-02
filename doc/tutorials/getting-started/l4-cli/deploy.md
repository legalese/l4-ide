# l4 deploy

Publishes a file's rules, so that apps and AI agents can call them. The rules go to [Legalese Cloud](https://legalese.cloud), or to a server of your own.

```bash
l4 deploy FILE
```

## Before the first time

1. Put [`@export`](../../deploying-rules/exporting-rules-for-deployment.md#step-1-mark-rules-with-export) above each rule you want to publish.
2. Sign in to Legalese Cloud, once:

   ```bash
   l4 install legalese
   legalese login
   ```

## Example

With [the example file](README.md#try-it):

```bash
l4 deploy late-fee.l4 --description "Late fees for overdue invoices"
```

```
Deploying 'late-fee' to Legalese Cloud org 'acme' (as you@example.com): late-fee.l4
Compiling…
Deployed 'late-fee' (version 1.0.0) with 1 function:
  late fee
API: https://api.legalese.cloud/acme/late-fee
```

Try it from the terminal:

```bash
legalese eval late-fee 'late fee' '{"invoice amount": 1000, "days overdue": 45}'
```

Next, [connect an app or an AI agent](../../legalese-cloud/README.md).

## What happens

- `l4` checks the file first. If it has an error, nothing is uploaded.
- It uploads the file and the files it imports. The standard libraries are already there.
- The deployment is named after the file. `--name` gives it another name: up to 36 letters, digits, `-` and `_`.
- It never changes an existing deployment. If the name is taken, use [l4 redeploy](redeploy.md), which also says what happens when the service [keeps contracts](redeploy.md#contracts-that-the-service-keeps) of it.

## When a rule is missing

Compare the list of functions with what you expected.

- **The rule is under `Left out`.** It can't be published, and the reason is below its name. The other rules are live, and the exit status is 0. The usual reasons are an input or result that [can't be sent](../../../reference/errors/README.md#an-export-with-an-input-or-result-that-cannot-be-sent-yet), such as a contract, or an [`ASSUME`](../../../reference/types/ASSUME.md#when-an-assume-keeps-a-rule-from-deploying) that a caller can't fill in.
- **The rule is not mentioned at all.** It has no `@export`, or the `@export` is not directly above it. A file without any `@export` still deploys, with nothing to call.

`l4 check` warns about rules that can't be published, so you can find them before you deploy.

## Options

| Option                | What it does                                                                          |
| --------------------- | ------------------------------------------------------------------------------------- |
| `--name NAME`         | names the deployment                                                                  |
| `--description TEXT`  | says what the rules are for; people and AI agents who connect to them see this        |
| `--no-wait`           | returns after the upload; [l4 deployments](deployments.md) shows when it is `ready`   |
| `--json`              | prints the result as JSON, with `status`, `version`, `functions`, `refused` and `url` |
| `--server URL`        | deploys to your own server                                                            |
| `--api-key-file FILE` | a file with the key for that server                                                   |

## Deploy to your own server

If you run a [jl4-service](../../legalese-cloud/README.md#self-hosted-jl4-service), give its address:

```bash
l4 deploy late-fee.l4 --server http://localhost:8080
```

You don't need the `legalese` command for this. If the server asks for a key, put it in the `L4_API_KEY` environment variable, or in a file you name with `--api-key-file`. `l4` sends a key only over `https`, or to your own machine.

`l4 redeploy`, `l4 deployments` and `l4 undeploy` take the same two options.

## Deploy from CI

A CI job can't sign in through a browser. Give it an API key that may deploy (`l4:deploy`), and your organization's name:

```bash
l4 install legalese --dir "$HOME/.local/bin"
export PATH="$HOME/.local/bin:$PATH"
export LEGALESE_TOKEN=sk_...      # from your CI's secrets
export LEGALESE_ORG=acme

l4 run rules.l4 && l4 redeploy rules.l4
```

## Exit status

| Status | Meaning                                                                                                 |
| ------ | ------------------------------------------------------------------------------------------------------- |
| 0      | deployed, or accepted with `--no-wait`; check for rules under `Left out`                                |
| 1      | not deployed: the file has an error, the name is taken, you are not signed in, or the server refused it |

## Related pages

- [Deploy your rules](../../deploying-rules/exporting-rules-for-deployment.md): the full walk-through, also from VS Code
- [l4 redeploy](redeploy.md), [l4 deployments](deployments.md), [l4 undeploy](undeploy.md)
