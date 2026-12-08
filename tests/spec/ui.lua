-- Editor UI in a real terminal: Neovim runs in a tmux pane, the dbg CLI drives it, capture-pane
-- reads the screen. Set DBG_TEST_KEEP_CAPTURES=DIR to save each capture for review.
local H = require("helpers")

local T = {}
local tmux_sock = "dbgtest-" .. vim.uv.os_getpid()

local function tmux(...)
    local r = vim.system({ "tmux", "-L", tmux_sock, "-f", "/dev/null", ... }, { text = true }):wait()
    return r.stdout or "", r.code
end

--- Screen text; when pat is given, wait until it shows up (the editor redraws asynchronously).
local function screen(name, pat)
    local text = ""
    vim.wait(5000, function()
        text = tmux("capture-pane", "-p", "-t", "ui")
        return not pat or text:find(pat, 1, true) ~= nil
    end, 50)
    local keep = vim.env.DBG_TEST_KEEP_CAPTURES
    if keep and keep ~= "" then
        vim.fn.mkdir(keep, "p")
        vim.fn.writefile(vim.split(text, "\n"), ("%s/%s.txt"):format(keep, name))
    end
    return text
end

local function line_with(text, needle)
    for l in text:gmatch("[^\n]+") do
        if l:find(needle, 1, true) then
            return l
        end
    end
    error(("no screen line with %q:\n%s"):format(needle, text), 2)
end

return {
    name = "ui",
    requires = { "tmux", "gcc", "gdb" },
    setup = function()
        local err = H.build_fixtures()
        assert(not err, err)
        T.sock = H.tmp .. "/ui.sock"
        local env = {}
        for k, v in pairs(H.env) do
            env[#env + 1] = k .. "=" .. v
        end
        local nvim = table.concat({
            "env",
            table.concat(env, " "),
            vim.fn.shellescape(vim.v.progpath),
            "--clean",
            "--listen",
            vim.fn.shellescape(T.sock),
            "--cmd",
            vim.fn.shellescape("set rtp^=" .. H.root),
            "-c",
            vim.fn.shellescape("lua require('dbg').setup({ persist = false, c = { adapter = 'gdb' } })"),
            "tests/fixtures/cart.c",
        }, " ")
        local _, code = tmux("new-session", "-d", "-s", "ui", "-x", "110", "-y", "32", "-c", H.root, nvim)
        assert(code == 0, "tmux new-session failed")
        T.tmux_path = vim.trim((tmux("display-message", "-p", "#{socket_path}")))
        assert(
            vim.wait(5000, function()
                return vim.uv.fs_stat(T.sock) ~= nil
            end, 20),
            "nvim in tmux did not start"
        )
    end,
    teardown = function()
        H.dbg(T.sock, "stop")
        tmux("kill-server")
        -- kill-server leaves the socket file behind
        if T.tmux_path and T.tmux_path ~= "" then
            os.remove(T.tmux_path)
        end
    end,
    tests = {
        {
            name = "agent breakpoint shows its sign and note",
            fn = function()
                H.ok(T.sock, "break", "tests/fixtures/cart.c:10", "--note", "per-item total")
                local s = screen("1-break", "per-item total")
                local l = line_with(s, "int total = it->price")
                H.has(l, "◆")
                H.has(l, "per-item total")
            end,
        },
        {
            name = "stop marks the current line and shows inline values",
            fn = function()
                H.ok(T.sock, "run", "tests/fixtures/build/cart")
                H.ok(T.sock, "next")
                local s = screen("2-stopped", "total = 6")
                H.has(line_with(s, "return total;"), "▶")
                H.has(s, "total = 6")
            end,
        },
        {
            name = "console logs the agent's actions",
            fn = function()
                H.ok(T.sock, "eval", "it->qty")
                local nvim_cmd = "lua require('dbg.ui.console').toggle()"
                vim.system({
                    vim.v.progpath,
                    "--server",
                    T.sock,
                    "--remote-expr",
                    ("execute(%q)"):format(nvim_cmd),
                }):wait()
                local s = screen("3-console", "eval it->qty")
                -- one entry per line, result echoed under the eval
                H.has(line_with(s, "[agent] step over"), "[agent] step over")
                H.hasnt(line_with(s, "[agent] step over"), "eval")
                H.match(s, "%[agent%] eval it%->qty\n%s+int: 2")
                H.has(s, "[agent] break tests/fixtures/cart.c:10")
            end,
        },
        {
            name = "ending the session clears the current line",
            fn = function()
                H.ok(T.sock, "stop")
                local s
                vim.wait(5000, function()
                    s = screen("4-ended")
                    return not s:find("▶", 1, true)
                end, 100)
                H.hasnt(s, "▶")
                H.has(s, "◆")
            end,
        },
    },
}
