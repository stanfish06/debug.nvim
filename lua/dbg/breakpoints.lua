-- Breakpoint store shared by the user and agents. Line breakpoints track edits through
-- extmarks (ui/signs), sync to every live session with setBreakpoints, and persist per cwd.
local async = require("dbg.async")
local util = require("dbg.util")

local M = {}

---@class dbg.Breakpoint
---@field id integer
---@field path string
---@field line integer
---@field kind "break"|"probe"
---@field by string       who created it: "user" or an agent name
---@field condition? string
---@field hit? string
---@field log? string
---@field note? string
---@field note_by? string
---@field temp? boolean    removed at the next stop (run-to-location)
---@field enabled boolean
---@field verified? boolean
---@field message? string
---@field dap_id? integer   id the adapter assigned
---@field buf? integer      buffer holding the extmark
---@field mark? integer     extmark id tracking the line through edits
---@field probe? dbg.Probe

M.items = {} ---@type table<integer, dbg.Breakpoint>
M.functions = {}
-- nil: adapter/language defaults
M.exception_filters = nil

local next_id = 0
local listeners = {}
local FIELDS = { "condition", "hit", "log", "note" }

local function signs()
    return require("dbg.ui.signs")
end

function M.on_change(fn)
    listeners[#listeners + 1] = fn
end

local function changed(path)
    for _, fn in ipairs(listeners) do
        pcall(fn, path)
    end
end

local function nz(v)
    if v == nil or v == "" or v == vim.NIL then
        return nil
    end
    return v
end

--- Pull current lines from extmarks; drop breakpoints whose line was deleted.
function M.refresh(path)
    for id, bp in pairs(M.items) do
        if bp.path == path and bp.mark then
            local row, invalid = signs().mark_row(bp)
            if invalid then
                M.items[id] = nil
                signs().unplace(bp)
            elseif row then
                bp.line = row + 1
            end
        end
    end
end

function M.at(path, line)
    for _, bp in pairs(M.items) do
        if bp.path == path and bp.line == line then
            return bp
        end
    end
end

function M.get(id)
    return M.items[id]
end

function M.in_file(path)
    M.refresh(path)
    local out = {}
    for _, bp in pairs(M.items) do
        if bp.path == path then
            out[#out + 1] = bp
        end
    end
    table.sort(out, function(a, b)
        return a.line < b.line
    end)
    return out
end

function M.list()
    local paths = {}
    for _, bp in pairs(M.items) do
        paths[bp.path] = true
    end
    local out = {}
    for p in pairs(paths) do
        vim.list_extend(out, M.in_file(p))
    end
    table.sort(out, function(a, b)
        if a.path ~= b.path then
            return a.path < b.path
        end
        return a.line < b.line
    end)
    return out
end

---@return dbg.Breakpoint?, string?
function M.add(path, line, o)
    o = o or {}
    local kind = o.kind or "break"
    local bp = M.at(path, line)
    if bp and bp.kind ~= kind then
        return nil,
            ("%s:%d already has a %s"):format(
                vim.fs.basename(path),
                line,
                bp.kind == "probe" and "probe" or "breakpoint"
            )
    end
    if not bp then
        next_id = next_id + 1
        bp = {
            id = next_id,
            path = path,
            line = line,
            kind = kind,
            by = o.by or "user",
            temp = o.temp,
            enabled = true,
        }
        M.items[bp.id] = bp
    else
        -- an explicit breakpoint on a run-to-location line stays after the stop
        bp.temp = bp.temp and o.temp or nil
        bp.enabled = true
    end
    for _, k in ipairs(FIELDS) do
        if o[k] ~= nil then
            bp[k] = nz(o[k])
        end
    end
    if o.note ~= nil then
        bp.note_by = o.by or "user"
    end
    bp.verified, bp.message = nil, nil
    signs().place(bp)
    changed(path)
    return bp
end

function M.remove(bp)
    if not M.items[bp.id] then
        return
    end
    M.items[bp.id] = nil
    signs().unplace(bp)
    changed(bp.path)
end

function M.add_function(name, o)
    o = o or {}
    for _, fb in pairs(M.functions) do
        if fb.name == name then
            fb.condition, fb.note = nz(o.condition) or fb.condition, nz(o.note) or fb.note
            changed(nil)
            return fb
        end
    end
    next_id = next_id + 1
    local fb = {
        id = next_id,
        name = name,
        condition = nz(o.condition),
        hit = nz(o.hit),
        note = nz(o.note),
        by = o.by or "user",
    }
    M.functions[fb.id] = fb
    changed(nil)
    return fb
end

function M.remove_function(fb)
    M.functions[fb.id] = nil
    changed(nil)
end

local function live(s)
    return s and not s.closed and s.state ~= "terminated" and s.state ~= "new"
end

local function live_sessions()
    local out = {}
    for _, s in ipairs(require("dbg.core").sessions) do
        if live(s) then
            out[#out + 1] = s
        end
    end
    return out
end

--- Inside a task: send this file's breakpoints to s and record what the adapter verified.
function M.sync_file(s, path)
    if not live(s) then
        return
    end
    local req, order = {}, {}
    for _, bp in ipairs(M.in_file(path)) do
        if bp.enabled then
            req[#req + 1] =
                { line = bp.line, condition = bp.condition, hitCondition = bp.hit, logMessage = bp.log }
            order[#order + 1] = bp
        end
    end
    if #req == 0 and not s.sent_files[path] then
        return
    end
    local err, body = s:try("setBreakpoints", {
        source = { path = path, name = vim.fs.basename(path) },
        breakpoints = req,
        sourceModified = false,
    }, 15000)
    s.sent_files[path] = #req > 0 or nil
    local results = (not err and body and body.breakpoints) or {}
    for i, bp in ipairs(order) do
        local r = results[i]
        if err then
            bp.verified, bp.message = false, err
        elseif r then
            bp.verified = r.verified ~= false
            bp.message = r.message
            bp.dap_id = r.id
            -- adapters move a breakpoint on a line without code to the next line that has some
            if bp.verified and r.line and r.line ~= bp.line and not M.at(path, r.line) then
                bp.line = r.line
            end
        end
        if M.items[bp.id] then
            signs().place(bp)
        end
    end
    changed(path)
end

function M.sync_functions(s)
    if not live(s) or not s.caps.supportsFunctionBreakpoints then
        return
    end
    local req, order = {}, {}
    for _, fb in pairs(M.functions) do
        req[#req + 1] = { name = fb.name, condition = fb.condition, hitCondition = fb.hit }
        order[#order + 1] = fb
    end
    if #req == 0 and not s.sent_functions then
        return
    end
    local err, body = s:try("setFunctionBreakpoints", { breakpoints = req }, 15000)
    s.sent_functions = #req > 0
    for i, fb in ipairs(order) do
        local r = body and body.breakpoints and body.breakpoints[i]
        fb.verified = not err and r ~= nil and r.verified ~= false
        fb.message = err or (r and r.message)
    end
end

function M.exception_filters_for(s)
    if M.exception_filters then
        return M.exception_filters
    end
    local lang_cfg = require("dbg.config")[s.lang or ""]
    if type(lang_cfg) == "table" and lang_cfg.exceptions then
        return lang_cfg.exceptions
    end
    local out = {}
    for _, f in ipairs(s.caps.exceptionBreakpointFilters or {}) do
        if f.default then
            out[#out + 1] = f.filter
        end
    end
    return out
end

function M.sync_exceptions(s)
    if not live(s) or not s.caps.exceptionBreakpointFilters then
        return
    end
    return s:try("setExceptionBreakpoints", { filters = M.exception_filters_for(s) }, 15000)
end

--- Inside a task: send everything (used during session configuration).
function M.sync_all(s)
    local paths = {}
    for _, bp in pairs(M.items) do
        paths[bp.path] = true
    end
    for p in pairs(s.sent_files) do
        paths[p] = true
    end
    for p in pairs(paths) do
        M.sync_file(s, p)
    end
    M.sync_functions(s)
    M.sync_exceptions(s)
end

--- Inside a task: resend one file (or function breakpoints when path is nil) to all live sessions.
function M.sync(path)
    for _, s in ipairs(live_sessions()) do
        if path then
            M.sync_file(s, path)
        else
            M.sync_functions(s)
        end
    end
end

function M.sync_bg(path)
    if #live_sessions() == 0 then
        return
    end
    async.run(function()
        M.sync(path)
    end)
end

--- breakpoint event: the adapter changed verification or location of one of ours.
function M.on_event(_, body)
    local b = body.breakpoint
    if not b or not b.id then
        return
    end
    for _, bp in pairs(M.items) do
        if bp.dap_id == b.id then
            if b.verified ~= nil then
                bp.verified = b.verified
            end
            bp.message = b.message or bp.message
            if b.line and b.line ~= bp.line and not M.at(bp.path, b.line) then
                bp.line = b.line
            end
            signs().place(bp)
            changed(bp.path)
            return
        end
    end
end

--- Remove run-to-location breakpoints; returns the paths that changed.
function M.clear_temp()
    local paths = {}
    for _, bp in pairs(M.items) do
        if bp.temp then
            M.remove(bp)
            paths[bp.path] = true
        end
    end
    return vim.tbl_keys(paths)
end

function M.describe(bp, cwd)
    local parts = { ("#%d %s:%d"):format(bp.id, util.rel(bp.path, cwd), bp.line) }
    if bp.kind == "probe" then
        parts[#parts + 1] = "probe"
    end
    if bp.by ~= "user" then
        parts[#parts + 1] = "[" .. bp.by .. "]"
    end
    if bp.condition then
        parts[#parts + 1] = "if " .. bp.condition
    end
    if bp.hit then
        parts[#parts + 1] = "hit " .. bp.hit
    end
    if bp.log and bp.kind ~= "probe" then
        parts[#parts + 1] = "log " .. vim.inspect(bp.log)
    end
    if bp.temp then
        parts[#parts + 1] = "(temporary)"
    end
    if bp.verified == false then
        parts[#parts + 1] = "- not verified" .. (bp.message and (": " .. bp.message) or "")
    end
    if bp.note then
        parts[#parts + 1] = "- " .. bp.note
    end
    return table.concat(parts, " ")
end

function M.export(bp)
    return {
        id = bp.id,
        path = bp.path,
        line = bp.line,
        kind = bp.kind,
        by = bp.by,
        condition = bp.condition,
        hit = bp.hit,
        log = bp.kind ~= "probe" and bp.log or nil,
        note = bp.note,
        verified = bp.verified,
        message = bp.message,
    }
end

-- persistence ----------------------------------------------------------------

M.root = nil

local function state_file()
    return vim.fs.joinpath(vim.fn.stdpath("state"), "dbg", util.slug(M.root or vim.uv.cwd()) .. ".json")
end

local save_timer
function M.schedule_save()
    if not require("dbg.config").persist or M.loading then
        return
    end
    save_timer = save_timer or assert(vim.uv.new_timer())
    save_timer:stop()
    save_timer:start(300, 0, vim.schedule_wrap(M.save))
end

function M.save()
    local data = { version = 1, breakpoints = {}, functions = {} }
    for _, bp in ipairs(M.list()) do
        if bp.kind == "break" and not bp.temp then
            table.insert(data.breakpoints, {
                path = bp.path,
                line = bp.line,
                condition = bp.condition,
                hit = bp.hit,
                log = bp.log,
                note = bp.note,
                note_by = bp.note_by,
                by = bp.by,
            })
        end
    end
    for _, fb in pairs(M.functions) do
        table.insert(data.functions, { name = fb.name, condition = fb.condition, note = fb.note, by = fb.by })
    end
    pcall(util.write_json, state_file(), data)
end

function M.load(root)
    M.root = root
    local data = util.read_json(state_file())
    if type(data) ~= "table" then
        return
    end
    M.loading = true
    for _, b in ipairs(data.breakpoints or {}) do
        if b.path and b.line and vim.uv.fs_stat(b.path) and not M.at(b.path, b.line) then
            local bp = M.add(b.path, b.line, { condition = b.condition, hit = b.hit, log = b.log, by = b.by })
            if bp then
                bp.note, bp.note_by = b.note, b.note_by
                signs().place(bp)
            end
        end
    end
    for _, f in ipairs(data.functions or {}) do
        M.add_function(f.name, f)
    end
    M.loading = false
end

return M
