-- gdb (DAP mode) through the dbg CLI, against a headless editor.
local H = require("helpers")

local S

return {
    name = "gdb",
    requires = { "gcc", "gdb" },
    setup = function()
        local err = H.build_fixtures()
        assert(not err, err)
        S = H.server({ c = { adapter = "gdb" } })
    end,
    teardown = function()
        H.dbg(S.sock, "stop")
        S.stop()
    end,
    tests = {
        {
            name = "breakpoint with note, run, locals, next, eval",
            fn = function()
                H.ok(S.sock, "break", "tests/fixtures/cart.c:10", "--note", "per-item total")
                local bl = H.ok(S.sock, "breakpoints")
                H.has(bl, "tests/fixtures/cart.c:10")
                H.has(bl, "per-item total")
                local out = H.ok(S.sock, "run", "tests/fixtures/build/cart")
                H.has(out, "stopped: breakpoint")
                H.has(out, "at tests/fixtures/cart.c:10 in line_total")
                H.match(out, "> 10 |")
                H.has(out, "locals:")
                -- gdb's own breakpoint messages stay out of program output
                H.hasnt(out, "No source file")
                H.hasnt(out, "pending")
                out = H.ok(S.sock, "next")
                H.has(out, "cart.c:11")
                H.match(out, "total: int = 6")
                H.match(H.ok(S.sock, "eval", "it->qty * 10"), "20")
            end,
        },
        {
            name = "probe records every hit until exit",
            fn = function()
                H.ok(S.sock, "clear", "--all")
                H.ok(S.sock, "probe", "tests/fixtures/cart.c:11", "total", "it->name")
                local out = H.ok(S.sock, "continue")
                H.has(out, "exited with code 0")
                -- set while stopped on line 11 of the first call, so only items 2 and 3 hit it
                H.match(out, "probe #%d+ tests/fixtures/cart.c:11  2 hits")
                H.match(out, '12%s+0x%x+ "book"')
                H.hasnt(out, "Breakpoint 2 at")
                -- C stdout is block-buffered off a tty: both lines arrive at exit
                H.has(out, "items: 3")
                H.has(out, "total: 43")
            end,
        },
        {
            name = "until, step in and out",
            fn = function()
                H.ok(S.sock, "clear", "--all")
                H.ok(S.sock, "break", "main")
                H.has(H.ok(S.sock, "run", "tests/fixtures/build/cart"), "in main")
                H.has(H.ok(S.sock, "until", "tests/fixtures/cart.c:30"), "cart.c:30")
                H.has(H.ok(S.sock, "step", "in"), "in cart_total")
                local out = H.ok(S.sock, "step", "out")
                H.has(out, "in main")
                H.has(H.ok(S.sock, "stack"), "main")
                H.ok(S.sock, "stop")
            end,
        },
        {
            name = "segfault names the signal",
            fn = function()
                H.ok(S.sock, "clear", "--all")
                local out = H.ok(S.sock, "run", "tests/fixtures/build/crash")
                H.has(out, "stopped: signal (SIGSEGV)")
                H.has(out, "at tests/fixtures/crash.c:12 in sum")
                H.has(H.ok(S.sock, "eval", "head"), "0x0")
                H.ok(S.sock, "stop")
            end,
        },
    },
}
