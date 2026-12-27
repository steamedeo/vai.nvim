# vai.nvim

Ask for a change, keep typing, review the result. All inside Neovim, using the AI CLI you already have: **Claude Code** or **GitHub Copilot CLI**. *vai* is Italian for "go".

> **Early version.** Use it on code under version control. Copilot CLI support has had little testing so far.

## Cheatsheet

| To | Type |
|---|---|
| Change the selected lines, or the current line | `:vai add type hints` |
| Find where something is | `:vai ?where is auth handled` |
| Understand how something works | `:vai ?how does auth work` |
| Change several files | `:vai +move auth to JWT` |
| Reopen the plan | `:vai +` |
| Show a screenshot | Copy it, then add `#clip` to any request |
| Write a new file | `:e path/new.py`, then `:vai what it should contain` |
| Stop everything | `:vai!` |
| Switch CLI | `:vai @copilot`, `:vai @claude` |

- **After an edit:** `u` undoes it, `:w` saves it.
- **With `key = "<leader>v"`:** select lines and press it to change them, or press it with nothing selected to ask a question.
- **In a plan:** `Enter` runs it, then shows a diff · `a` accept · `A` accept all · `S` accept all and save · `x` reject · `r` run again · `q` close.
- **In an answer window:** `q` or `Esc` closes it, `:copen` lists the places in the code.

## Install

You need Neovim 0.11 or newer, and [Claude Code](https://code.claude.com/docs) (`claude`) or [Copilot CLI](https://docs.github.com/copilot/how-tos/copilot-cli) (`copilot`) installed and logged in.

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

Then run `:checkhealth vai`. To update, run `:Lazy update vai.nvim`.

To try it first, without touching your config, this opens a throwaway project:

```
git clone https://github.com/steamedeo/vai.nvim
cd vai.nvim
nvim --clean -u tests/try.lua
```

## How it works

vai runs your CLI in the background and gives the AI read and search tools only: it cannot edit files or run commands. vai applies the answer itself, so every change goes through Neovim and your undo history. Requests run in parallel, so you can keep working.

### Edits

vai sends the selected lines, plus 100 lines above and below, and replaces the selection with the answer.

- **Imports come along.** If the new code needs an import, the AI adds it to the file too, in the same undo step. If vai cannot place it, it tells you what to add.
- **Your edits win.** If you change the same lines while vai works, your text stays and the answer is yanked: paste it with `p`.
- **Closed files are fine.** vai loads the file again and puts the change there, unsaved.
- **Whole lines only.** Selecting part of a line changes the whole line.
- **Save other files first** if they matter for the task: the AI reads them from disk.

### Questions

`:vai ?` reads the whole project. "Where" questions open the places in the quickfix list. Other questions open a written explanation in a floating window, and the places it mentions go to quickfix. The window closes when you leave it.

### Plans

`:vai +goal` asks which files to create or change, and opens the plan as plain text:

```
1. shop/models.py: add dataclass Item(name, price, qty)
2. shop/cart.py (after 1): use Item in subtotal and checkout
```

1. **Plan.** Edit it like any text: reword, delete or add lines. `(after 1)` means "needs the result of step 1". Indented lines under a step are notes for that step. Press `Enter` to run.
2. **Run.** Steps run 4 at a time, unless one waits for another. Close the window and keep working; `:vai +` brings it back.
3. **Review.** Nothing changes until you accept. `Enter` shows the diff of a file. `a` and `A` change the files in Neovim without saving; `S` or `:wa` saves them. The plan closes once everything is reviewed and saved.

Rejecting a step also takes back the steps built on it. If a file changed after the AI read it, accepting is refused: press `r` to redo it. Files can be created and changed, not deleted or renamed, and only inside the project folder. The plan is lost when you quit Neovim.

### Screenshots

Copy an image (Win+Shift+S on Windows) and add `#clip` anywhere in an edit, question or plan:

```vim
:vai ?why does checkout crash #clip
```

If the clipboard holds no image, nothing is sent. Windows uses PowerShell, macOS `pngpaste` or `osascript`, Linux `wl-paste` or `xclip`. The image is kept in Neovim's temp folder until you quit.

### Project rules

Every request asks the AI to follow your `CLAUDE.md`, `AGENTS.md` and the documents they point to. When it does not do what you asked, for example because that would break a documented rule, vai shows why: in the message, or in a window when the note is long.

### Privacy and cost

Your code, prompts and screenshots go to the provider of your CLI and count towards your plan there. Quitting Neovim stops all running requests.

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
| `lua/vai/init.lua` | Single edits, questions and setup |
| `lua/vai/plan.lua` | Plan, run and review across files |
| `lua/vai/clip.lua` | `#clip`: the clipboard image |
| `lua/vai/runner.lua` | Runs the CLI |

The tests use a fake CLI, so no login is needed:

```
nvim --headless -u NONE -l tests/run.lua
```

Bug reports are welcome. Please include the output of `:checkhealth vai` and `:messages`.

## Credits

Inspired by [ThePrimeagen/99](https://github.com/ThePrimeagen/99), written from scratch.

## License

[MIT](LICENSE)
