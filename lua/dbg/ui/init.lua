-- Wires session events to the editor: current-line marker, follow mode, inline values,
-- console output, breakpoint signs and persistence.
local M = {}

local did = false

local function highlights()
    local function set(name, val)
        val.default = true
        vim.api.nvim_set_hl(0, name, val)
    end
    set("DbgBreakpoint", { link = "DiagnosticError" })
    set("DbgBreakpointAgent", { link = "DiagnosticHint" })
    set("DbgBreakpointRejected", { link = "Comment" })
    set("DbgLogpoint", { link = "DiagnosticInfo" })
    set("DbgProbe", { link = "DiagnosticWarn" })
    set("DbgNote", { link = "DiagnosticVirtualTextHint" })
    set("DbgCurrentLine", { link = "Visual" })
    set("DbgCurrentSign", { link = "DiagnosticWarn" })
    set("DbgInlineValue", { link = "Comment" })
    set("DbgInlineChanged", { link = "DiagnosticVirtualTextWarn" })
end

function M.refresh_inline(s)
    if not require("dbg.config").ui.inline_values or not s or s.state ~= "stopped" then
        return
    end
    require("dbg.async").run(function()
        require("dbg.ui.inline").show(s)
    end)
end

function M.show_stop(s)
    local signs = require("dbg.ui.signs")
    local f = s:frame()
    local path = require("dbg.dap.session").frame_path(f)
    path = path and require("dbg.util").abspath(path)
    if path then
        signs.show_pc(path, f.line, { focus = require("dbg.config").ui.follow })
    else
        signs.clear_pc()
    end
    M.refresh_inline(s)
end

local function clear_stop()
    require("dbg.ui.signs").clear_pc()
    require("dbg.ui.inline").clear()
end

function M.setup()
    highlights()
    if did then
        return
    end
    did = true
    local group = vim.api.nvim_create_augroup("dbg.ui", { clear = true })
    local core = require("dbg.core")
    local bps = require("dbg.breakpoints")
    local util = require("dbg.util")
    local console = require("dbg.ui.console")

    core.on("stopped", function(s)
        for _, p in ipairs(bps.clear_temp()) do
            bps.sync_bg(p)
        end
        console.flush_partial()
        M.show_stop(s)
    end)
    core.on("frame", M.show_stop)
    core.on("changed", M.refresh_inline)
    core.on("continued", clear_stop)
    core.on("session", function(s)
        console.system("session " .. s.name .. " started")
    end)
    core.on("terminated", function(s)
        bps.clear_temp()
        console.flush_partial()
        if not core.active() then
            clear_stop()
        end
        console.system(
            ("session %s ended%s"):format(
                s.name,
                s.exit_code and (" (exit code " .. s.exit_code .. ")") or ""
            )
        )
    end)
    core.on("output", function(_, e)
        console.output(e)
    end)
    bps.on_change(function()
        bps.schedule_save()
    end)

    vim.api.nvim_create_autocmd("ColorScheme", { group = group, callback = highlights })
    vim.api.nvim_create_autocmd("BufReadPost", {
        group = group,
        callback = function(ev)
            require("dbg.ui.signs").place_buf(ev.buf)
        end,
    })
    vim.api.nvim_create_autocmd("BufUnload", {
        group = group,
        callback = function(ev)
            local path = util.buf_path(ev.buf)
            if path then
                bps.refresh(path)
                for _, bp in pairs(bps.items) do
                    if bp.buf == ev.buf then
                        bp.buf, bp.mark = nil, nil
                    end
                end
            end
        end,
    })
    vim.api.nvim_create_autocmd("BufWritePost", {
        group = group,
        callback = function(ev)
            local path = util.buf_path(ev.buf)
            if path and core.active() then
                bps.sync_bg(path)
            end
        end,
    })
    -- buffers already open when setup runs
    for _, b in ipairs(vim.api.nvim_list_bufs()) do
        if vim.api.nvim_buf_is_loaded(b) then
            require("dbg.ui.signs").place_buf(b)
        end
    end
end

return M
