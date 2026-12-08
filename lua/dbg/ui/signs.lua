-- Breakpoint signs, notes and the current-line marker, all as extmarks.
local util = require("dbg.util")

local M = {}

local ns = vim.api.nvim_create_namespace("dbg.breakpoints")
local pc_ns = vim.api.nvim_create_namespace("dbg.pc")
M.ns, M.pc_ns = ns, pc_ns

local pc -- { buf, id }

local function icons()
    return require("dbg.config").icons
end

local function look(bp)
    local ic = icons()
    if bp.kind == "probe" then
        return ic.probe, bp.verified == false and "DbgBreakpointRejected" or "DbgProbe"
    end
    local text = ic.breakpoint
    if bp.log then
        text = ic.log
    elseif bp.condition or bp.hit then
        text = ic.condition
    elseif bp.by ~= "user" then
        text = ic.agent
    end
    local hl = "DbgBreakpoint"
    if bp.verified == false then
        hl, text = "DbgBreakpointRejected", ic.rejected
    elseif bp.by ~= "user" then
        hl = "DbgBreakpointAgent"
    elseif bp.log then
        hl = "DbgLogpoint"
    end
    return text, hl
end

local function note_text(bp)
    local cfg = require("dbg.config").ui
    local p = bp.probe
    if p then
        local s = ("  probe #%d: %s (%d hit%s)"):format(
            p.id,
            table.concat(p.exprs, ", "),
            p.count,
            p.count == 1 and "" or "s"
        )
        if bp.note and cfg.notes then
            s = s .. " - " .. bp.note
        end
        return s
    end
    if bp.note and cfg.notes then
        return ("  %s: %s"):format(bp.note_by or bp.by, bp.note)
    end
end

function M.place(bp)
    local buf = util.find_buf(bp.path)
    if not buf or not vim.api.nvim_buf_is_loaded(buf) then
        bp.buf, bp.mark = nil, nil
        return
    end
    if bp.buf and bp.buf ~= buf and bp.mark then
        pcall(vim.api.nvim_buf_del_extmark, bp.buf, ns, bp.mark)
        bp.mark = nil
    end
    local count = vim.api.nvim_buf_line_count(buf)
    local row = math.max(0, math.min(bp.line, count) - 1)
    local text, hl = look(bp)
    local opts = { sign_text = text, sign_hl_group = hl, priority = 30, invalidate = true }
    opts.id = bp.mark
    local note = note_text(bp)
    if note then
        opts.virt_text = { { note, bp.probe and "DbgProbe" or "DbgNote" } }
        opts.virt_text_pos = "eol"
    end
    local ok, id = pcall(vim.api.nvim_buf_set_extmark, buf, ns, row, 0, opts)
    if ok then
        bp.mark, bp.buf = id, buf
    end
end

function M.unplace(bp)
    if bp.buf and bp.mark and vim.api.nvim_buf_is_valid(bp.buf) then
        pcall(vim.api.nvim_buf_del_extmark, bp.buf, ns, bp.mark)
    end
    bp.buf, bp.mark = nil, nil
end

--- Current 0-based row of a breakpoint's extmark, and whether its line was deleted.
function M.mark_row(bp)
    if not (bp.buf and bp.mark and vim.api.nvim_buf_is_valid(bp.buf)) then
        return nil
    end
    local pos = vim.api.nvim_buf_get_extmark_by_id(bp.buf, ns, bp.mark, { details = true })
    if not pos[1] then
        return nil
    end
    return pos[1], pos[3] and pos[3].invalid
end

function M.place_buf(buf)
    local path = util.buf_path(buf)
    if not path then
        return
    end
    for _, bp in pairs(require("dbg.breakpoints").items) do
        if bp.path == path then
            M.place(bp)
        end
    end
end

local function normal_win(w)
    local b = vim.api.nvim_win_get_buf(w)
    return vim.api.nvim_win_get_config(w).relative == "" and vim.bo[b].buftype == ""
end

-- Window to show a stop in: one already showing buf, the current window if it holds a file,
-- the previous window, any file window. Never a terminal (an agent may be typing there).
local function pick_window(buf)
    local wins = vim.api.nvim_tabpage_list_wins(0)
    for _, w in ipairs(wins) do
        if vim.api.nvim_win_get_buf(w) == buf then
            return w
        end
    end
    local cur = vim.api.nvim_get_current_win()
    if normal_win(cur) then
        return cur
    end
    local prev = vim.fn.win_getid(vim.fn.winnr("#"))
    if prev ~= 0 and normal_win(prev) then
        return prev
    end
    for _, w in ipairs(wins) do
        if normal_win(w) then
            return w
        end
    end
end

function M.reveal(buf, row)
    local win = pick_window(buf)
    if not win then
        win = vim.api.nvim_open_win(buf, false, { split = "above", win = vim.api.nvim_get_current_win() })
    end
    if win == vim.api.nvim_get_current_win() and vim.fn.mode():match("^[iR]") then
        return
    end
    if vim.api.nvim_win_get_buf(win) ~= buf then
        vim.api.nvim_win_set_buf(win, buf)
    end
    pcall(vim.api.nvim_win_set_cursor, win, { row + 1, 0 })
    vim.api.nvim_win_call(win, function()
        local top, bot = vim.fn.line("w0"), vim.fn.line("w$")
        if row + 1 <= top + 1 or row + 1 >= bot - 1 then
            vim.cmd("normal! zz")
        end
    end)
end

function M.show_pc(path, line, opts)
    M.clear_pc()
    local buf = util.find_buf(path)
    if not buf then
        buf = vim.fn.bufadd(path)
        vim.bo[buf].buflisted = true
    end
    if not vim.api.nvim_buf_is_loaded(buf) then
        vim.fn.bufload(buf)
    end
    local row = math.max(0, math.min(line, vim.api.nvim_buf_line_count(buf)) - 1)
    local id = vim.api.nvim_buf_set_extmark(buf, pc_ns, row, 0, {
        sign_text = icons().pc,
        sign_hl_group = "DbgCurrentSign",
        line_hl_group = "DbgCurrentLine",
        priority = 40,
    })
    pc = { buf = buf, id = id }
    if opts and opts.focus then
        M.reveal(buf, row)
    end
end

function M.clear_pc()
    if pc and vim.api.nvim_buf_is_valid(pc.buf) then
        pcall(vim.api.nvim_buf_del_extmark, pc.buf, pc_ns, pc.id)
    end
    pc = nil
end

return M
