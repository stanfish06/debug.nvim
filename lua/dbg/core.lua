-- Session registry shared by the editor UI and remote (CLI/MCP) callers.
-- Events (core.on): session(s) stopped(s, stop) continued(s) terminated(s) output(s, entry) frame(s) changed()
local async = require("dbg.async")
local log = require("dbg.log")
local Session = require("dbg.dap.session")

local M = {}

M.sessions = {}
M.current = nil
M.last_spec = nil ---@type dbg.LaunchSpec?
M.watches = {}
-- program output of all sessions: { seq, session, category, text }
M.output = {} ---@type {seq: integer, session: dbg.Session, category: string, text: string}[]
M.out_seq = 0

local handlers = {}

function M.on(event, fn)
    local list = handlers[event] or {}
    handlers[event] = list
    list[#list + 1] = fn
    return function()
        for i, f in ipairs(list) do
            if f == fn then
                table.remove(list, i)
                return
            end
        end
    end
end

function M.emit(event, ...)
    for _, fn in ipairs(vim.list_slice(handlers[event] or {})) do
        local ok, err = pcall(fn, ...)
        if not ok then
            log.error("core %s handler: %s", event, err)
        end
    end
end

function M.active()
    local s = M.current
    if s and s.state ~= "terminated" then
        return s
    end
end

function M.require_session(want)
    local s = M.active()
    if not s then
        async.fail("no active debug session; start one with run")
    end
    if want == "stopped" and s.state ~= "stopped" then
        async.fail("the program is %s, not stopped; use pause, or wait for a breakpoint", s.state)
    end
    return s
end

local function push_output(s, entry)
    M.out_seq = M.out_seq + 1
    local e = { seq = M.out_seq, session = s.id, category = entry.category, text = entry.text }
    M.output[#M.output + 1] = e
    if #M.output > 5000 then
        M.output = vim.list_slice(M.output, 1001)
    end
    M.emit("output", s, e)
end

--- Output entries newer than seq mark.
function M.output_since(mark)
    local out = {}
    for i = #M.output, 1, -1 do
        local e = M.output[i]
        if e.seq <= mark then
            break
        end
        table.insert(out, 1, e)
    end
    return out
end

local function wire(s)
    s.configure = function(sess)
        require("dbg.breakpoints").sync_all(sess)
    end
    s.output_filters = { require("dbg.probes").filter }
    s.reverse_handlers = {
        runInTerminal = function(sess, args)
            return require("dbg.ui.terminal").run(sess, args)
        end,
        startDebugging = function(sess, args)
            M.start_child(sess, args)
            return {}
        end,
    }
    s:on("stopped", function(stop)
        M.current = s
        M.emit("stopped", s, stop)
    end)
    s:on("continued", function()
        M.emit("continued", s)
    end)
    s:on("output", function(entry)
        push_output(s, entry)
    end)
    s:on("breakpoint", function(body)
        require("dbg.breakpoints").on_event(s, body)
    end)
    s:on("terminated", function()
        if M.current == s and s.parent and s.parent.state ~= "terminated" then
            M.current = s.parent
        end
        M.emit("terminated", s)
    end)
end

function M.start_child(parent, args)
    local cfg = vim.deepcopy(args.configuration or {})
    cfg.request = args.request or cfg.request or "launch"
    local s = Session.new({
        adapter = parent.adapter,
        config = cfg,
        parent = parent,
        lang = parent.lang,
        name = cfg.name,
    })
    wire(s)
    table.insert(M.sessions, s)
    M.emit("session", s)
    async.run(function()
        s:start()
    end, function(err)
        if err then
            log.error("child session: %s", err)
        end
    end)
end

function M.stop_all()
    for _, s in ipairs(M.sessions) do
        if s.state ~= "terminated" then
            s:terminate()
        end
    end
end

--- Inside a task: replace any running session with a new one built from spec.
--- before_start(s) runs after the session exists and before it launches (register waiters there).
---@param spec {lang: string, adapter_name: string, config: table, label?: string, cwd?: string}
function M.launch(spec, before_start)
    M.stop_all()
    local adapter = require("dbg.install").ensure(spec.adapter_name)
    local s = Session.new({
        adapter = adapter,
        config = vim.deepcopy(spec.config),
        lang = spec.lang,
        name = spec.label,
    })
    wire(s)
    M.sessions = vim.tbl_filter(function(x)
        return x.state ~= "terminated"
    end, M.sessions)
    table.insert(M.sessions, s)
    M.current = s
    M.last_spec = spec
    M.launch_mark = M.out_seq
    if before_start then
        before_start(s)
    end
    M.emit("session", s)
    local ok, err = pcall(s.start, s)
    if not ok then
        -- leave nothing half-started behind
        pcall(s.terminate, s)
        error(err, 0)
    end
    return s
end

--- Waiter for the next stop of any session, or the end of the root session.
--- Create it before resuming so a fast stop is not missed.
function M.next_stop()
    local w = { done = false }
    local unsub = {}
    local function finish(kind, s)
        if w.done then
            return
        end
        w.done = true
        w.result = { kind = kind, session = s }
        for _, u in ipairs(unsub) do
            u()
        end
        if w.cb then
            local cb = w.cb
            w.cb = nil
            cb(w.result)
        end
    end
    unsub[1] = M.on("stopped", function(s)
        finish("stopped", s)
    end)
    unsub[2] = M.on("terminated", function(s)
        if not s.parent then
            finish("terminated", s)
        end
    end)
    function w.wait(ms)
        if w.done then
            return w.result
        end
        local ok, r = async.await_timeout(ms, function(cb)
            w.cb = cb
        end)
        if not ok then
            finish("timeout", M.active())
            return { kind = "timeout", session = M.active() }
        end
        return r
    end
    function w.cancel()
        finish("cancelled")
    end
    return w
end

return M
