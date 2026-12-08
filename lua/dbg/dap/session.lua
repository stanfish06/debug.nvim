-- One debug adapter connection: request/response bookkeeping, lifecycle and stop state.
-- Events (session:on): stopped(stop) continued() output(entry) exited(code) terminated()
-- breakpoint(body) thread(body) event(name, body).
local async = require("dbg.async")
local log = require("dbg.log")
local rpc = require("dbg.dap.rpc")

local M = {}

---@class dbg.Waiter
---@field pred fun(): boolean
---@field cb? fun(ok: boolean)  set once the waiting task yields

---@class dbg.Session
---@field id integer
---@field name string
---@field lang? string
---@field adapter {command?: string[], cwd?: string, env?: table, host?: string, port?: integer, id?: string}
---@field config table
---@field parent? dbg.Session
---@field caps table
---@field seq integer
---@field pending table<integer, fun(err?: string, body?: table)>
---@field handlers table<string, function[]>
---@field waiters dbg.Waiter[]
---@field reverse_handlers? table<string, function>
---@field state "new"|"starting"|"running"|"stopped"|"terminated"
---@field threads table[]
---@field frames table[]
---@field total_frames? integer
---@field frame_index integer
---@field stop? table
---@field stop_gen integer
---@field output_filters function[]
---@field stderr string[]
---@field sent_files table
---@field max_frames integer
---@field bp_requests? integer  in-flight set*Breakpoints requests
---@field process? table
---@field exit_code? integer
---@field configure? fun(s: dbg.Session)
local Session = {}
Session.__index = Session
M.Session = Session

local next_id = 0

--- Source file of a stack frame, if it exists on disk (lldb-dap reports "lib.so`func" pseudo-paths).
function M.frame_path(f)
    local p = f and f.source and f.source.path
    if p and vim.uv.fs_stat(p) then
        return p
    end
end

---@param opts {adapter: {command?: string[], cwd?: string, env?: table, host?: string, port?: integer, id?: string}, config: table, name?: string, lang?: string, parent?: dbg.Session}
function M.new(opts)
    next_id = next_id + 1
    return setmetatable({
        id = next_id,
        name = opts.name or opts.config.name or ("session " .. next_id),
        lang = opts.lang,
        adapter = opts.adapter,
        config = opts.config,
        parent = opts.parent,
        caps = {},
        seq = 0,
        pending = {},
        handlers = {},
        waiters = {},
        state = "new",
        threads = {},
        frames = {},
        frame_index = 1,
        stop = nil,
        stop_gen = 0,
        output_filters = {},
        stderr = {},
        sent_files = {},
        max_frames = 50,
    }, Session)
end

function Session:on(event, fn)
    local list = self.handlers[event] or {}
    self.handlers[event] = list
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

function Session:emit(event, ...)
    for _, fn in ipairs(vim.list_slice(self.handlers[event] or {})) do
        local ok, err = pcall(fn, ...)
        if not ok then
            log.error("session %s handler: %s", event, err)
        end
    end
end

-- Re-check predicate waiters; runs after every adapter message and state change.
function Session:_poke()
    for i = #self.waiters, 1, -1 do
        local w = self.waiters[i]
        if w.pred() then
            table.remove(self.waiters, i)
            if w.cb then
                w.cb(true)
            end
        end
    end
end

--- Inside a task: wait until pred() holds. Returns false on timeout.
function Session:wait_until(pred, timeout_ms)
    if pred() then
        return true
    end
    local w = { pred = pred } ---@type dbg.Waiter
    local ok = async.await_timeout(timeout_ms, function(cb)
        w.cb = cb
        table.insert(self.waiters, w)
    end)
    if not ok then
        for i, x in ipairs(self.waiters) do
            if x == w then
                table.remove(self.waiters, i)
                break
            end
        end
    end
    return ok
end

function Session:stderr_tail()
    local s = vim.trim(table.concat(self.stderr))
    if s == "" then
        return ""
    end
    return "\nadapter stderr:\n" .. require("dbg.util").tail(s, 15)
end

local function response_error(msg)
    local e = msg.body and msg.body.error
    if e and e.format then
        return (
            e.format:gsub("{([%w_]+)}", function(k)
                return e.variables and e.variables[k] or ("{" .. k .. "}")
            end)
        )
    end
    return msg.message or (msg.command .. " failed")
end

function Session:request(command, arguments, cb)
    if self.closed or not self.transport then
        if cb then
            vim.schedule(function()
                cb("debug session has ended")
            end)
        end
        return
    end
    self.seq = self.seq + 1
    if command:match("^set%a*Breakpoints$") then
        -- count in-flight breakpoint requests; gdb prints their messages as stdout (see _on_output)
        self.bp_requests = (self.bp_requests or 0) + 1
        local inner = cb
        cb = function(...)
            self.bp_requests = self.bp_requests - 1
            if inner then
                inner(...)
            end
        end
    end
    if cb then
        self.pending[self.seq] = cb
    end
    self.transport:send({ seq = self.seq, type = "request", command = command, arguments = arguments })
    return self.seq
end

--- Inside a task: send a request; returns err, body.
function Session:try(command, arguments, timeout_ms)
    local ok, err, body = async.await_timeout(timeout_ms or 30000, function(cb)
        self:request(command, arguments, cb)
    end)
    if not ok then
        return command .. " timed out"
    end
    return err, body
end

--- Inside a task: send a request; raises a user-facing error on failure.
function Session:req(command, arguments, timeout_ms)
    local err, body = self:try(command, arguments, timeout_ms)
    if err then
        async.fail("%s: %s", command, err)
    end
    return body or {}
end

function Session:_respond(req, success, body, message)
    if self.closed then
        return
    end
    self.seq = self.seq + 1
    self.transport:send({
        seq = self.seq,
        type = "response",
        request_seq = req.seq,
        command = req.command,
        success = success,
        body = body,
        message = (not success) and message or nil,
    })
end

function Session:_on_message(msg)
    if msg.type == "response" then
        local cb = self.pending[msg.request_seq]
        self.pending[msg.request_seq] = nil
        if cb then
            if msg.success then
                cb(nil, msg.body or {})
            else
                cb(response_error(msg), msg.body)
            end
        end
    elseif msg.type == "event" then
        self:_on_event(msg.event, msg.body or {})
    elseif msg.type == "request" then
        local handler = self.reverse_handlers and self.reverse_handlers[msg.command]
        if handler then
            async.run(function()
                return handler(self, msg.arguments or {})
            end, function(err, body)
                self:_respond(msg, err == nil, body, err)
            end)
        else
            self:_respond(msg, false, nil, "unsupported request: " .. tostring(msg.command))
        end
    end
    self:_poke()
end

function Session:_on_event(event, body)
    if event == "initialized" then
        self.initialized = true
    elseif event == "stopped" then
        self:_on_stopped(body)
    elseif event == "continued" then
        if body.allThreadsContinued ~= false or not self.stop or body.threadId == self.stop.thread_id then
            self:_set_running()
        end
    elseif event == "output" then
        self:_on_output(body)
    elseif event == "exited" then
        self.exit_code = body.exitCode
        self:emit("exited", body.exitCode)
    elseif event == "terminated" then
        self:_set_terminated()
        -- the client ends the session with disconnect once the adapter reports termination
        async.run(function()
            if not self.closed and not self.disconnect_sent then
                self.disconnect_sent = true
                self:try("disconnect", { terminateDebuggee = true }, 2000)
            end
            self:close()
        end)
    elseif event == "thread" then
        if body.reason == "exited" then
            self.threads = vim.tbl_filter(function(t)
                return t.id ~= body.threadId
            end, self.threads)
        end
        self:emit("thread", body)
    elseif event == "breakpoint" then
        self:emit("breakpoint", body)
    elseif event == "process" then
        self.process = body
    elseif event == "capabilities" then
        self.caps = vim.tbl_extend("force", self.caps, body.capabilities or {})
    end
    self:emit("event", event, body)
end

function Session:_set_running()
    if self.state == "terminated" then
        return
    end
    self.stop_gen = self.stop_gen + 1
    local was = self.state
    self.state = "running"
    self.frames = {}
    if was ~= "running" then
        self:emit("continued")
    end
    self:_poke()
end

function Session:_set_terminated()
    if self.state == "terminated" then
        return
    end
    self.stop_gen = self.stop_gen + 1
    self.state = "terminated"
    self.frames = {}
    self:emit("terminated")
    self:_poke()
end

-- Linux signal numbers
M.SIGNALS = {
    [1] = "SIGHUP",
    [2] = "SIGINT",
    [3] = "SIGQUIT",
    [4] = "SIGILL",
    [5] = "SIGTRAP",
    [6] = "SIGABRT",
    [7] = "SIGBUS",
    [8] = "SIGFPE",
    [9] = "SIGKILL",
    [10] = "SIGUSR1",
    [11] = "SIGSEGV",
    [12] = "SIGUSR2",
    [13] = "SIGPIPE",
    [14] = "SIGALRM",
    [15] = "SIGTERM",
}

function Session:_on_stopped(body)
    self.state = "stopped"
    self.stop_gen = self.stop_gen + 1
    local gen = self.stop_gen
    local stop = {
        reason = body.reason,
        description = body.description,
        text = body.text,
        thread_id = body.threadId,
        all = body.allThreadsStopped,
        hit = body.hitBreakpointIds,
    }
    self.stop = stop
    async.run(function()
        local terr, tb = self:try("threads", nil, 10000)
        if gen ~= self.stop_gen then
            return
        end
        if not terr and tb then
            self.threads = tb.threads or {}
        end
        stop.thread_id = stop.thread_id or (self.threads[1] and self.threads[1].id)
        if stop.thread_id then
            local _, st = self:try(
                "stackTrace",
                { threadId = stop.thread_id, startFrame = 0, levels = self.max_frames },
                10000
            )
            if gen ~= self.stop_gen then
                return
            end
            self.frames = st and st.stackFrames or {}
            self.total_frames = st and st.totalFrames
        end
        -- select the innermost frame that has source code
        self.frame_index = 1
        for i, f in ipairs(self.frames) do
            if M.frame_path(f) then
                self.frame_index = i
                break
            end
        end
        if stop.reason == "exception" and self.caps.supportsExceptionInfoRequest and stop.thread_id then
            local _, info = self:try("exceptionInfo", { threadId = stop.thread_id }, 5000)
            if info then
                stop.exception = {
                    id = info.exceptionId,
                    description = info.description,
                    message = info.details and info.details.message,
                }
            end
        end
        if stop.reason == "signal" and not stop.description and self.adapter.id == "gdb" then
            -- gdb's DAP stop event carries no signal name; read it from $_siginfo
            local f = self.frames[1]
            local _, sig = self:try(
                "evaluate",
                { expression = "$_siginfo.si_signo", frameId = f and f.id, context = "watch" },
                3000
            )
            local n = sig and tonumber(sig.result)
            if n then
                stop.description = M.SIGNALS[n] or ("signal " .. n)
            end
        end
        if gen ~= self.stop_gen then
            return
        end
        stop.ready = true
        self:emit("stopped", stop)
        self:_poke()
    end)
end

function Session:_on_output(body)
    local cat = body.category or "console"
    if cat == "telemetry" then
        return
    end
    if
        cat == "stdout"
        and self.adapter.id == "gdb"
        and (not self.process or self.state == "stopped" or (self.bp_requests or 0) > 0)
    then
        -- gdb sends its own CLI messages as stdout. The program cannot write before it starts or
        -- while it is stopped, and breakpoint requests make gdb print "Breakpoint N at ...".
        cat = "console"
    end
    local text = body.output or ""
    for _, filter in ipairs(self.output_filters) do
        text = filter(self, text, body) or text
    end
    if text == "" then
        return
    end
    self:emit("output", { category = cat, text = text })
end

function Session:_on_transport_closed()
    self.closed = true
    local tail = self:stderr_tail()
    for seq, cb in pairs(self.pending) do
        self.pending[seq] = nil
        cb("debug adapter exited" .. tail)
    end
    self:_set_terminated()
end

function Session:_connect()
    local a = self.adapter
    local handlers = {
        on_message = function(msg)
            self:_on_message(msg)
        end,
        on_exit = function()
            self:_on_transport_closed()
        end,
        on_stderr = function(data)
            table.insert(self.stderr, data)
            if #self.stderr > 100 then
                table.remove(self.stderr, 1)
            end
        end,
    }
    if a.command then
        local t, err =
            rpc.spawn(vim.tbl_extend("force", handlers, { command = a.command, cwd = a.cwd, env = a.env }))
        if not t then
            async.fail("cannot start debug adapter %s: %s", a.command[1], err)
        end
        self.transport = t
    else
        local t, err
        for _ = 1, 20 do
            t, err = async.await(function(cb)
                rpc.connect(a.host or "127.0.0.1", a.port, handlers, cb)
            end)
            if t then
                break
            end
            async.sleep(250)
        end
        if not t then
            async.fail("cannot connect to debug adapter at %s:%s: %s", a.host, a.port, err)
        end
        self.transport = t
    end
end

--- Inside a task: initialize, launch/attach, send configuration (self.configure), configurationDone.
function Session:start()
    self.state = "starting"
    self:_connect()
    self.caps = self:req("initialize", {
        clientID = "dbg.nvim",
        clientName = "dbg.nvim",
        adapterID = self.adapter.id or self.lang or "dbg",
        locale = "en",
        pathFormat = "path",
        linesStartAt1 = true,
        columnsStartAt1 = true,
        supportsVariableType = true,
        supportsVariablePaging = false,
        supportsRunInTerminalRequest = true,
        supportsStartDebuggingRequest = true,
        supportsMemoryReferences = true,
        supportsInvalidatedEvent = true,
        supportsProgressReporting = false,
    }, 20000)
    -- some adapters answer launch only after configurationDone, so it is not awaited here
    local launch = { done = false }
    self:request(self.config.request or "launch", self.config, function(err)
        launch.done, launch.err = true, err
    end)
    local function ready()
        return self.initialized or launch.err ~= nil or self.closed
    end
    if not self:wait_until(ready, 30000) then
        async.fail("timed out waiting for the debug adapter to initialize" .. self:stderr_tail())
    end
    if launch.err then
        async.fail("%s failed: %s%s", self.config.request or "launch", launch.err, self:stderr_tail())
    end
    if self.closed then
        async.fail("debug adapter exited during startup" .. self:stderr_tail())
    end
    if self.configure then
        self.configure(self)
    end
    if self.caps.supportsConfigurationDoneRequest then
        local err = self:try("configurationDone", nil, 20000)
        if err then
            async.fail("configurationDone failed: %s%s", err, self:stderr_tail())
        end
    end
    self:wait_until(function()
        return launch.done or self.closed
    end, 30000)
    if launch.err then
        async.fail("%s failed: %s%s", self.config.request or "launch", launch.err, self:stderr_tail())
    end
    if self.state == "starting" then
        self.state = "running"
    end
end

function Session:thread_id()
    return (self.stop and self.stop.thread_id) or (self.threads[1] and self.threads[1].id)
end

function Session:frame()
    return self.frames[self.frame_index]
end

--- evaluate context for user expressions: debugpy's "repl" also runs statements; gdb and
--- lldb-dap read "repl" input as debugger commands, so they get "watch".
function Session:eval_context()
    return self.adapter.id == "debugpy" and "repl" or "watch"
end

--- Inside a task: continue/next/stepIn/stepOut/stepBack/reverseContinue.
function Session:resume(command, extra)
    local args = vim.tbl_extend("force", { threadId = self:thread_id() }, extra or {})
    self:_set_running()
    local err = self:try(command, args, 10000)
    if err then
        async.fail("%s: %s", command, err)
    end
end

--- Inside a task: end the debuggee and the adapter.
function Session:terminate()
    if self.closed then
        self:_set_terminated()
        return
    end
    if self.state ~= "terminated" and self.caps.supportsTerminateRequest and not self.terminate_sent then
        self.terminate_sent = true
        local err = self:try("terminate", nil, 3000)
        if
            not err
            and self:wait_until(function()
                return self.state == "terminated"
            end, 3000)
        then
            -- the terminated handler sends disconnect
            self:wait_until(function()
                return self.closed
            end, 2000)
            return
        end
    end
    if not self.disconnect_sent then
        self.disconnect_sent = true
        self:try("disconnect", { terminateDebuggee = true }, 3000)
    end
    self:close()
    self:_set_terminated()
end

function Session:close()
    if self.transport then
        self.transport:close()
    end
end

--- Best-effort shutdown without a task (VimLeavePre).
function Session:kill()
    if not self.closed and self.transport then
        self.disconnect_sent = true
        self:request("disconnect", { terminateDebuggee = true })
        self.transport:close()
    end
end

return M
