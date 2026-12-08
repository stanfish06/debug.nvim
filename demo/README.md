# Demo

Two small programs with one bug each. Each file's header lists the expected output.

| file | language | symptom |
| --- | --- | --- |
| `orders.py` | Python | order B's invoice has lines from order A |
| `grades.c` | C | scores exactly on a threshold get the lower grade |

## Try it with Claude Code

1. Register the MCP server once (from the repo root):

   ```sh
   claude mcp add dbg -- "$PWD/bin/dbg" mcp
   ```

2. Open Neovim in the repo with dbg loaded (see the main README) and open `demo/orders.py`.
   With Neovim running, the CLI and MCP server attach to it. Without it, they start a headless one.

3. Build the C program (`gcc` comes from `nix develop`):

   ```sh
   mkdir -p demo/build && gcc -g -O0 -o demo/build/grades demo/grades.c
   ```

4. Ask Claude Code, for example:

   - "demo/orders.py prints 3 lines for order B. Use dbg to find out why, and leave breakpoints with notes on the lines I should watch."
   - "demo/build/grades gives 70 a D. Probe the binary search in demo/grades.c and show me where it goes wrong."

Breakpoints the agent sets appear with ◆ and its note. Each stop moves your editor to the current line.
`<leader>dl` opens the console, which logs every agent command and eval result. Press F5 to continue yourself.

## Same thing from a shell

```sh
bin/dbg break demo/orders.py:8 --note "lines grows across calls?"
bin/dbg run demo/orders.py
bin/dbg eval "len(lines)"
bin/dbg continue
bin/dbg probe demo/grades.c:19 score mid lo hi
bin/dbg run demo/build/grades
```
