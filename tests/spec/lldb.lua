-- lldb-dap through the dbg CLI.
local H = require("helpers")

local S

return {
    name = "lldb",
    requires = { "gcc", "lldb-dap" },
    setup = function()
        local err = H.build_fixtures()
        assert(not err, err)
        S = H.server({ c = { adapter = "lldb-dap" } })
    end,
    teardown = function()
        H.dbg(S.sock, "stop")
        S.stop()
    end,
    tests = {
        {
            name = "conditional breakpoint and struct children",
            fn = function()
                H.ok(S.sock, "break", "tests/fixtures/cart.c:10", "--if", "it->price > 20")
                local out = H.ok(S.sock, "run", "tests/fixtures/build/cart")
                H.has(out, "at tests/fixtures/cart.c:10 in line_total")
                out = H.ok(S.sock, "eval", "*it")
                H.has(out, "bag")
                H.match(out, "price.-25")
                H.has(H.ok(S.sock, "continue"), "exited with code 0")
            end,
        },
        {
            name = "segfault",
            fn = function()
                H.ok(S.sock, "clear", "--all")
                local out = H.ok(S.sock, "run", "tests/fixtures/build/crash")
                H.has(out, "SIGSEGV")
                H.has(out, "crash.c:12 in sum")
                H.hasnt(out, "libc")
                H.ok(S.sock, "stop")
            end,
        },
    },
}
