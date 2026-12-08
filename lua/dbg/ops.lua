-- Every debugger action, defined once. :Dbg, the dbg CLI and the MCP server are generated
-- from this table. op.run(args, ctx) executes inside an async task and returns
-- { text = <report>, data = <structured result> }.
--
-- ctx fields: by ("user" or an agent name), cwd (resolves relative paths), remote (CLI/MCP
-- call), buf/line/cword/selection (editor position for defaults), quiet (skip reports).
local async = require("dbg.async")
local util = require("dbg.util")

local M = {}

M.list = {}
M.by_name = {}

-- CLI shorthands: name -> { op, preset args }
M.aliases = {
    next = { "step", { kind = "over" } },
    n = { "step", { kind = "over" } },
    s = { "step", { kind = "in" } },
    out = { "step", { kind = "out" } },
    finish = { "step", { kind = "out" } },
    c = { "continue" },
    b = { "break" },
    p = { "eval" },
    bt = { "stack" },
}

local function def(op)
    op.params = op.params or {}
    M.list[#M.list + 1] = op
    M.by_name[op.name] = op
end

function M.resolve(name)
    if M.by_name[name] then
        return M.by_name[name], nil
    end
    local a = M.aliases[name]
    if a then
        return M.by_name[a[1]], a[2]
    end
end

local function core()
    return require("dbg.core")
end
local function bps()
    return require("dbg.breakpoints")
end
local function snapshot()
    return require("dbg.snapshot")
end
local function config()
    return require("dbg.config")
end

local TIMEOUT = { name = "timeout", type = "integer", desc = "seconds to wait for the stop (default 30)" }
local WAIT =
    { name = "wait", type = "boolean", desc = "wait for the next stop and return a snapshot (default true)" }

local function timeout_s(a)
    return a.timeout or config().timeout
end

local function current_file(ctx)
    if ctx.buf and vim.api.nvim_buf_is_valid(ctx.buf) then
        return util.buf_path(ctx.buf)
    end
end

--- file:line, :line or line (current file, else current frame), or a function name.
local function location(loc, ctx, allow_function)
    if loc == nil or loc == "" then
        local path = current_file(ctx)
        if path and ctx.line then
            return { path = path, line = ctx.line }
        end
        async.fail("missing location: give file:line%s", allow_function and " or a function name" or "")
    end
    local file, line = loc:match("^(.+):(%d+)$")
    if file then
        local path = util.abspath(file, ctx.cwd)
        if not path or not vim.uv.fs_stat(path) then
            async.fail("no such file: %s", file)
        end
        return { path = path, line = tonumber(line) }
    end
    local n = loc:match("^:?(%d+)$")
    if n then
        local path = current_file(ctx)
        if not path then
            local s = core().active()
            local f = s and s:frame()
            path = f and f.source and f.source.path
        end
        if not path then
            async.fail("line %s of which file? use file:line", n)
        end
        return { path = path, line = tonumber(n) }
    end
    if not allow_function then
        async.fail("expected file:line, got %q", loc)
    end
    return { func = loc }
end

local function wait_report(w, a, ctx)
    if a.wait == false then
        w.cancel()
        return { text = "running", data = { state = "running" } }
    end
    local r = w.wait(timeout_s(a) * 1000)
    return snapshot().report(r, ctx, core().last_mark, timeout_s(a))
end

local function launch_and_wait(spec, a, ctx)
    local w
    local ok, err = pcall(core().launch, spec, function()
        w = core().next_stop()
        core().last_mark = core().out_seq
    end)
    if not ok then
        if w then
            w.cancel()
        end
        error(err, 0)
    end
    return w
end

local function notify_agent(ctx, msg)
    if ctx.remote and config().agent.notify then
        vim.schedule(function()
            vim.notify(("dbg: %s %s"):format(ctx.by, msg))
        end)
    end
end

def({
    name = "status",
    info = true,
    summary = "Session state, current location, breakpoint and probe counts.",
    run = function(_, ctx)
        local s = core().active()
        local lines, data = {}, {}
        if not s then
            local last = core().current
            data.state = "none"
            lines[1] = last
                    and ("no active session (last: %s, %s)"):format(
                        last.name,
                        last.exit_code and ("exit code " .. last.exit_code) or "terminated"
                    )
                or "no active session"
        else
            data.state, data.session = s.state, s.name
            local line = ("%s: %s"):format(s.name, s.state)
            local f = s.state == "stopped" and s:frame()
            if f and f.source and f.source.path then
                line = line .. (" at %s:%d in %s"):format(util.rel(f.source.path, ctx.cwd), f.line, f.name)
                data.frame = { path = f.source.path, line = f.line, name = f.name }
            end
            lines[1] = line
        end
        local nb, np = 0, 0
        for _, bp in ipairs(bps().list()) do
            if bp.kind == "probe" then
                np = np + 1
            else
                nb = nb + 1
            end
        end
        nb = nb + vim.tbl_count(bps().functions)
        lines[#lines + 1] = ("%d breakpoint%s, %d probe%s"):format(
            nb,
            nb == 1 and "" or "s",
            np,
            np == 1 and "" or "s"
        )
        data.breakpoints, data.probes = nb, np
        return { text = table.concat(lines, "\n"), data = data }
    end,
})

def({
    name = "run",
    control = true,
    summary = "Start the program under the debugger (replacing any running session) and wait for the first stop. Without a target, reruns the last program.",
    params = {
        {
            name = "target",
            type = "string",
            pos = 1,
            desc = "script.py, a C executable, or a .c file whose executable is next to it or in build/",
        },
        { name = "args", type = "string[]", dashdash = true, desc = "program arguments (CLI: after --)" },
        {
            name = "module",
            type = "string",
            desc = "python: run a module instead of a file (python -m MODULE), e.g. pytest",
        },
        { name = "lang", type = "string", enum = { "python", "c" }, desc = "detected from the target" },
        { name = "cwd", type = "string", desc = "program working directory" },
        { name = "build", type = "string", desc = "shell command to run first, e.g. make" },
        { name = "stop_on_entry", type = "boolean", desc = "stop at the first line (python) or main (c)" },
        WAIT,
        TIMEOUT,
    },
    run = function(a, ctx)
        local spec = core().last_spec
        if a.target or a.module or a.lang or not spec then
            spec = require("dbg.adapters").spec(a, ctx)
        elseif spec.build then
            require("dbg.build").run(spec.build, spec.cwd)
        end
        local w = launch_and_wait(spec, a, ctx)
        notify_agent(ctx, "started " .. spec.label)
        return wait_report(w, a, ctx)
    end,
})

def({
    name = "attach",
    control = true,
    summary = "Attach to a running process: --pid (C or python), or --port for python started with python -m debugpy --listen PORT.",
    params = {
        { name = "pid", type = "integer", desc = "process id" },
        { name = "port", type = "integer", desc = "debugpy port" },
        { name = "host", type = "string", desc = "debugpy host (default 127.0.0.1)" },
        { name = "lang", type = "string", enum = { "python", "c" }, desc = "python or c" },
        { name = "program", type = "string", desc = "C: the executable, for symbols" },
    },
    run = function(a, ctx)
        local spec = require("dbg.adapters").attach_spec(a, ctx)
        local w = launch_and_wait(spec, a, ctx)
        w.cancel()
        notify_agent(ctx, "attached to " .. spec.label)
        local s = core().active()
        return {
            text = ("attached to %s (%s)"):format(spec.label, s and s.state or "ended"),
            data = { state = s and s.state or "terminated" },
        }
    end,
})

def({
    name = "break",
    summary = "Set or update a breakpoint at file:line or on a function. Add a note so the user sees why it is there.",
    params = {
        {
            name = "location",
            type = "string",
            pos = 1,
            required = true,
            desc = "file:line or a function name",
        },
        { name = "condition", type = "string", cli = "if", desc = "stop only when this expression is true" },
        { name = "hit", type = "string", desc = "hit-count condition, e.g. 3 or >= 3 (adapter syntax)" },
        {
            name = "log",
            type = "string",
            desc = "print this message instead of stopping; {expr} is interpolated",
        },
        { name = "note", type = "string", desc = "note shown next to the line in the editor" },
    },
    run = function(a, ctx)
        local loc = location(a.location, ctx, true)
        if loc.func then
            local fb = bps().add_function(
                loc.func,
                { condition = a.condition, hit = a.hit, note = a.note, by = ctx.by }
            )
            bps().sync(nil)
            local state = not core().active() and "applies when a session starts"
                or (fb.verified == false and ("not verified: " .. (fb.message or "?")))
                or "set"
            return {
                text = ("#%d function %s: %s"):format(fb.id, fb.name, state),
                data = { id = fb.id, name = fb.name, verified = fb.verified },
            }
        end
        local bp, err = bps().add(
            loc.path,
            loc.line,
            { condition = a.condition, hit = a.hit, log = a.log, note = a.note, by = ctx.by }
        )
        if not bp then
            async.fail("%s", err)
        end
        bps().sync(loc.path)
        local text = bps().describe(bp, ctx.cwd)
        if not core().active() then
            text = text .. " (applies when a session starts)"
        end
        return { text = text, data = bps().export(bp) }
    end,
})

def({
    name = "toggle",
    agent = false,
    summary = "Toggle a breakpoint at file:line (default: the cursor line).",
    params = { { name = "location", type = "string", pos = 1, desc = "file:line" } },
    run = function(a, ctx)
        local loc = location(a.location, ctx, false)
        local bp = bps().at(loc.path, loc.line)
        if bp then
            if bp.probe then
                require("dbg.probes").items[bp.probe.id] = nil
            end
            bps().remove(bp)
            bps().sync(loc.path)
            return { text = "removed " .. bps().describe(bp, ctx.cwd) }
        end
        bp = assert(bps().add(loc.path, loc.line, { by = ctx.by }))
        bps().sync(loc.path)
        return { text = bps().describe(bp, ctx.cwd), data = bps().export(bp) }
    end,
})

def({
    name = "clear",
    summary = "Remove breakpoints and probes: at file:line, on a function, by --id, or --all (optionally only those created --by an author).",
    params = {
        { name = "location", type = "string", pos = 1, desc = "file:line or a function name" },
        { name = "id", type = "integer", desc = "id from breakpoints" },
        { name = "all", type = "boolean", desc = "remove all" },
        {
            name = "by",
            type = "string",
            desc = "with --all: only those created by this author (user, agent, ...)",
        },
    },
    run = function(a, ctx)
        local removed, paths, funcs = {}, {}, false
        local function rm(bp)
            removed[#removed + 1] = bps().describe(bp, ctx.cwd)
            paths[bp.path] = true
            if bp.probe then
                require("dbg.probes").items[bp.probe.id] = nil
            end
            bps().remove(bp)
        end
        local function rm_func(fb)
            removed[#removed + 1] = ("#%d function %s"):format(fb.id, fb.name)
            funcs = true
            bps().remove_function(fb)
        end
        if a.all then
            for _, bp in ipairs(bps().list()) do
                if not a.by or bp.by == a.by then
                    rm(bp)
                end
            end
            for _, fb in ipairs(vim.tbl_values(bps().functions)) do
                if not a.by or fb.by == a.by then
                    rm_func(fb)
                end
            end
        elseif a.id then
            local bp = bps().get(a.id)
            if bp then
                rm(bp)
            elseif bps().functions[a.id] then
                rm_func(bps().functions[a.id])
            else
                async.fail("no breakpoint #%d", a.id)
            end
        else
            local loc = location(a.location, ctx, true)
            if loc.func then
                for _, fb in ipairs(vim.tbl_values(bps().functions)) do
                    if fb.name == loc.func then
                        rm_func(fb)
                    end
                end
            else
                local bp = bps().at(loc.path, loc.line)
                if not bp then
                    async.fail("no breakpoint at %s:%d", util.rel(loc.path, ctx.cwd), loc.line)
                end
                rm(bp)
            end
        end
        for p in pairs(paths) do
            bps().sync(p)
        end
        if funcs then
            bps().sync(nil)
        end
        return {
            text = #removed == 0 and "nothing to remove" or ("removed:\n  " .. table.concat(removed, "\n  ")),
            data = { removed = #removed },
        }
    end,
})

def({
    name = "breakpoints",
    info = true,
    summary = "List breakpoints and probes with ids, authors, conditions, notes and whether the adapter verified them.",
    run = function(_, ctx)
        local lines, data = {}, {}
        for _, bp in ipairs(bps().list()) do
            lines[#lines + 1] = bps().describe(bp, ctx.cwd)
            data[#data + 1] = bps().export(bp)
        end
        for _, fb in pairs(bps().functions) do
            local l = ("#%d function %s"):format(fb.id, fb.name)
            if fb.by ~= "user" then
                l = l .. " [" .. fb.by .. "]"
            end
            if fb.condition then
                l = l .. " if " .. fb.condition
            end
            if fb.verified == false then
                l = l .. " - not verified" .. (fb.message and (": " .. fb.message) or "")
            end
            if fb.note then
                l = l .. " - " .. fb.note
            end
            lines[#lines + 1] = l
            data[#data + 1] =
                { id = fb.id, name = fb.name, by = fb.by, condition = fb.condition, note = fb.note }
        end
        if #lines == 0 then
            lines[1] = "no breakpoints"
        end
        return { text = table.concat(lines, "\n"), data = { breakpoints = data } }
    end,
})

def({
    name = "continue",
    control = true,
    summary = "Resume and wait for the next stop. Returns a snapshot, or the exit code, probe tables and output when the program ends.",
    params = { WAIT, TIMEOUT },
    run = function(a, ctx)
        local s = core().require_session("stopped")
        local w = core().next_stop()
        local ok, err = pcall(s.resume, s, "continue")
        if not ok then
            w.cancel()
            error(err, 0)
        end
        return wait_report(w, a, ctx)
    end,
})

def({
    name = "step",
    control = true,
    summary = "Step and wait for the stop: kind over (next line), in (into calls), out (finish the current function).",
    params = {
        {
            name = "kind",
            type = "string",
            pos = 1,
            enum = { "over", "in", "out" },
            desc = "over | in | out (default in; CLI shorthands: next, step, out)",
        },
        { name = "count", type = "integer", desc = "repeat this many times (default 1)" },
        {
            name = "granularity",
            type = "string",
            enum = { "line", "statement", "instruction" },
            desc = "default line",
        },
        WAIT,
        TIMEOUT,
    },
    run = function(a, ctx)
        local cmd = ({ over = "next", ["in"] = "stepIn", out = "stepOut" })[a.kind or "in"]
        if not cmd then
            async.fail("kind must be over, in or out")
        end
        local extra = a.granularity and { granularity = a.granularity } or nil
        local count = math.max(1, a.count or 1)
        local r
        for i = 1, count do
            local s = core().require_session("stopped")
            local w = core().next_stop()
            local ok, err = pcall(s.resume, s, cmd, extra)
            if not ok then
                w.cancel()
                error(err, 0)
            end
            if a.wait == false and i == count then
                w.cancel()
                return { text = "running", data = { state = "running" } }
            end
            r = w.wait(timeout_s(a) * 1000)
            if r.kind ~= "stopped" then
                break
            end
        end
        return snapshot().report(r, ctx, core().last_mark, timeout_s(a))
    end,
})

def({
    name = "until",
    control = true,
    summary = "Run to file:line (through a temporary breakpoint) and wait for the stop.",
    params = {
        { name = "location", type = "string", pos = 1, required = true, desc = "file:line" },
        WAIT,
        TIMEOUT,
    },
    run = function(a, ctx)
        local s = core().require_session("stopped")
        local loc = location(a.location, ctx, false)
        local bp, err = bps().add(loc.path, loc.line, { temp = true, by = ctx.by })
        if not bp then
            async.fail("%s", err)
        end
        bps().sync(loc.path)
        local w = core().next_stop()
        local ok, e = pcall(s.resume, s, "continue")
        if not ok then
            w.cancel()
            error(e, 0)
        end
        return wait_report(w, a, ctx)
    end,
})

def({
    name = "pause",
    control = true,
    summary = "Interrupt the running program and return a snapshot.",
    params = { TIMEOUT },
    run = function(a, ctx)
        local s = core().require_session()
        if s.state == "stopped" then
            return snapshot().build(s, ctx, core().last_mark)
        end
        if not s:thread_id() then
            local _, tb = s:try("threads", nil, 5000)
            s.threads = tb and tb.threads or {}
        end
        local w = core().next_stop()
        local err = s:try("pause", { threadId = s:thread_id() or 1 }, 5000)
        if err then
            w.cancel()
            async.fail("pause: %s", err)
        end
        return wait_report(w, { timeout = a.timeout or 10 }, ctx)
    end,
})

def({
    name = "wait",
    summary = "Wait for the running program to stop or exit; returns the snapshot or exit report.",
    params = { TIMEOUT },
    run = function(a, ctx)
        local s = core().active()
        if not s then
            if core().current then
                return snapshot().ended(core().current, ctx, core().last_mark)
            end
            async.fail("no debug session")
        end
        if s.state == "stopped" then
            return snapshot().build(s, ctx, core().last_mark)
        end
        return wait_report(core().next_stop(), a, ctx)
    end,
})

def({
    name = "stop",
    control = true,
    summary = "Terminate the program and end the session.",
    run = function(_, ctx)
        local s = core().active()
        if not s then
            return { text = "no active session", data = { state = "none" } }
        end
        core().stop_all()
        notify_agent(ctx, "stopped " .. s.name)
        return snapshot().ended(s, ctx, core().last_mark)
    end,
})

def({
    name = "snapshot",
    info = true,
    summary = "Report the current stop again: location, source, stack, locals, watches and new output.",
    run = function(_, ctx)
        local s = core().require_session("stopped")
        return snapshot().build(s, ctx, core().last_mark)
    end,
})

def({
    name = "eval",
    info = true,
    echo = true,
    summary = "Evaluate an expression in the selected frame (python also runs statements, e.g. x = 1). Shows one level of children.",
    params = {
        { name = "expr", type = "string", pos = 1, join = true, required = true, desc = "expression" },
        { name = "frame", type = "integer", desc = "frame number from stack (default: selected frame)" },
        { name = "depth", type = "integer", desc = "levels of children to show (default 1, 0 = none)" },
    },
    run = function(a, ctx)
        local s = core().require_session()
        local expr = a.expr or ctx.selection or ctx.cword
        if not expr or expr == "" then
            async.fail("missing expression")
        end
        local frame
        if s.state == "stopped" then
            frame = a.frame and s.frames[a.frame + 1] or s:frame()
            if a.frame and not frame then
                async.fail("no frame #%d", a.frame)
            end
        end
        local err, body = s:try(
            "evaluate",
            { expression = expr, frameId = frame and frame.id, context = s:eval_context() },
            15000
        )
        if err then
            async.fail("%s", err)
        end
        local ref = body.variablesReference or 0
        local head = (body.type and body.type ~= "" and (body.type .. ": ") or "") .. (body.result or "")
        if head == "" then
            head = "ok (no value)"
        end
        if ref > 0 then
            head = head .. "  #" .. ref
        end
        local lines = { head }
        local depth = a.depth or 1
        if ref > 0 and depth > 0 then
            vim.list_extend(lines, snapshot().children(s, ref, depth, "  ", { limit = 30 }))
        end
        core().emit("changed", s)
        return {
            text = table.concat(lines, "\n"),
            data = { result = body.result, type = body.type, ref = ref },
        }
    end,
})

def({
    name = "vars",
    info = true,
    summary = "List variables: every scope of the selected frame, or the children of a #ref, a variable name or an expression.",
    params = {
        {
            name = "ref",
            type = "string",
            pos = 1,
            join = true,
            desc = "#ref from a snapshot, a variable name, or an expression",
        },
        { name = "depth", type = "integer", desc = "levels to expand (default 1)" },
        { name = "all", type = "boolean", desc = "include modules, functions and dunder groups" },
    },
    run = function(a, ctx)
        local s = core().require_session("stopped")
        local f = s:frame()
        if not f then
            async.fail("no frame selected")
        end
        local depth = a.depth or 1
        local opts = { all = a.all, limit = 200 }
        local ref = a.ref and tonumber((a.ref:gsub("^#", "")))
        if ref then
            return { text = table.concat(snapshot().children(s, ref, depth, "", opts), "\n") }
        end
        local body = s:req("scopes", { frameId = f.id })
        local lines = {}
        for _, scope in ipairs(body.scopes or {}) do
            if not a.ref then
                if not scope.expensive or a.all then
                    lines[#lines + 1] = scope.name .. ":"
                    vim.list_extend(
                        lines,
                        snapshot().children(s, scope.variablesReference, depth, "  ", opts)
                    )
                end
            elseif not scope.expensive then
                local vb = s:req("variables", { variablesReference = scope.variablesReference })
                for _, v in ipairs(vb.variables or {}) do
                    if v.name == a.ref then
                        lines[1] = snapshot().fmt_var(v)
                        if (v.variablesReference or 0) > 0 then
                            vim.list_extend(
                                lines,
                                snapshot().children(s, v.variablesReference, depth, "  ", opts)
                            )
                        end
                        return { text = table.concat(lines, "\n") }
                    end
                end
            end
        end
        if a.ref then
            -- not a plain local: evaluate it (items[0], obj.field, p->next)
            local err, eb =
                s:try("evaluate", { expression = a.ref, frameId = f.id, context = "watch" }, 10000)
            if err then
                async.fail("%s", err)
            end
            lines[1] = snapshot().fmt_var({
                name = a.ref,
                value = eb.result,
                type = eb.type,
                variablesReference = eb.variablesReference,
            })
            if (eb.variablesReference or 0) > 0 then
                vim.list_extend(lines, snapshot().children(s, eb.variablesReference, depth, "  ", opts))
            end
        end
        return { text = table.concat(lines, "\n") }
    end,
})

def({
    name = "set",
    control = true,
    echo = true,
    summary = "Assign a new value to a variable (or assignable expression) in the selected frame.",
    params = {
        {
            name = "name",
            type = "string",
            pos = 1,
            required = true,
            desc = "variable or expression to assign",
        },
        {
            name = "value",
            type = "string",
            pos = 2,
            join = true,
            required = true,
            desc = "new value (expression)",
        },
    },
    run = function(a)
        local s = core().require_session("stopped")
        local f = s:frame()
        local err, body
        if s.caps.supportsSetExpression then
            err, body =
                s:try("setExpression", { expression = a.name, value = a.value, frameId = f and f.id }, 10000)
        end
        if not body and f then
            local sb = s:req("scopes", { frameId = f.id })
            for _, scope in ipairs(sb.scopes or {}) do
                if not scope.expensive and not body then
                    local vb = s:req("variables", { variablesReference = scope.variablesReference })
                    for _, v in ipairs(vb.variables or {}) do
                        if v.name == a.name then
                            err, body = s:try("setVariable", {
                                variablesReference = scope.variablesReference,
                                name = a.name,
                                value = a.value,
                            }, 10000)
                            break
                        end
                    end
                end
            end
        end
        if not body then
            async.fail("%s", err or ("no variable %q in this frame"):format(a.name))
        end
        core().emit("changed", s)
        return {
            text = ("%s = %s"):format(a.name, body.value or "?"),
            data = { value = body.value, type = body.type },
        }
    end,
})

def({
    name = "stack",
    info = true,
    summary = "Call stack of the stopped thread; * marks the selected frame.",
    params = { { name = "levels", type = "integer", desc = "frames to show (default 30)" } },
    run = function(a, ctx)
        local s = core().require_session("stopped")
        local levels = a.levels or 30
        if levels > #s.frames and (s.total_frames or 0) > #s.frames then
            local st = s:req("stackTrace", { threadId = s:thread_id(), startFrame = 0, levels = levels })
            s.frames = st.stackFrames or s.frames
        end
        local lines, data = {}, {}
        for i = 1, math.min(levels, #s.frames) do
            local f = s.frames[i]
            f.index = i - 1
            lines[#lines + 1] = snapshot().frame_line(f, ctx.cwd, i == s.frame_index)
            data[#data + 1] = { name = f.name, path = f.source and f.source.path, line = f.line }
        end
        return { text = table.concat(lines, "\n"), data = { frames = data } }
    end,
})

def({
    name = "frame",
    summary = "Select frame N from stack for eval, vars and locals; the editor jumps there.",
    params = { { name = "n", type = "integer", pos = 1, required = true, desc = "frame number" } },
    run = function(a, ctx)
        local s = core().require_session("stopped")
        local n = a.n or 0
        if not s.frames[n + 1] then
            async.fail("no frame #%d (the stack has %d)", n, #s.frames)
        end
        s.frame_index = n + 1
        core().emit("frame", s)
        return snapshot().build(s, ctx, nil)
    end,
})

def({
    name = "threads",
    info = true,
    summary = "List threads; --select ID shows that thread's stack.",
    params = { { name = "select", type = "integer", desc = "thread id to switch to" } },
    run = function(a, ctx)
        local s = core().require_session()
        local tb = s:req("threads")
        s.threads = tb.threads or {}
        if a.select then
            if s.state ~= "stopped" then
                async.fail("the program is running; pause first")
            end
            local st = s:req("stackTrace", { threadId = a.select, startFrame = 0, levels = s.max_frames })
            s.stop.thread_id = a.select
            s.frames = st.stackFrames or {}
            s.frame_index = 1
            core().emit("frame", s)
            return snapshot().build(s, ctx, nil)
        end
        local lines = {}
        for _, t in ipairs(s.threads) do
            lines[#lines + 1] = ("%s%d %s"):format(t.id == s:thread_id() and "*" or " ", t.id, t.name or "")
        end
        return { text = table.concat(lines, "\n"), data = { threads = s.threads } }
    end,
})

def({
    name = "watch",
    summary = "Add an expression to evaluate at every stop (shown in snapshots); --remove drops it; no argument lists watches.",
    params = {
        { name = "expr", type = "string", pos = 1, join = true, desc = "expression" },
        { name = "remove", type = "boolean", desc = "remove instead of add" },
    },
    run = function(a)
        local w = core().watches
        if a.expr and a.expr ~= "" then
            if a.remove then
                for i = #w, 1, -1 do
                    if w[i] == a.expr then
                        table.remove(w, i)
                    end
                end
            elseif not vim.tbl_contains(w, a.expr) then
                w[#w + 1] = a.expr
            end
        end
        local s = core().active()
        local f = s and s.state == "stopped" and s:frame()
        local lines = {}
        for _, e in ipairs(w) do
            local val = ""
            if f then
                local err, body =
                    s:try("evaluate", { expression = e, frameId = f.id, context = "watch" }, 5000)
                val = " = " .. (err and ("<" .. err .. ">") or util.trunc(body.result, 120))
            end
            lines[#lines + 1] = e .. val
        end
        core().emit("changed", s)
        return { text = #lines > 0 and table.concat(lines, "\n") or "no watches", data = { watches = w } }
    end,
})

def({
    name = "output",
    info = true,
    summary = "Program output (stdout and stderr) of the current session.",
    params = {
        { name = "tail", type = "integer", desc = "last N lines (default 50)" },
        { name = "all", type = "boolean", desc = "include debugger messages (console category)" },
    },
    run = function(a)
        local text = {}
        for _, e in ipairs(core().output_since(core().launch_mark or 0)) do
            if a.all or e.category ~= "console" then
                text[#text + 1] = e.text
            end
        end
        local all = table.concat(text):gsub("\n$", "")
        if all == "" then
            return { text = "no output", data = { lines = {} } }
        end
        local lines = vim.split(all, "\n", { plain = true })
        local n = a.tail or 50
        if #lines > n then
            lines = vim.list_slice(lines, #lines - n + 1)
        end
        return { text = table.concat(lines, "\n"), data = { lines = lines } }
    end,
})

def({
    name = "probe",
    summary = "Record expressions every time file:line runs, without stopping (a logpoint that fills a table). Results show up in snapshots, exit reports and probes.",
    params = {
        { name = "location", type = "string", pos = 1, required = true, desc = "file:line" },
        {
            name = "exprs",
            type = "string[]",
            pos = 2,
            required = true,
            desc = "expressions to record (no braces)",
        },
        { name = "max", type = "integer", desc = "stop recording after this many hits (default 100)" },
        { name = "note", type = "string", desc = "note shown next to the line" },
    },
    run = function(a, ctx)
        local loc = location(a.location, ctx, false)
        local exprs = a.exprs or {}
        if #exprs == 0 then
            async.fail("give at least one expression to record")
        end
        local probes = require("dbg.probes")
        local p, err = probes.add(loc.path, loc.line, exprs, { max = a.max, note = a.note, by = ctx.by })
        if not p then
            async.fail("%s", err)
        end
        bps().sync(loc.path)
        local text = ("probe #%d at %s:%d records %s"):format(
            p.id,
            util.rel(p.bp.path, ctx.cwd),
            p.bp.line,
            table.concat(exprs, ", ")
        )
        if p.bp.verified == false then
            text = text .. " - not verified: " .. (p.bp.message or "?")
        end
        if not core().active() then
            text = text .. " (applies when a session starts)"
        end
        return { text = text, data = probes.export(p) }
    end,
})

def({
    name = "probes",
    info = true,
    summary = "Show probe results as tables; --clear removes probes (all, or the given id).",
    params = {
        { name = "id", type = "integer", pos = 1, desc = "probe id" },
        { name = "clear", type = "boolean", desc = "remove probes and their results" },
        { name = "rows", type = "integer", desc = "rows per table (default 50, newest kept)" },
    },
    run = function(a, ctx)
        local probes = require("dbg.probes")
        local ids = a.id and { a.id } or vim.tbl_keys(probes.items)
        table.sort(ids)
        if a.clear then
            local paths = {}
            for _, id in ipairs(ids) do
                local p = probes.items[id]
                if p then
                    paths[p.bp.path] = true
                    probes.remove(p)
                end
            end
            for path in pairs(paths) do
                bps().sync(path)
            end
            return { text = ("removed %d probe%s"):format(#ids, #ids == 1 and "" or "s") }
        end
        local lines, data = {}, {}
        for _, id in ipairs(ids) do
            local p = probes.items[id]
            if not p then
                async.fail("no probe #%d", id)
            end
            vim.list_extend(lines, probes.render(p, ctx.cwd, a.rows or 50))
            data[#data + 1] = probes.export(p)
        end
        return { text = #lines > 0 and table.concat(lines, "\n") or "no probes", data = { probes = data } }
    end,
})

def({
    name = "exceptions",
    summary = "Choose which exceptions stop the program (filter ids come from the adapter); none disables; no argument lists the filters.",
    params = { { name = "filters", type = "string[]", pos = 1, desc = "filter ids, or none" } },
    run = function(a)
        local s = core().active()
        if a.filters and #a.filters > 0 then
            bps().exception_filters = a.filters[1] == "none" and {} or a.filters
            if s then
                local err = bps().sync_exceptions(s)
                if err then
                    async.fail("setExceptionBreakpoints: %s", err)
                end
            end
        end
        local lines = {}
        if s then
            local active = bps().exception_filters_for(s)
            for _, f in ipairs(s.caps.exceptionBreakpointFilters or {}) do
                lines[#lines + 1] = ("%s %s - %s"):format(
                    vim.tbl_contains(active, f.filter) and "[x]" or "[ ]",
                    f.filter,
                    f.label or ""
                )
            end
        else
            lines[1] = "active filters: "
                .. (bps().exception_filters and table.concat(bps().exception_filters, ", ") or "adapter defaults")
                .. " (start a session to list the adapter's filters)"
        end
        return { text = table.concat(lines, "\n") }
    end,
})

def({
    name = "doctor",
    info = true,
    summary = "Show which debug adapters are installed and where they were found.",
    run = function()
        return { text = table.concat(require("dbg.install").status(), "\n") }
    end,
})

def({
    name = "install",
    agent = false,
    summary = "Install debug adapters (default: every enabled language) through mise or nix.",
    params = {
        { name = "langs", type = "string[]", pos = 1, desc = "python, c" },
        {
            name = "backend",
            type = "string",
            enum = { "mise", "nix" },
            desc = "force a backend (reinstalls)",
        },
    },
    run = function(a)
        local install = require("dbg.install")
        local langs = (a.langs and #a.langs > 0) and a.langs or config().languages
        local lines = {}
        for _, lang in ipairs(langs) do
            local name = install.adapter_for(lang)
            if not name then
                async.fail("unknown language %q", lang)
            end
            local found = install.resolve(name)
            if found and not a.backend then
                lines[#lines + 1] = ("%s: %s already available via %s"):format(lang, name, found.source)
            else
                local r = install.install(name, a.backend)
                lines[#lines + 1] = ("%s: installed %s with %s"):format(lang, name, r.source)
            end
        end
        return { text = table.concat(lines, "\n") }
    end,
})

-- invocation -----------------------------------------------------------------

local function coerce(op, a, ctx)
    for _, p in ipairs(op.params) do
        local v = a[p.name]
        if v ~= nil then
            if p.type == "integer" or p.type == "number" then
                local n = tonumber(v)
                if not n then
                    return ("%s must be a number"):format(p.name)
                end
                a[p.name] = p.type == "integer" and math.floor(n) or n
            elseif p.type == "boolean" then
                if type(v) == "string" then
                    v = v == "true" or v == "1" or v == "yes"
                end
                a[p.name] = v and true or false
            elseif p.type == "string[]" then
                if type(v) ~= "table" then
                    a[p.name] = { tostring(v) }
                end
            elseif p.type == "string" and type(v) ~= "string" then
                a[p.name] = type(v) == "table" and table.concat(v, " ") or tostring(v)
            end
            if p.enum and type(a[p.name]) == "string" and not vim.tbl_contains(p.enum, a[p.name]) then
                return ("%s must be one of: %s"):format(p.name, table.concat(p.enum, ", "))
            end
        elseif p.required and ctx.remote then
            return ("missing %s"):format(p.name)
        end
    end
end

--- One-line rendering of a call, for the console log.
function M.describe_call(op, a)
    local parts = { op.name }
    local function q(v)
        return v:find("[%s\"']") and vim.inspect(v) or v
    end
    for _, p in ipairs(op.params) do
        local v = a[p.name]
        if v ~= nil then
            if p.type == "boolean" then
                parts[#parts + 1] = (v and "--" or "--no-") .. (p.cli or p.name)
            else
                local s = type(v) == "table" and table.concat(vim.tbl_map(q, v), " ") or q(tostring(v))
                if p.pos then
                    parts[#parts + 1] = s
                elseif p.dashdash then
                    parts[#parts + 1] = "-- " .. s
                else
                    parts[#parts + 1] = "--" .. (p.cli or p.name) .. " " .. s
                end
            end
        end
    end
    return table.concat(parts, " ")
end

---@param cb fun(err: string?, result: {text: string, data: table}?)
function M.invoke(name, args, ctx, cb)
    local op, preset = M.resolve(name)
    if not op then
        return cb(("unknown command %q (dbg help lists commands)"):format(tostring(name)))
    end
    ctx = ctx or {}
    ctx.cwd = ctx.cwd or vim.uv.cwd()
    ctx.by = ctx.by or "user"
    if ctx.remote and op.agent == false then
        return cb(("%s is only available to the user"):format(op.name))
    end
    if ctx.remote and op.control and config().agent.allow == "propose" then
        return cb(
            ("%s is not allowed: the user lets agents set breakpoints, probes and read state only (agent.allow = 'propose')"):format(
                op.name
            )
        )
    end
    local a = {}
    for k, v in pairs(preset or {}) do
        a[k] = v
    end
    for k, v in pairs(type(args) == "table" and args or {}) do
        if v ~= vim.NIL then
            a[k] = v
        end
    end
    local err = coerce(op, a, ctx)
    if err then
        return cb(err)
    end
    if ctx.remote then
        require("dbg.ui.console").action(ctx.by, M.describe_call(op, a))
    end
    local done = cb
    if ctx.remote and op.echo then
        -- show the agent's eval/set results to the user watching the console
        done = function(e, res)
            local text = e and ("error: " .. tostring(e)) or (res and res.text) or ""
            if text ~= "" then
                require("dbg.ui.console").result(text)
            end
            cb(e, res)
        end
    end
    async.run(function()
        return op.run(a, ctx)
    end, done)
end

-- schemas and help -------------------------------------------------------------

function M.mcp_tools()
    local tools = {}
    for _, op in ipairs(M.list) do
        if op.agent ~= false then
            local props, required = {}, {}
            for _, p in ipairs(op.params) do
                local schema = p.type == "string[]" and { type = "array", items = { type = "string" } }
                    or { type = p.type }
                schema.description = p.desc
                schema.enum = p.enum
                props[p.name] = schema
                if p.required then
                    required[#required + 1] = p.name
                end
            end
            tools[#tools + 1] = {
                name = op.name,
                description = op.summary,
                inputSchema = {
                    type = "object",
                    properties = next(props) and props or vim.empty_dict(),
                    required = #required > 0 and required or nil,
                },
            }
        end
    end
    return tools
end

function M.usage(op)
    local parts = { "dbg " .. op.name }
    local pos = vim.tbl_filter(function(p)
        return p.pos ~= nil
    end, op.params)
    table.sort(pos, function(x, y)
        return x.pos < y.pos
    end)
    for _, p in ipairs(pos) do
        local n = p.name:upper() .. ((p.type == "string[]" or p.join) and "..." or "")
        parts[#parts + 1] = p.required and n or ("[" .. n .. "]")
    end
    for _, p in ipairs(op.params) do
        if p.dashdash then
            parts[#parts + 1] = "[-- " .. p.name:upper() .. "...]"
        end
    end
    return table.concat(parts, " ")
end

function M.help(name)
    if name then
        local op = M.resolve(name)
        if not op then
            return ("unknown command %q"):format(name)
        end
        local lines = { M.usage(op), "", op.summary }
        local opts = {}
        for _, p in ipairs(op.params) do
            if not p.pos and not p.dashdash then
                local flag = "--" .. (p.cli or p.name):gsub("_", "-")
                if p.type ~= "boolean" then
                    flag = flag .. " " .. p.type:upper():gsub("%[%]", "")
                end
                opts[#opts + 1] = ("  %-26s %s"):format(flag, p.desc or "")
            end
        end
        if #opts > 0 then
            lines[#lines + 1] = ""
            lines[#lines + 1] = "options:"
            vim.list_extend(lines, opts)
        end
        return table.concat(lines, "\n")
    end
    local lines = {
        "usage: dbg [--server ADDR] [--json] [--by NAME] COMMAND [ARGS]",
        "       dbg mcp         serve the same commands over MCP (stdio)",
        "       dbg server      print (or start) the Neovim server dbg talks to",
        "",
        "commands:",
    }
    for _, op in ipairs(M.list) do
        lines[#lines + 1] = ("  %-12s %s"):format(op.name, op.summary)
    end
    lines[#lines + 1] = ""
    lines[#lines + 1] =
        "shorthands: next/n = step over, s = step in, out/finish = step out, c, b, p = eval, bt = stack"
    lines[#lines + 1] = "dbg help COMMAND shows options."
    return table.concat(lines, "\n")
end

return M
