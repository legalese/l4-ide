# L4 Notebook for the Claude app

**Draft, 3 December 2026.**
Nobody has installed this file in the Claude app yet.
The installation steps below follow Anthropic's help page as it read on 2 December 2026, and the notebook page has been tried in Chrome only.

## What it is

The L4 Notebook lets you and Claude write legal rules in L4 together.
You talk to Claude as usual, and the rules appear in a notebook that you see in your web browser.
Each cell of the notebook holds a piece of L4, and beside the cells you see a logic map (a ladder diagram) of each decision rule, redrawn as the rules change.
You can type in the notebook yourself; Claude sees your changes, and you see Claude's.
Claude can also bring in laws that are already written in L4, from the public library legalese/commons.

## Installing it

1. In the Claude app, open Settings, then Desktop app, then Manage (next to Extensions), then Advanced settings, then Extension Developer, and choose Install Extension.
2. Pick the file `l4-notebook-0.1.2.mcpb`.
3. If the app asks for a notebook folder, choose one. If you leave it, the notebook goes in a folder called `L4 Notebook` in your Documents folder.
4. If your Mac warns about the file, Anthropic's page says to check Security & Privacy in your Mac's settings.

Then ask Claude, in a chat, to open your L4 Notebook.
Claude gives you a link that starts with `http://127.0.0.1:18790/`; open it in your web browser.

## What stays on your computer

- **Your notebook.** It is kept in the notebook folder as three files: `notebook.l4` (your notebook as plain text, which any text editor opens), `notebook.json` (the same text, with where each cell begins, where you were last working, and a history of who changed which cell, kept to the last 50 changes), and `calls.jsonl` (a record of which of Claude's tools were used, when, and how large the requests were, but not what they said).
- **The checking.** The program that checks and runs the L4 and draws the logic maps runs on your computer. The notebook page carries its own copy, so it keeps working when you are offline.
- **The notebook page.** It is served from your own computer only (`127.0.0.1`), so other computers cannot open it, and other websites open in your browser cannot read or change it. It has no password, so other programs running on your own computer could reach it.

## What leaves your computer

- **To Claude.** Whatever Claude reads from your notebook, or writes into it, passes through your conversation with Claude, just as anything you type to Claude does. The terms of your Claude account apply to it.
- **To GitHub, only when you ask for a law from legalese/commons.** The L4 Notebook then downloads those public files from GitHub. It tells GitHub only which files it wants; nothing from your notebook is sent. GitHub sees your internet address, as with any download.
- **Nothing to Legalese.** The L4 Notebook does not contact Legalese's servers.

If what you are drafting is confidential, the first point is the one that matters: check that you may share the text with Claude before you put it in the notebook.

## Removing it

Remove the L4 Notebook from the same Extensions settings in the Claude app (the exact button has not been checked yet).
Your notebook folder is not removed with it: delete that folder yourself if you want the notebook gone.
