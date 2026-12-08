-- Compact text reports of program state, sized for agents: one stop = location, source,
-- stack, locals, watches, probe tables and output since the previous report.
local util = require("dbg.util")

local M = {}

local function cfg()
    return require("dbg.config").snapshot
end

-- debugpy groups dunder/function attributes under these virtual entries
local GROUPS = {
    ["special variables"] = true,
    ["function variables"] = true,
    ["class variables"] = true,
    ["protected variables"] = true,
}
local SKIP_TYPES = { module = true, ["function"] = true, type = true, builtin_function_or_method = true }

function M.fmt_var(v, max)
    local s = v.name or "?"
    if v.type and v.type ~= "" and #v.type <= 30 then
        s = s .. ": " .. v.type
    end
    s = s .. " = " .. util.trunc(v.value or v.result or "", max or cfg().max_value)
    local ref = v.variablesReference
    if ref and ref > 0 then
        s = s .. "  #" .. ref
    end
    return s
end

--- Inside a task: visible variables of a frame (non-expensive scopes, minus module/function noise).
---@return table[] vars, integer hidden
function M.frame_locals(s, frame, opts)
    opts = opts or {}
    local limit = opts.max_vars or cfg().max_vars
    local err, body = s:try("scopes", { frameId = frame.id }, 10000)
    if err or not body then
        return {}, 0
    end
    local out, hidden = {}, 0
    for _, scope in ipairs(body.scopes or {}) do
        local name = (scope.name or ""):lower()
        if not scope.expensive and name ~= "globals" and name ~= "registers" then
            local verr, vb = s:try("variables", { variablesReference = scope.variablesReference }, 10000)
            for _, v in ipairs((not verr and vb and vb.variables) or {}) do
                local skip = GROUPS[v.name] or (not opts.all and SKIP_TYPES[v.type or ""])
                if not skip then
                    if #out < limit then
                        v.scope = scope.name
                        out[#out + 1] = v
                    else
                        hidden = hidden + 1
                    end
                end
            end
        end
    end
    return out, hidden
end

--- Inside a task: child lines of a variable reference, depth levels deep.
function M.children(s, ref, depth, indent, opts)
    opts = opts or {}
    local err, body = s:try("variables", { variablesReference = ref }, 10000)
    if err then
        return { indent .. "(" .. err .. ")" }
    end
    local lines = {}
    local limit = opts.limit or 50
    local n = 0
    local vars = body.variables or {}
    for _, v in ipairs(vars) do
        if opts.all or not GROUPS[v.name] then
            n = n + 1
            if n > limit then
                lines[#lines + 1] = indent .. ("... %d more"):format(#vars - limit)
                break
            end
            lines[#lines + 1] = indent .. M.fmt_var(v)
            if depth > 1 and v.variablesReference and v.variablesReference > 0 then
                vim.list_extend(lines, M.children(s, v.variablesReference, depth - 1, indent .. "  ", opts))
            end
        end
    end
    return lines
end

local function source_excerpt(path, line, context)
    local lines = util.read_lines(path, line - context, line + context)
    local first = math.max(1, line - context)
    local width = #tostring(first + #lines - 1)
    local out = {}
    for i, text in ipairs(lines) do
        local n = first + i - 1
        out[#out + 1] = ("%s %" .. width .. "d | %s"):format(n == line and ">" or " ", n, text)
    end
    return out
end

local QUIET_REASONS = {
    breakpoint = true,
    step = true,
    pause = true,
    entry = true,
    ["goto"] = true,
    ["function breakpoint"] = true,
}

-- Last n non-empty debugger (console category) lines since mark.
local function debugger_lines(mark, n)
    local lines = {}
    for _, e in ipairs(require("dbg.core").output_since(mark or 0)) do
        if e.category == "console" then
            for l in e.text:gmatch("[^\n]+") do
                if l:match("%S") then
                    lines[#lines + 1] = vim.trim(l)
                end
            end
        end
    end
    return vim.list_slice(lines, math.max(1, #lines - n + 1))
end

local function output_lines(mark, max)
    if not mark then
        return {}, 0
    end
    local text = {}
    for _, e in ipairs(require("dbg.core").output_since(mark)) do
        if e.category ~= "console" then
            text[#text + 1] = e.text
        end
    end
    local all = table.concat(text)
    if all == "" then
        return {}, 0
    end
    local lines = vim.split((all:gsub("\n$", "")), "\n", { plain = true })
    local skipped = math.max(0, #lines - max)
    return vim.list_slice(lines, skipped + 1), skipped
end

local function add_output(out, data, mark)
    local core = require("dbg.core")
    local lines, skipped = output_lines(mark, cfg().output_lines)
    if mark then
        core.last_mark = core.out_seq
    end
    if #lines == 0 then
        return
    end
    local total = #lines + skipped
    out[#out + 1] = ("output (%d new line%s%s):"):format(
        total,
        total == 1 and "" or "s",
        skipped > 0 and (", last " .. #lines .. " shown; see output") or ""
    )
    for _, l in ipairs(lines) do
        out[#out + 1] = "  " .. l
    end
    data.output = lines
end

local function add_probes(out, data, cwd)
    local probes = require("dbg.probes")
    local ids = vim.tbl_keys(probes.items)
    table.sort(ids)
    for _, id in ipairs(ids) do
        local p = probes.items[id]
        if p.count > (p.reported or 0) then
            p.reported = p.count
            vim.list_extend(out, probes.render(p, cwd, 20))
            data.probes = data.probes or {}
            table.insert(data.probes, probes.export(p))
        end
    end
end

function M.frame_line(f, cwd, selected)
    local path = require("dbg.dap.session").frame_path(f)
    local loc = path and (util.rel(path, cwd) .. ":" .. (f.line or 0)) or "[no source]"
    return ("%s#%s %s  %s"):format(selected and "*" or " ", f.index or "?", f.name or "?", loc)
end

--- Inside a task: full report for a stopped session. Output since mark is appended when mark is given.
function M.build(s, ctx, mark, opts)
    opts = opts or {}
    local c = cfg()
    local cwd = ctx and ctx.cwd
    local st = s.stop or {}
    local out, data = {}, { state = "stopped", reason = st.reason, thread = st.thread_id, session = s.name }
    local thread_name
    for _, t in ipairs(s.threads) do
        if t.id == st.thread_id then
            thread_name = t.name
        end
    end
    local head = "stopped: " .. (st.reason or "?")
    if st.description and st.description ~= "" and st.description:lower() ~= (st.reason or ""):lower() then
        head = head .. " (" .. st.description .. ")"
    end
    if #s.threads > 1 then
        head = head
            .. ("  thread %s%s"):format(st.thread_id or "?", thread_name and (" " .. thread_name) or "")
    end
    out[#out + 1] = head
    if st.exception then
        local e = st.exception
        local parts = { e.id }
        if e.description and e.description ~= e.id then
            parts[#parts + 1] = e.description
        end
        out[#out + 1] = "exception: " .. table.concat(parts, ": ")
        data.exception = e
    elseif st.text and st.text ~= "" then
        out[#out + 1] = "exception: " .. st.text
    end
    if not QUIET_REASONS[st.reason or ""] and not st.exception then
        -- gdb explains signals only in its console output
        for _, l in ipairs(debugger_lines(mark, 3)) do
            out[#out + 1] = "debugger: " .. l
        end
    end
    local f = s:frame()
    if f then
        local path = f.source and f.source.path
        data.frame = { name = f.name, path = path, line = f.line, index = s.frame_index - 1 }
        if path then
            out[#out + 1] = ("at %s:%d in %s"):format(util.rel(path, cwd), f.line, f.name)
            if c.context >= 0 then
                vim.list_extend(out, source_excerpt(path, f.line, c.context))
            end
        else
            out[#out + 1] = ("at %s (no source)"):format(f.name)
        end
    end
    if #s.frames > 0 then
        out[#out + 1] = "stack:"
        local frame_path = require("dbg.dap.session").frame_path
        -- frames below the last one with source (libc start-up, runtime internals) collapse into one line
        local last_src = 0
        for i, fr in ipairs(s.frames) do
            if frame_path(fr) then
                last_src = i
            end
        end
        local n = math.min(#s.frames, c.frames, math.max(last_src, s.frame_index))
        data.stack = {}
        for i = 1, n do
            local fr = s.frames[i]
            fr.index = i - 1
            out[#out + 1] = " " .. M.frame_line(fr, cwd, i == s.frame_index)
            data.stack[i] = { name = fr.name, path = frame_path(fr), line = fr.line }
        end
        local total = s.total_frames or #s.frames
        if total > n then
            out[#out + 1] = ("  ... %d more frame%s (stack)"):format(total - n, total - n == 1 and "" or "s")
        end
    end
    if f and opts.locals ~= false then
        local vars, hidden = M.frame_locals(s, f)
        if #vars > 0 then
            out[#out + 1] = "locals:"
            data.locals = {}
            for _, v in ipairs(vars) do
                out[#out + 1] = "  " .. M.fmt_var(v)
                data.locals[#data.locals + 1] =
                    { name = v.name, value = v.value, type = v.type, ref = v.variablesReference }
            end
            if hidden > 0 then
                out[#out + 1] = ("  ... %d more (vars)"):format(hidden)
            end
        end
    end
    local core = require("dbg.core")
    if f and #core.watches > 0 then
        out[#out + 1] = "watches:"
        data.watches = {}
        for _, expr in ipairs(core.watches) do
            local err, body =
                s:try("evaluate", { expression = expr, frameId = f.id, context = "watch" }, 5000)
            local val = err and ("<" .. err .. ">") or util.trunc(body.result, c.max_value)
            out[#out + 1] = ("  %s = %s"):format(expr, val)
            data.watches[#data.watches + 1] = { expr = expr, value = val }
        end
    end
    add_probes(out, data, cwd)
    add_output(out, data, mark)
    return { text = table.concat(out, "\n"), data = data }
end

--- Report for a session that ended.
function M.ended(s, ctx, mark)
    local code = s and s.exit_code
    local out = { code and ("exited with code %d"):format(code) or "terminated" }
    local data = { state = "terminated", exit_code = code }
    add_probes(out, data, ctx and ctx.cwd)
    add_output(out, data, mark)
    return { text = table.concat(out, "\n"), data = data }
end

--- Inside a task: report for a core.next_stop() result.
function M.report(r, ctx, mark, timeout_s)
    if r.kind == "stopped" then
        return M.build(r.session, ctx, mark)
    elseif r.kind == "terminated" then
        return M.ended(r.session, ctx, mark)
    end
    local out =
        { ("running: no stop within %ds (use wait to keep waiting, or pause)"):format(timeout_s or 0) }
    local data = { state = "running" }
    add_output(out, data, mark)
    return { text = table.concat(out, "\n"), data = data }
end

return M
