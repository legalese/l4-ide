# l4 lsp

Runs the L4 language server, which gives an editor its errors, hovers, completion and go-to-definition. You only need it to connect an editor other than VS Code: the [VS Code extension](https://marketplace.visualstudio.com/items?itemName=Legalese.l4-vscode) starts it for you.

```bash
l4 lsp
```

Your editor runs this command and talks to it over standard input and output. If you type it in a terminal, it waits for an editor; press Ctrl+C to stop it.

## Connect an editor

Any editor that supports the [Language Server Protocol](https://microsoft.github.io/language-server-protocol/) works. Give it:

| Setting           | Value                   |
| ----------------- | ----------------------- |
| command           | `l4`                    |
| arguments         | `lsp`                   |
| file type         | files that end in `.l4` |
| working directory | your project's folder   |

For example, in Neovim 0.11 or later, add this to `init.lua`:

```lua
vim.filetype.add({ extension = { l4 = 'l4' } })
vim.lsp.config('l4', { cmd = { 'l4', 'lsp' }, filetypes = { 'l4' }, root_markers = { '.git' } })
vim.lsp.enable('l4')
```

If the editor can't find `l4`, use its full path, which `which l4` prints.

An older setup may start `jl4-lsp` instead. The install script still provides that name, for the same program.

## Options

| Option             | What it does                                                                                    |
| ------------------ | ----------------------------------------------------------------------------------------------- |
| `--cwd FOLDER`     | the project's folder; otherwise the current one                                                 |
| `--max-analyses N` | how many checks, such as [verify](verify.md) or [prove](prove.md), may run at once; others wait |
| `ws`               | talks over a WebSocket instead: `l4 lsp ws --host localhost --port 8007`                        |

## Related pages

- [Error messages](../../../reference/errors/README.md): what the messages in your editor mean
