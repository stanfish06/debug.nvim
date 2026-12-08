-- MCP server: handshake, tool list, a debug flow, author labels and user-only ops.
local H = require("helpers")

local S, M

return {
    name = "mcp",
    requires = { "debugpy-adapter" },
    setup = function()
        S = H.server({ python = { interpreter = "python3" } })
        M = H.mcp(S.sock)
    end,
    teardown = function()
        M.close()
        H.dbg(S.sock, "stop")
        S.stop()
    end,
    tests = {
        {
            name = "initialize and tools/list",
            fn = function()
                local r = M.request("initialize", {
                    protocolVersion = "2025-06-18",
                    capabilities = vim.empty_dict(),
                    clientInfo = { name = "test-agent", version = "1" },
                })
                assert(r.result, vim.inspect(r))
                assert(r.result.protocolVersion == "2025-06-18", r.result.protocolVersion)
                assert(r.result.instructions:find("probe", 1, true))
                M.notify("notifications/initialized")
                local names = {}
                for _, t in ipairs(M.request("tools/list").result.tools) do
                    names[t.name] = true
                end
                assert(names["break"] and names.run and names.step and names.eval, vim.inspect(names))
            end,
        },
        {
            name = "break, run, step, stop",
            fn = function()
                M.tool("break", { location = "tests/fixtures/cart.py:3", note = "qty read here" })
                local bl = H.ok(S.sock, "breakpoints")
                H.has(bl, "test-agent")
                H.has(bl, "qty read here")
                local out = M.tool("run", { target = "tests/fixtures/cart.py" })
                H.has(out, "at tests/fixtures/cart.py:3 in line_total")
                -- two steps over: line 4, then back in the caller with the return value
                out = M.tool("step", { kind = "over", count = 2 })
                H.has(out, "at tests/fixtures/cart.py:10 in cart_total")
                H.has(out, "(return) line_total: int = 6")
                H.has(M.tool("stop"), "")
            end,
        },
        {
            name = "user-only ops are refused",
            fn = function()
                local text, is_err = M.tool("install")
                assert(is_err, text)
            end,
        },
    },
}
