# Emacs Configuration for L4

This directory contains Emacs configuration for L4 language support with LSP integration.

## Prerequisites

1. **Emacs Prelude** - This guide assumes you're using [Emacs Prelude](https://github.com/bbatsov/prelude)

2. **Install `l4` and `jl4-lsp`**, the language server:

   ```bash
   curl -fsSL https://legalese.com/l4/install.sh | sh
   ```

   Or build `l4` from a checkout of this repository. It is the language server when it is started as `jl4-lsp`, so link that name to it:

   ```bash
   cabal install exe:l4 --overwrite-policy=always
   ln -sf l4 ~/.cabal/bin/jl4-lsp
   ```

3. **Ensure jl4-lsp is on your PATH**:
   ```bash
   which jl4-lsp
   # Should output something like: ~/.local/bin/jl4-lsp
   ```

## Installation

Copy `l4-mode.el` to your Prelude personal directory:

```bash
cp l4-mode.el ~/.emacs.d/personal/
```

Prelude automatically loads all `.el` files in `~/.emacs.d/personal/`, and lsp-mode is preconfigured. That's it—open any `.l4` file and LSP will start automatically.

## Features

Once configured, you'll have access to:

- **Syntax highlighting** for L4 keywords and types
- **Diagnostics** (errors and warnings) as you type
- **Go to definition** (`M-.`)
- **Hover documentation** (hover over symbols to see their types)
- **Code completion**
- **Code actions** (quick fixes and refactorings)

## Usage

1. Open any `.l4` file
2. L4 mode will activate automatically
3. The LSP server will start and provide features

## Troubleshooting

### LSP server not starting

Check that `jl4-lsp` is on your PATH:

```bash
which jl4-lsp
```

If it's not found, add the folder it is in to your PATH: `~/.local/bin`, or `~/.cabal/bin` if you built it. Create or edit `~/.emacs.d/personal/preload/path-config.el`:

```elisp
(setenv "PATH" (concat (getenv "HOME") "/.local/bin:" (getenv "PATH")))
(add-to-list 'exec-path (concat (getenv "HOME") "/.local/bin"))
```

### Custom jl4-lsp location

If you need to specify a custom path to jl4-lsp, add to your personal config:

```elisp
(with-eval-after-load 'lsp-mode
  (lsp-register-client
   (make-lsp-client
    :new-connection (lsp-stdio-connection "/custom/path/to/jl4-lsp")
    :major-modes '(l4-mode)
    :language-id "l4"
    :notification-handlers (ht ("l4/directiveResultsUpdated" #'ignore)
                               ("l4/fileChecked" #'ignore))
    :server-id 'jl4-lsp)))
```

Keep the `:notification-handlers` lines when you copy this.
Without them, lsp-mode warns `Unknown notification: l4/fileChecked` and `Unknown notification: l4/directiveResultsUpdated` after every check.
The server sends both of its own accord.
`l4/directiveResultsUpdated` carries the results of `#EVAL` and the like, which VS Code shows inline, and `l4/fileChecked` says that a file has been checked.
Diagnostics reach Emacs the ordinary way, so ignoring both loses nothing.
`etc/l4-mode.el` already has them.

### Viewing LSP logs

- View logs: `M-x lsp-workspace-show-log`
- View workspace: `M-x lsp-describe-session`

## Using eglot instead of lsp-mode

If you're not using Prelude, or prefer eglot (built into Emacs 29+), add to your config:

```elisp
(add-hook 'l4-mode-hook 'eglot-ensure)
```

For eglot debugging:

- View events: `M-x eglot-events-buffer`
- View stderr: `M-x eglot-stderr-buffer`

## Customization

Add customizations to `~/.emacs.d/personal/l4-config.el`:

```elisp
;; Disable code lenses ("Visualize | Simplify and Visualize" links)
(add-hook 'l4-mode-hook (lambda () (setq-local lsp-lens-enable nil)))

;; Change indentation width (default: 2 spaces)
(add-hook 'l4-mode-hook
          (lambda ()
            (setq tab-width 4)))

;; Enable line numbers
(add-hook 'l4-mode-hook 'display-line-numbers-mode)
```

## Contributing

If you improve this Emacs configuration, please contribute it back to the project!
