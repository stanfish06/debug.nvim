-- Server side of the dbg CLI and MCP server. A client calls M.call through nvim_exec_lua;
-- the result comes back later as an rpcnotify to the client (so a long wait for a stop never
-- blocks this editor).
local M = {}

M.last_activity = vim.uv.now()
M.headless = false

function M.info()
    local core = package.loaded["dbg.core"]
    local s = core and core.active()
    return {
        cwd = vim.uv.cwd(),
        pid = vim.fn.getpid(),
        ui = #vim.api.nvim_list_uis() > 0,
        headless = M.headless,
        session = s and { name = s.name, state = s.state } or vim.NIL,
        version = require("dbg").version,
    }
end

function M.call(chan, id, name, args, ctx)
    M.last_activity = vim.uv.now()
    require("dbg").ensure_setup()
    ctx = type(ctx) == "table" and ctx or {}
    ctx.remote = true
    ctx.by = (type(ctx.by) == "string" and ctx.by ~= "") and ctx.by or "agent"
    ctx.chan = chan
    require("dbg.ops").invoke(name, type(args) == "table" and args or {}, ctx, function(err, res)
        M.last_activity = vim.uv.now()
        pcall(
            vim.rpcnotify,
            chan,
            "nvim_exec_lua",
            "return _G.__dbg_reply(...)",
            { id, err or vim.NIL, res or vim.NIL }
        )
    end)
    return true
end

--- Entry point for a headless server started by the CLI.
function M.headless_init()
    M.headless = true
    require("dbg").ensure_setup()
    local idle = require("dbg.config").headless.idle_exit
    if not idle or idle <= 0 then
        return
    end
    local timer = assert(vim.uv.new_timer())
    timer:start(
        60000,
        60000,
        vim.schedule_wrap(function()
            local core = require("dbg.core")
            if core.active() or #vim.api.nvim_list_uis() > 0 then
                M.last_activity = vim.uv.now()
            elseif vim.uv.now() - M.last_activity > idle * 1000 then
                vim.cmd("qa!")
            end
        end)
    )
end

return M
