# dbg.nvim

A debugger for Neovim 0.12+ that you and a coding agent drive together. It includes its own Debug Adapter Protocol client and speaks to gdb, lldb-dap and debugpy. The same commands work in four places:

- `:Dbg` in the editor
- keymaps
- the `dbg` shell command
- an MCP server

An agent can set breakpoints with notes, run the program, step and evaluate. You see each of those actions in your editor as it happens.

Languages: Python (debugpy) and C (gdb on Linux, lldb-dap on macOS).

## Setup

```lua
-- lazy.nvim
{
  dir = "~/Git/debug.nvim",
  config = function()
    require("dbg").setup({ languages = { "python", "c" } })
  end,
}
```

Missing adapters install on first use through mise (`pipx:debugpy`) or nix (`nix build`). You can also run `:Dbg install`. `:Dbg doctor` and `:checkhealth dbg` show what each language resolved to. Adapters already on `PATH` win, which includes the ones from this repo's `nix develop` shell.

Put the CLI on your `PATH`:

```sh
ln -s ~/Git/debug.nvim/bin/dbg ~/.local/bin/dbg
```

## Using it in the editor

| key | action |
| --- | --- |
| F5 / `<leader>dc` | continue (starts the current file when nothing runs) |
| S-F5 / `<leader>dx` | stop |
| F9 / `<leader>db` | toggle breakpoint |
| `<leader>dB` | conditional breakpoint |
| F10 / `<leader>dn` | step over |
| F11 / `<leader>di` | step in |
| S-F11 / `<leader>do` | step out |
| `<leader>dC` | run to cursor |
| `<leader>de`, `<leader>dk` | evaluate the word or visual selection in a float |
| `<leader>dl` | console: program output, agent actions, an eval prompt |
| `<leader>dp` | probe the current line |

dbg doesn't replace keys that are already mapped. Set `keys = false` to skip all of them, or map one key to `false`.

Signs: ● breakpoint, ◆ set by an agent, ◐ conditional, ◇ logpoint, ◎ probe, ○ rejected by the adapter, ▶ current line. A note appears at the end of its line. When the program stops, each variable's value is shown inline after the line that uses it. A value that changed since the last stop is highlighted.

Every command is also a `:Dbg` subcommand, e.g. `:Dbg break app.py:42 --if "n > 3"` or `:Dbg run ./build/app -- --verbose`. `:Dbg help` lists them. Breakpoints are saved per working directory.

## CLI

```sh
dbg break src/cart.py:12 --note "qty is read here"
dbg run src/cart.py            # waits for the first stop, prints a snapshot
dbg next                       # step over; also: step in|out, until FILE:LINE, continue
dbg eval "items[0]"
dbg probe src/cart.c:40 total it->qty   # record values on every hit, without stopping
dbg continue                   # exit report with probe tables and program output
dbg help break
```

`dbg` attaches to a Neovim it finds in this order:

1. `--server ADDR` or `$DBG_SERVER`
2. `$NVIM` (inside a `:terminal`)
3. the running Neovim whose working directory best matches yours

If none is running, it starts a headless Neovim. You can watch that one with `nvim --remote-ui --server <addr>`. `dbg server` prints the address. `--json` returns the structured data as well as the text.

## MCP

```sh
claude mcp add dbg -- ~/Git/debug.nvim/bin/dbg mcp
```

The MCP tools have the same names as the CLI commands. Actions carry the client's name (e.g. `claude-code`), which shows in the console, on its breakpoints and in `dbg breakpoints`. `run`, `continue`, `step` and `until` return a snapshot of the stop:

- location and source excerpt
- stack and locals
- watches and new probe hits
- program output since the last report

`install` and `toggle` are for the user only. With `agent = { allow = "propose" }`, agents can only set breakpoints and probes and read state. They can't launch, step or evaluate.

See [demo/](demo/) for two buggy programs to try this on.

## Configuration

Defaults, abridged (full list in `:h dbg-config` and `lua/dbg/config.lua`):

```lua
require("dbg").setup({
  languages = { "python", "c" },
  auto_install = true,
  install = { backends = { "mise", "nix" } },
  python = { adapter = "debugpy", interpreter = nil, just_my_code = true, env = {} },
  c = { adapter = "gdb", build = nil },        -- build: shell command run before each launch
  adapters = {},                               -- e.g. { gdb = { command = { "gdb", "-q", "--interpreter=dap" } } }
  ui = { follow = true, inline_values = true, notes = true },
  agent = { allow = "full", notify = true },
  snapshot = { context = 3, frames = 8, max_vars = 25, max_value = 120, output_lines = 20 },
  timeout = 30,
  persist = true,
})
```

## Development

```sh
mise run deps     # neovim nightly, stylua, lua-language-server, lefthook + git hooks
mise run test     # inside nix develop: unit, gdb, lldb-dap, debugpy, MCP and tmux UI specs
mise run test gdb # filter by spec or test name
mise run lint     # stylua --check + lua-language-server
mise run fmt
```

`DBG_TRACE=1` logs every DAP message to `stdpath("log")/dbg.log` (`:Dbg log` opens it). `DBG_TEST_KEEP_CAPTURES=DIR mise run test ui` saves the tmux screen captures.
