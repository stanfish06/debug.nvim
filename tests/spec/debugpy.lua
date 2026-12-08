-- debugpy through the dbg CLI.
local H = require("helpers")

local S

return {
    name = "debugpy",
    requires = { "debugpy-adapter" },
    setup = function()
        S = H.server({ python = { interpreter = "python3" } })
    end,
    teardown = function()
        H.dbg(S.sock, "stop")
        S.stop()
    end,
    tests = {
        {
            name = "breakpoint, locals, step out, watch, eval",
            fn = function()
                H.ok(S.sock, "break", "tests/fixtures/cart.py:3", "--note", "qty read here")
                local out = H.ok(S.sock, "run", "tests/fixtures/cart.py")
                H.has(out, "stopped: breakpoint")
                H.has(out, "at tests/fixtures/cart.py:3 in line_total")
                H.has(out, "price: int = 3")
                H.has(out, "items: 3")
                H.ok(S.sock, "watch", "item['name']")
                out = H.ok(S.sock, "step", "out")
                H.has(out, "in cart_total")
                H.has(out, "item['name'] = 'pen'")
                H.match(H.ok(S.sock, "eval", "total + 100"), "100")
            end,
        },
        {
            name = "statement eval and probe to exit",
            fn = function()
                H.ok(S.sock, "clear", "--all")
                H.ok(S.sock, "watch", "--remove", "item['name']")
                H.ok(S.sock, "eval", "discount_seen = True")
                H.ok(S.sock, "probe", "tests/fixtures/cart.py:4", "price", "qty")
                local out = H.ok(S.sock, "continue")
                H.has(out, "exited with code 0")
                H.match(out, "probe #%d+ tests/fixtures/cart.py:4  2 hits")
                H.match(out, "25%s+1")
                H.has(out, "total: 38.70")
            end,
        },
        {
            name = "uncaught exception",
            fn = function()
                H.ok(S.sock, "clear", "--all")
                local out = H.ok(S.sock, "run", "tests/fixtures/crash.py")
                H.has(out, "ZeroDivisionError")
                H.has(out, "tests/fixtures/crash.py:2 in ratio")
                H.has(out, "total: int = 0")
                H.ok(S.sock, "stop")
            end,
        },
    },
}
