-- Shared helpers for the e2e specs: headless debug servers, the dbg CLI, MCP over a pipe.
local H = {}

H.root = vim.fs.dirname(vim.fs.dirname(vim.fs.normalize(debug.getinfo(1, "S").source:sub(2))))
H.fixtures = H.root .. "/tests/fixtures"
H.build = H.fixtures .. "/build"
-- per-run scratch dir for sockets and state; removed by run.lua
H.tmp = vim.fn.tempname()
vim.fn.mkdir(H.tmp, "p")

-- env for every child nvim: isolated state/data so tests never touch the user's breakpoints or logs
H.env = {
    XDG_STATE_HOME = H.tmp .. "/state",
    XDG_RUNTIME_DIR = H.tmp .. "/run",
    DBG_NVIM = vim.v.progpath,
}

function H.which(bin)
    return vim.fn.executable(bin) == 1
end

--- Compile the C fixtures with debug info; returns nil or an error message.
function H.build_fixtures()
    vim.fn.mkdir(H.build, "p")
    for _, name in ipairs({ "cart", "crash" }) do
        local r = vim.system(
            { "gcc", "-g", "-O0", "-o", H.build .. "/" .. name, H.fixtures .. "/" .. name .. ".c" },
            { text = true }
        ):wait()
        if r.code ~= 0 then
            return ("gcc %s.c failed: %s"):format(name, r.stderr)
        end
    end
end

local n_servers = 0

--- Start a headless Neovim with dbg set up by cfg; returns {sock, stop}.
function H.server(cfg)
    n_servers = n_servers + 1
    local sock = ("%s/s%d.sock"):format(H.tmp, n_servers)
    cfg = vim.tbl_deep_extend("force", { persist = false, auto_install = false }, cfg or {})
    local lua = ("lua require('dbg').setup(vim.json.decode(%q))"):format(vim.json.encode(cfg))
    local proc = vim.system({
        vim.v.progpath,
        "--clean",
        "--headless",
        "--listen",
        sock,
        "--cmd",
        "set rtp^=" .. H.root,
        "-c",
        lua,
    }, { cwd = H.root, env = H.env })
    assert(
        vim.wait(5000, function()
            return vim.uv.fs_stat(sock) ~= nil
        end, 20),
        "server did not start: " .. sock
    )
    return {
        sock = sock,
        stop = function()
            proc:kill("sigterm")
            pcall(proc.wait, proc, 2000)
        end,
    }
end

--- Run bin/dbg against a server; returns combined output and exit code.
function H.dbg(sock, ...)
    local cmd = { H.root .. "/bin/dbg", "--server", sock }
    vim.list_extend(cmd, { ... })
    local r = vim.system(cmd, { cwd = H.root, env = H.env, text = true, timeout = 90000 }):wait()
    return (r.stdout or "") .. (r.stderr or ""), r.code
end

--- dbg call that must succeed.
function H.ok(sock, ...)
    local out, code = H.dbg(sock, ...)
    if code ~= 0 then
        error(("dbg %s exited %d:\n%s"):format(table.concat({ ... }, " "), code, out), 2)
    end
    return out
end

function H.has(text, needle)
    if not text:find(needle, 1, true) then
        error(("expected to find %q in:\n%s"):format(needle, text), 2)
    end
end

function H.match(text, pat)
    if not text:match(pat) then
        error(("expected pattern %q in:\n%s"):format(pat, text), 2)
    end
end

function H.hasnt(text, needle)
    if text:find(needle, 1, true) then
        error(("did not expect %q in:\n%s"):format(needle, text), 2)
    end
end

--- MCP client over the stdio of `dbg mcp`.
function H.mcp(sock, env)
    local lines, buf = {}, ""
    local proc = vim.system({ H.root .. "/bin/dbg", "--server", sock, "mcp" }, {
        cwd = H.root,
        env = vim.tbl_extend("force", H.env, env or {}),
        stdin = true,
        stdout = function(_, data)
            if not data then
                return
            end
            buf = buf .. data
            for line in buf:gmatch("([^\n]*)\n") do
                lines[#lines + 1] = vim.json.decode(line)
            end
            buf = buf:match("[^\n]*$")
        end,
    })
    local next_id = 0
    local c = {}
    function c.request(method, params, timeout)
        next_id = next_id + 1
        local id = next_id
        proc:write(vim.json.encode({ jsonrpc = "2.0", id = id, method = method, params = params }) .. "\n")
        local found
        vim.wait(timeout or 90000, function()
            for _, m in ipairs(lines) do
                if m.id == id then
                    found = m
                    return true
                end
            end
            return false
        end, 20)
        assert(found, "no MCP response for " .. method)
        return found
    end
    function c.notify(method)
        proc:write(vim.json.encode({ jsonrpc = "2.0", method = method }) .. "\n")
    end
    function c.tool(name, args)
        local r = c.request("tools/call", { name = name, arguments = args or vim.empty_dict() })
        assert(r.result, "tools/call error: " .. vim.inspect(r.error))
        return r.result.content[1].text, r.result.isError
    end
    function c.close()
        proc:write(nil)
        pcall(proc.wait, proc, 3000)
    end
    return c
end

return H
