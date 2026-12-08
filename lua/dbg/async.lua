-- Coroutine tasks over callback-style APIs.
-- async.run(fn, on_done) runs fn in a coroutine; inside it async.await(start) suspends until
-- start's callback fires. async.fail(msg) raises an error that on_done receives as a plain
-- message (no traceback), for errors meant for the user or the agent.
local M = {}

local steps = setmetatable({}, { __mode = "k" })

local Fail = {}
Fail.__tostring = function(e)
    return e.msg
end

function M.fail(msg, ...)
    if select("#", ...) > 0 then
        msg = msg:format(...)
    end
    error(setmetatable({ msg = msg }, Fail), 0)
end

function M.is_fail(e)
    return getmetatable(e) == Fail
end

function M.in_task()
    local co = coroutine.running()
    return co ~= nil and steps[co] ~= nil
end

---@param fn function
---@param on_done? fun(err: string?, result: any)
function M.run(fn, on_done, ...)
    local co = coroutine.create(fn)
    local function step(...)
        local ok, res = coroutine.resume(co, ...)
        if not ok then
            local msg
            if M.is_fail(res) then
                msg = res.msg
            else
                msg = tostring(res)
                require("dbg.log").error("%s", debug.traceback(co, msg))
            end
            if on_done then
                on_done(msg)
            end
        elseif coroutine.status(co) == "dead" and on_done then
            on_done(nil, res)
        end
    end
    steps[co] = step
    step(...)
    return co
end

--- Suspend the current task until start's callback fires; returns the callback's arguments.
---@param start fun(cb: fun(...))
function M.await(start)
    local co = coroutine.running()
    local step = co and steps[co]
    if not step then
        error("dbg.async.await() called outside a task", 2)
    end
    local fired, yielded, packed = false, false, nil
    start(function(...)
        if fired then
            return
        end
        fired = true
        if not yielded then
            packed = vim.F.pack_len(...)
            return
        end
        if vim.in_fast_event() then
            local args = vim.F.pack_len(...)
            vim.schedule(function()
                step(vim.F.unpack_len(args))
            end)
        else
            step(...)
        end
    end)
    if fired then
        return vim.F.unpack_len(packed)
    end
    yielded = true
    return coroutine.yield()
end

--- Like await, but returns false after ms; otherwise true followed by the callback's arguments.
function M.await_timeout(ms, start)
    return M.await(function(cb)
        local done = false
        local timer = assert(vim.uv.new_timer())
        timer:start(ms, 0, function()
            if done then
                return
            end
            done = true
            timer:close()
            vim.schedule(function()
                cb(false)
            end)
        end)
        start(function(...)
            if done then
                return
            end
            done = true
            timer:stop()
            timer:close()
            cb(true, ...)
        end)
    end)
end

function M.sleep(ms)
    M.await(function(cb)
        vim.defer_fn(cb, ms)
    end)
end

--- Run a shell command inside a task; returns the vim.system result.
function M.system(cmd, opts)
    return M.await(function(cb)
        local ok, err = pcall(vim.system, cmd, vim.tbl_extend("force", { text = true }, opts or {}), cb)
        if not ok then
            cb({ code = -1, stdout = "", stderr = tostring(err) })
        end
    end)
end

return M
