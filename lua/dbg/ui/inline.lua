-- Variable values as end-of-line virtual text in the stopped function. Values that changed
-- since the previous stop in the same function use DbgInlineChanged.
local util = require("dbg.util")

local M = {}

local ns = vim.api.nvim_create_namespace("dbg.inline")
M.ns = ns
local bufs = {}
local previous = {}
local gen = 0
local queries = {}

function M.clear()
    gen = gen + 1
    for buf in pairs(bufs) do
        if vim.api.nvim_buf_is_valid(buf) then
            vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
        end
    end
    bufs = {}
end

local function ts_root(buf)
    local ok, parser = pcall(vim.treesitter.get_parser, buf, nil, { error = false })
    if not ok or not parser then
        return nil
    end
    local pok, trees = pcall(parser.parse, parser)
    if not pok or not trees or not trees[1] then
        return nil
    end
    return trees[1]:root(), parser:lang()
end

local function function_start(root, row)
    local node = root:named_descendant_for_range(row, 0, row, 0)
    while node do
        local t = node:type()
        if t:find("function") or t:find("method") or t == "lambda" then
            return (node:range())
        end
        node = node:parent()
    end
end

-- Identifier occurrences in rows first..last: { row, col, name }.
local function occurrences(buf, root, lang, first, last, names)
    if root then
        local q = queries[lang]
        if q == nil then
            local ok, parsed = pcall(vim.treesitter.query.parse, lang, "(identifier) @id")
            q = ok and parsed or false
            queries[lang] = q
        end
        if q then
            local out = {}
            for _, node in q:iter_captures(root, buf, first, last + 1) do
                local r, c = node:range()
                out[#out + 1] = { row = r, col = c, name = vim.treesitter.get_node_text(node, buf) }
            end
            return out
        end
    end
    local out = {}
    for i, text in ipairs(vim.api.nvim_buf_get_lines(buf, first, last + 1, false)) do
        for name in pairs(names) do
            local col = text:find("%f[%w_]" .. vim.pesc(name) .. "%f[^%w_]")
            if col then
                out[#out + 1] = { row = first + i - 1, col = col - 1, name = name }
            end
        end
    end
    return out
end

--- Inside a task.
function M.show(s)
    gen = gen + 1
    local my = gen
    local f = s:frame()
    local path = f and f.source and f.source.path and util.abspath(f.source.path)
    local buf = path and util.find_buf(path)
    if not buf or not vim.api.nvim_buf_is_loaded(buf) then
        return
    end
    local vars = require("dbg.snapshot").frame_locals(s, f, { max_vars = 80 })
    if my ~= gen then
        return
    end
    for b in pairs(bufs) do
        if vim.api.nvim_buf_is_valid(b) then
            vim.api.nvim_buf_clear_namespace(b, ns, 0, -1)
        end
    end
    bufs = { [buf] = true }
    local values = {}
    for _, v in ipairs(vars) do
        values[v.name] = v
    end
    local row = f.line - 1
    local root, lang = ts_root(buf)
    local first = root and function_start(root, row) or nil
    first = first or math.max(0, row - 60)
    local last = {}
    for _, o in ipairs(occurrences(buf, root, lang, first, row, values)) do
        if values[o.name] and o.row <= row then
            local cur = last[o.name]
            if not cur or o.row > cur.row or (o.row == cur.row and o.col < cur.col) then
                last[o.name] = o
            end
        end
    end
    local by_row = {}
    for name, o in pairs(last) do
        by_row[o.row] = by_row[o.row] or {}
        table.insert(by_row[o.row], { name = name, col = o.col })
    end
    local key = (f.name or "") .. "@" .. path
    local prev = previous[key] or {}
    local now = {}
    for r, items in pairs(by_row) do
        table.sort(items, function(a, b)
            return a.col < b.col
        end)
        local chunks = {}
        for i, it in ipairs(items) do
            local v = values[it.name]
            now[it.name] = v.value
            local changed = prev[it.name] ~= nil and prev[it.name] ~= v.value
            chunks[#chunks + 1] = { i == 1 and "  " or ", ", "DbgInlineValue" }
            chunks[#chunks + 1] = {
                ("%s = %s"):format(it.name, util.trunc(v.value or "", 40)),
                changed and "DbgInlineChanged" or "DbgInlineValue",
            }
        end
        pcall(vim.api.nvim_buf_set_extmark, buf, ns, r, 0, {
            virt_text = chunks,
            virt_text_pos = "eol",
            hl_mode = "combine",
            priority = 10,
        })
    end
    previous[key] = now
end

return M
