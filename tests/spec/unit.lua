-- In-process tests for argument parsing, probe output filtering and the ops table.
local H = require("helpers")

local function eq(a, b)
    assert(vim.deep_equal(a, b), ("expected %s, got %s"):format(vim.inspect(b), vim.inspect(a)))
end

return {
    name = "unit",
    tests = {
        {
            name = "split handles quotes and escapes",
            fn = function()
                local split = require("dbg.cli.args").split
                eq(split([[break a.py:3 --note "two words" --if 'x > 1']]), {
                    "break",
                    "a.py:3",
                    "--note",
                    "two words",
                    "--if",
                    "x > 1",
                })
                eq(split([[eval a\ b "q\"x"]]), { "eval", "a b", 'q"x' })
            end,
        },
        {
            name = "parse maps flags and positionals by op params",
            fn = function()
                local ops = require("dbg.ops")
                local parse = require("dbg.cli.args").parse
                local a = assert(parse(ops.resolve("break"), { "cart.py:3", "--note", "why", "--if=x > 1" }))
                eq(a.location, "cart.py:3")
                eq(a.note, "why")
                eq(a.condition or a["if"], "x > 1")
                local p =
                    assert(parse(ops.resolve("probe"), { "cart.c:10", "total", "it->qty", "--max", "5" }))
                eq(p.exprs, { "total", "it->qty" })
                local s = assert(parse(ops.resolve("step"), { "in", "--count", "2", "--no-wait" }))
                eq(s.kind, "in")
                eq(s.wait, false)
                local _, err = parse(ops.resolve("break"), { "--bogus" })
                assert(err and err:find("unknown option", 1, true), err)
            end,
        },
        {
            name = "probe filter records hits and strips markers",
            fn = function()
                local probes = require("dbg.probes")
                probes.items[900] = {
                    id = 900,
                    ---@diagnostic disable-next-line: missing-fields
                    bp = { id = -1, path = H.tmp .. "/none.py", line = 1 },
                    exprs = { "a", "b" },
                    max = 2,
                    hits = {},
                    count = 0,
                }
                local out = probes.filter(nil, "before\n\30dbgp:900\31" .. "1\31two\30\nafter\n")
                eq(out, "before\nafter\n")
                probes.filter(nil, "\30dbgp:900\31" .. "3\31four\30\n")
                probes.filter(nil, "\30dbgp:900\31" .. "5\31six\30\n")
                local p = probes.items[900]
                eq(p.count, 2)
                eq(p.done, true)
                eq(p.hits[2].values, { "3", "four" })
                local table_lines = probes.render(p, H.tmp)
                assert(table_lines[1]:find("2 hits", 1, true), table_lines[1])
                probes.items[900] = nil
            end,
        },
        {
            name = "every agent op has an MCP schema",
            fn = function()
                local tools = require("dbg.ops").mcp_tools()
                local names = {}
                for _, t in ipairs(tools) do
                    names[t.name] = true
                    assert(t.inputSchema and t.inputSchema.type == "object", t.name)
                    assert(t.description and #t.description > 10, t.name)
                end
                assert(
                    names["break"] and names.run and names.probe and names.step,
                    vim.inspect(vim.tbl_keys(names))
                )
                assert(not names.install and not names.toggle, "user-only ops leaked into MCP")
            end,
        },
    },
}
