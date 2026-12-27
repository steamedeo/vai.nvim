# vai.nvim

Ask for a change, keep typing, review the result. All inside Neovim, using the AI CLI you already have: **Claude Code** or **GitHub Copilot CLI**.

*vai* is Italian for "go".

> **Early version.** Expect rough edges, and use it on code that is under version control. Copilot CLI support has had little testing so far.

```vim
:vai add type hints                 " change the selected lines
:vai ?where do we apply discounts   " find places in the project
:vai ?how are discounts calculated  " get an explanation
:vai +free shipping over 50 euros   " plan a change across several files
```

## Why

- **The AI only reads.** It gets file read and search tools, no edits and no shell. The plugin applies the changes.
- **You stay in control.** Every edit is one undo away, and changes across files need your approval first.
- **You keep working.** Requests run in the background, several at once.
- **No new account or API key.** It runs the CLI you are already logged in to.

## Requirements

- Neovim 0.11 or newer
- [Claude Code](https://code.claude.com/docs) (`claude`) or [Copilot CLI](https://docs.github.com/copilot/how-tos/copilot-cli) (`copilot`) in your PATH, logged in

## Install

With [lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{
  "steamedeo/vai.nvim",
  lazy = false,
  opts = {
    provider = "claude", -- or "copilot"
    key = "<leader>v",
  },
}
```

Then run `:checkhealth vai`.

### Try it without installing

This opens a throwaway project with your real CLI and ignores your own Neovim config:

```
git clone https://github.com/steamedeo/vai.nvim
cd vai.nvim
nvim --clean -u tests/try.lua
```

## Commands

| Type | What it does |
|---|---|
| `:vai add type hints` | Changes the selected lines, or the current line |
| `:vai ?where is auth handled` | Finds places in the project and opens them in quickfix |
| `:vai ?how does auth work` | Explains it in a window. `q` closes it, `:copen` lists the places in the code |
| `:vai +move auth to JWT` | Plans and runs a change across several files |
| `:vai +` | Reopens the current plan |
| `... #clip` | Attaches the image on the clipboard, such as a screenshot. Works with all of the above |
| `:vai!` | Stops all running requests |
| `:vai @copilot` | Switches CLI (`@claude` to go back) |

With `key` set, select lines and press it to change them, or press it in normal mode to ask a question.

To show the AI a screenshot, copy it (Win+Shift+S on Windows) and add `#clip` anywhere in the request: `:vai ?why does checkout crash #clip`. If the clipboard holds no image, nothing is sent. On macOS it uses `pngpaste` if installed, otherwise `osascript`; on Linux it needs `wl-paste` or `xclip`.

To create a file, open it with `:e path/new_file.py` and run `:vai <what it should contain>`.

## Bigger changes: plan, run, review

`:vai +goal` asks which files to create or change and opens the plan:

```
1. shop/models.py: add dataclass Item(name, price, qty)
2. shop/cart.py (after 1): use Item in subtotal and checkout
```

**Plan.** Edit it like any text: reword a line, delete it, add one. `(after 1)` means "needs the result of step 1". Press Enter to run.

**Run.** Steps run in parallel, 4 at a time, unless one waits for another. You can keep working, `:vai +` brings the plan back.

**Review.** Nothing is applied until you accept it:

| Key | What it does |
|---|---|
| `Enter` | Diff of this file. Then `a` accept, `x` reject, `q` back |
| `a` / `A` | Accept this file / all ready files |
| `S` | Accept all ready files and save them |
| `x` | Reject, or cancel a running step |
| `r` | Run this step again |
| `q` | Close the window, `:vai +` reopens it |

`a` and `A` change the files in Neovim without saving, so you can still look around. Save with `S` or `:wa`. The plan closes by itself once every step is reviewed and saved.

- Rejecting a step also takes back the steps built on it.
- If a file changed after the AI read it, accepting is refused. Press `r` to redo it on the new text.
- One line per file. Files can be created and changed, not deleted or renamed.
- Files outside the project folder are refused.
- The plan lives in memory and is lost when you quit Neovim.

## Good to know

- **Project rules come first.** vai asks the AI to follow your `CLAUDE.md`, `AGENTS.md` and the documents they point to, and to read the relevant ones first. If it does not do what you asked, for example because the request breaks a documented rule, vai shows its reason: in the message when it is short, in a window when it is long (`q` closes it). In a plan, notes appear in the plan window.
- **Saving is up to you.** Changes stay unsaved until you use `:w`, `:wa`, or `S` in a plan.
- **Your edits win.** If you change the same lines while vai works, your text stays and the answer is yanked, so you can paste it with `p`.
- **Closed files are fine.** The file is loaded again in the background and gets the change, unsaved.
- **Whole lines only.** Selecting part of a line changes the whole line.
- **Unsaved files:** the CLI reads other files from disk, so save them first if they matter for the task.
- **Quitting Neovim** stops all running requests.
- **Privacy and cost.** Your code and prompts go to the provider of the CLI you use, and count towards your plan there. So do screenshots attached with `#clip`.

## Options

| Option | Default | Meaning |
|---|---|---|
| `provider` | `"claude"` | CLI to use |
| `models` | `{}` | Model per CLI, e.g. `{ claude = "sonnet" }` |
| `key` | none | Shortcut: change (visual) and ask (normal) |
| `max_parallel` | `4` | Plan steps that run at the same time |
| `timeout` | `180000` | Milliseconds before a request is stopped |
| `context_lines` | `100` | Lines sent above and below the selection |

## Development

| File | Role |
|---|---|
| `lua/vai/providers.lua` | Flags for each CLI. Add a new CLI here |
| `lua/vai/prompt.lua` | Prompts and answer parsing, no editor state |
| `lua/vai/plan.lua` | Plan, run and review across files |
| `lua/vai/runner.lua` | Runs the CLI |
| `lua/vai/init.lua` | Single edits, questions and setup |

Run the tests. They use a fake CLI, so no login is needed:

```
nvim --headless -u NONE -l tests/run.lua
```

Bug reports are welcome. Please include the output of `:checkhealth vai` and `:messages`.

## Credits

Inspired by [ThePrimeagen/99](https://github.com/ThePrimeagen/99), written from scratch.

## License

[MIT](LICENSE)
