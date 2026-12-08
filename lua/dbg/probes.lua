-- Probes: logpoints that record expression values on every hit without stopping.
-- Each probe is a breakpoint with a logMessage wrapped in control-character markers; the
-- session output filter strips those lines from program output and stores the values.
local util = require("dbg.util")

local M = {}

---@class dbg.Probe
---@field id integer
---@field bp dbg.Breakpoint
---@field exprs string[]
---@field max integer
---@field hits {n: integer, values: string[]}[]
---@field count integer
---@field done? boolean
---@field reported? integer  count already included in a report

M.items = {} ---@type table<integer, dbg.Probe>
local next_id = 0
local START, SEP, STOP = "\30dbgp:", "\31", "\30"

local function bps()
    return require("dbg.breakpoints")
end

---@return dbg.Probe?, string?
function M.add(path, line, exprs, o)
    o = o or {}
    for _, e in ipairs(exprs) do
        if e:find("[{}]") then
            return nil, ("probe expressions cannot contain braces: %s"):format(e)
        end
    end
    next_id = next_id + 1
    local parts = {}
    for _, e in ipairs(exprs) do
        parts[#parts + 1] = "{" .. e .. "}"
    end
    local msg = START .. next_id .. SEP .. table.concat(parts, SEP) .. STOP
    local existing = bps().at(path, line)
    if existing and existing.kind == "probe" then
        for id, p in pairs(M.items) do
            if p.bp == existing then
                M.items[id] = nil
            end
        end
    end
    local bp, err = bps().add(path, line, { kind = "probe", log = msg, by = o.by, note = o.note })
    if not bp then
        next_id = next_id - 1
        return nil, err
    end
    local p = { id = next_id, bp = bp, exprs = exprs, max = o.max or 100, hits = {}, count = 0 }
    bp.probe = p
    M.items[p.id] = p
    require("dbg.ui.signs").place(bp)
    return p
end

function M.remove(p)
    M.items[p.id] = nil
    if p.bp and bps().get(p.bp.id) then
        bps().remove(p.bp)
    end
end

local function record(id, payload)
    local p = M.items[id]
    if not p or p.done then
        return
    end
    p.count = p.count + 1
    if #p.hits < p.max then
        p.hits[#p.hits + 1] = { n = p.count, values = vim.split(payload, SEP, { plain = true }) }
    end
    if p.count >= p.max then
        -- stop logging once the table is full; keep the results
        p.done = true
        if bps().get(p.bp.id) then
            bps().remove(p.bp)
            bps().sync_bg(p.bp.path)
        end
    end
    require("dbg.ui.signs").place(p.bp)
end

--- Session output filter: record probe hits, return the remaining text.
function M.filter(_, text)
    if not text:find(START, 1, true) then
        return text
    end
    local rest = text:gsub("\30dbgp:(%d+)\31(.-)\30\r?\n?", function(id, payload)
        record(tonumber(id), payload)
        return ""
    end)
    return rest
end

function M.render(p, cwd, max_rows)
    max_rows = max_rows or 50
    local bp = p.bp
    local head = ("probe #%d %s:%d  %d hit%s%s"):format(
        p.id,
        util.rel(bp.path, cwd),
        bp.line,
        p.count,
        p.count == 1 and "" or "s",
        p.done and " (max reached, probe removed)" or ""
    )
    if bp.verified == false then
        head = head .. "  - not verified" .. (bp.message and (": " .. bp.message) or "")
    end
    local lines = { head }
    if #p.hits == 0 then
        return lines
    end
    local cols = vim.list_extend({ "#" }, vim.deepcopy(p.exprs))
    local rows = {}
    local first = math.max(1, #p.hits - max_rows + 1)
    for i = first, #p.hits do
        local h = p.hits[i]
        local row = { tostring(h.n) }
        for j = 1, #p.exprs do
            row[#row + 1] = util.trunc(h.values[j] or "", 40)
        end
        rows[#rows + 1] = row
    end
    local width = {}
    for j, c in ipairs(cols) do
        width[j] = vim.fn.strdisplaywidth(c)
        for _, r in ipairs(rows) do
            width[j] = math.max(width[j], vim.fn.strdisplaywidth(r[j] or ""))
        end
    end
    local function fmt(r)
        local cells = {}
        for j = 1, #cols do
            local v = r[j] or ""
            cells[j] = v .. string.rep(" ", width[j] - vim.fn.strdisplaywidth(v))
        end
        return "  " .. vim.trim(table.concat(cells, "  "))
    end
    lines[#lines + 1] = fmt(cols)
    if first > 1 then
        lines[#lines + 1] = ("  ... %d earlier hits"):format(first - 1)
    end
    for _, r in ipairs(rows) do
        lines[#lines + 1] = fmt(r)
    end
    return lines
end

function M.export(p)
    return {
        id = p.id,
        path = p.bp.path,
        line = p.bp.line,
        exprs = p.exprs,
        count = p.count,
        done = p.done or false,
        hits = p.hits,
    }
end

return M
