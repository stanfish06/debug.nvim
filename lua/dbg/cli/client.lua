-- Client side of the dbg CLI/MCP: find the Neovim that owns the debug session, call ops in
-- it, and wait for the reply it pushes back with rpcnotify.
local M = {}

_G.__dbg_replies = {}
function _G.__dbg_reply(id, err, res)
    _G.__dbg_replies[id] = { err = err ~= vim.NIL and err or nil, res = res ~= vim.NIL and res or nil }
end

local Conn = {}
Conn.__index = Conn

local next_req = 0

function M.try(addr)
    local mode = addr:match("^[%w.%-]+:%d+$") and "tcp" or "pipe"
    local ok, ch = pcall(vim.fn.sockconnect, mode, addr, { rpc = true })
    if not ok or not ch or ch == 0 then
        return nil
    end
    return setmetatable({ ch = ch, addr = addr }, Conn)
end

function Conn:close()
    pcall(vim.fn.chanclose, self.ch)
end

function Conn:alive()
    local ok, info = pcall(vim.api.nvim_get_chan_info, self.ch)
    return ok and info and info.id ~= nil
end

-- Lua run in the candidate server: report its state only if dbg is installed there.
local INFO = [[
if _G.__dbg_client then return vim.NIL end
local ok, remote = pcall(require, 'dbg.remote')
if not ok then return vim.NIL end
return remote.info()
]]

function Conn:info()
    local ok, info = pcall(vim.rpcrequest, self.ch, "nvim_exec_lua", INFO, {})
    if ok and type(info) == "table" then
        return info
    end
end

--- Call op name in the server; returns err, result.
function Conn:call(name, args, ctx, timeout_ms)
    if not self.my_id then
        local ok, info = pcall(vim.rpcrequest, self.ch, "nvim_get_chan_info", 0)
        if not ok then
            return "lost connection to " .. self.addr
        end
        self.my_id = (info --[[@as {id: integer}]]).id
    end
    next_req = next_req + 1
    local id = next_req
    local ok, err = pcall(
        vim.rpcrequest,
        self.ch,
        "nvim_exec_lua",
        "return require('dbg.remote').call(...)",
        { self.my_id, id, name, args or vim.empty_dict(), ctx }
    )
    if not ok then
        return tostring(err)
    end
    local done = vim.wait(timeout_ms, function()
        return _G.__dbg_replies[id] ~= nil or not self:alive()
    end, 10)
    local reply = _G.__dbg_replies[id]
    _G.__dbg_replies[id] = nil
    if reply then
        return reply.err, reply.res
    end
    if not done then
        return "no reply from Neovim within " .. math.floor(timeout_ms / 1000) .. "s"
    end
    return "Neovim at " .. self.addr .. " went away"
end

local function list_servers()
    local seen, out = {}, {}
    local function add(a)
        if a and a ~= "" and not seen[a] and a ~= vim.v.servername then
            seen[a] = true
            out[#out + 1] = a
        end
    end
    local ok, l = pcall(vim.fn.serverlist, { peer = true })
    if ok and type(l) == "table" then
        for _, a in ipairs(l) do
            add(a)
        end
    end
    local run = vim.fn.stdpath("run")
    for _, pat in ipairs({ "/nvim.*", "/nvim.*/*/nvim.*", "/dbg-*.sock" }) do
        for _, a in ipairs(vim.fn.glob(run .. pat, true, true)) do
            add(a)
        end
    end
    return out
end

local function headless_addr(cwd)
    return vim.fs.joinpath(vim.fn.stdpath("run"), "dbg-" .. vim.fn.sha256(cwd):sub(1, 12) .. ".sock")
end
M.headless_addr = headless_addr

local function under(child, parent)
    return child == parent or child:sub(1, #parent + 1) == parent .. "/"
end

-- How well a server matches the caller's directory; nil = not a candidate.
local function score(info, cwd, from_env)
    if from_env then
        return 1e6
    end
    local scwd = vim.uv.fs_realpath(info.cwd or "") or info.cwd or ""
    local s
    if scwd == cwd then
        s = 1000
    elseif under(cwd, scwd) then
        s = 500 + #scwd
    elseif under(scwd, cwd) then
        s = 200
    else
        return nil
    end
    if info.session ~= nil and info.session ~= vim.NIL then
        s = s + 100
    end
    if info.ui then
        s = s + 50
    end
    return s
end

--- Start a headless Neovim for cwd and connect to it.
function M.spawn(cwd, root)
    local addr = headless_addr(cwd)
    if vim.uv.fs_stat(addr) then
        local c = M.try(addr)
        if c then
            return c
        end
        os.remove(addr)
    end
    local cmd = { vim.v.progpath }
    if vim.env.DBG_HEADLESS_CLEAN and vim.env.DBG_HEADLESS_CLEAN ~= "" then
        cmd[#cmd + 1] = "--clean"
    end
    vim.list_extend(cmd, {
        "--headless",
        "--listen",
        addr,
        "--cmd",
        "set rtp^=" .. vim.fn.fnameescape(root),
        "-c",
        "lua require('dbg.remote').headless_init()",
    })
    local ok, err = pcall(vim.system, cmd, { cwd = cwd, detach = true, stdout = false, stderr = false })
    if not ok then
        return nil, "could not start Neovim: " .. tostring(err)
    end
    local c
    vim.wait(10000, function()
        c = vim.uv.fs_stat(addr) and M.try(addr)
        return c ~= nil
    end, 50)
    if not c then
        return nil, "started a headless Neovim but could not connect to " .. addr
    end
    io.stderr:write(
        ("dbg: started headless Neovim at %s\n     watch it: nvim --remote-ui --server %s\n"):format(
            addr,
            addr
        )
    )
    return c
end

--- Find the best server for cwd, or start one. opts: server, root, spawn (default true).
function M.connect(opts)
    local here = vim.uv.cwd() or "."
    local cwd = vim.uv.fs_realpath(here) or here
    local explicit = opts.server or vim.env.DBG_SERVER
    if explicit and explicit ~= "" then
        ---@cast explicit string
        local c = M.try(explicit)
        if not c then
            return nil, "cannot connect to " .. explicit
        end
        return c
    end
    local env_addr = vim.env.NVIM
    local cands = list_servers()
    if env_addr and env_addr ~= "" then
        table.insert(cands, 1, env_addr)
    end
    local best, best_score
    for _, addr in ipairs(cands) do
        local c = M.try(addr)
        if c then
            local info = c:info()
            local s = info and score(info, cwd, addr == env_addr)
            if s and (not best_score or s > best_score) then
                if best then
                    best:close()
                end
                best, best_score = c, s
            else
                c:close()
            end
        end
    end
    if best then
        return best
    end
    if opts.spawn == false then
        return nil, "no Neovim with dbg.nvim found for " .. cwd
    end
    return M.spawn(cwd, opts.root)
end

return M
