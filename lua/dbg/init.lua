local M = { version = "0.1.0" }

---@param opts? table see :h dbg-config
function M.setup(opts)
    local config = require("dbg.config")
    config.set(opts)
    require("dbg.ui").setup()
    require("dbg.actions").setup_keys()
    local core = require("dbg.core")
    local bps = require("dbg.breakpoints")
    local group = vim.api.nvim_create_augroup("dbg", { clear = true })
    vim.api.nvim_create_autocmd("VimLeavePre", {
        group = group,
        callback = function()
            for _, s in ipairs(core.sessions) do
                if s.state ~= "terminated" then
                    s:kill()
                end
            end
            if config.persist then
                bps.save()
            end
        end,
    })
    if config.persist and not bps.root then
        bps.load(vim.uv.cwd())
    end
end

--- Set up with defaults unless setup() already ran (remote calls into an unconfigured editor).
function M.ensure_setup()
    if not require("dbg.config").did_setup then
        M.setup()
    end
end

--- Run a dbg command from Lua: require("dbg").call("break", { location = "app.py:12" }, cb)
function M.call(name, args, cb)
    M.ensure_setup()
    require("dbg.ops").invoke(name, args or {}, require("dbg.actions").ctx(), cb or function(err, res)
        if err then
            vim.notify("dbg: " .. err, vim.log.levels.ERROR)
        elseif res and res.text and res.text ~= "" then
            require("dbg.command").show(res.text)
        end
    end)
end

return M
