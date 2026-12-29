# l4 install

Installs the `legalese` command, which signs you in to [Legalese Cloud](https://legalese.cloud). You need it once, before your first [l4 deploy](deploy.md).

```bash
l4 install legalese
legalese login
```

`legalese login` asks how you want to sign in, and you choose your organization on the sign-in page. After that, `l4` deploys as you. Check who you are signed in as with `legalese whoami`.

This works on macOS and Linux. On Windows, deploy from [the VS Code extension](../../deploying-rules/exporting-rules-for-deployment.md#step-3-deploy).

## Good to know

- **To upgrade,** run `l4 install legalese` again.
- **It installs into** `/usr/local/bin` if you may write there, and otherwise into `~/.local/bin`. `--dir FOLDER` picks another folder. If the folder is not on your PATH, the command tells you.
- **The download is checked** against its published checksum before it is installed.
- **On a machine without a browser,** such as a server, sign in with `legalese login --device`.

## What else `legalese` does

It also finds and runs the rules you deployed, from the terminal: see [The `legalese` command](../../legalese-cloud/ai-agents.md#the-legalese-command-shell-and-ci).

## Exit status

| Status | Meaning                                                                 |
| ------ | ----------------------------------------------------------------------- |
| 0      | installed                                                               |
| 1      | nothing was installed, or it could not be written; the message says why |
