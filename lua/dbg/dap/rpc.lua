-- DAP wire format: "Content-Length: N\r\n\r\n<json>" over a spawned adapter's stdio or TCP.
local log = require("dbg.log")

local M = {}

local Transport = {}
Transport.__index = Transport

local function new(handlers)
    return setmetatable({ buf = "", closed = false, handlers = handlers }, Transport)
end

-- Runs in a luv callback: parse complete messages and hand them to the main loop in order.
function Transport:_feed(chunk)
    self.buf = self.buf .. chunk
    while true do
        local hend = self.buf:find("\r\n\r\n", 1, true)
        if not hend then
            return
        end
        local len = tonumber(self.buf:sub(1, hend - 1):match("[Cc]ontent%-[Ll]ength:%s*(%d+)"))
        if not len then
            -- skip a malformed header block
            self.buf = self.buf:sub(hend + 4)
        else
            if #self.buf < hend + 3 + len then
                return
            end
            local body = self.buf:sub(hend + 4, hend + 3 + len)
            self.buf = self.buf:sub(hend + 4 + len)
            local ok, msg = pcall(vim.json.decode, body, { luanil = { object = true, array = true } })
            if ok and type(msg) == "table" then
                vim.schedule(function()
                    log.trace("<- %s", body)
                    self.handlers.on_message(msg)
                end)
            else
                vim.schedule(function()
                    log.error("bad DAP message: %s", body:sub(1, 200))
                end)
            end
        end
    end
end

function Transport:send(msg)
    if self.closed then
        return false
    end
    -- DAP wants objects; an empty Lua table would encode as []
    if msg.arguments ~= nil and next(msg.arguments) == nil then
        msg.arguments = vim.empty_dict()
    end
    if msg.body ~= nil and next(msg.body) == nil then
        msg.body = vim.empty_dict()
    end
    local body = vim.json.encode(msg)
    log.trace("-> %s", body)
    self._write(("Content-Length: %d\r\n\r\n%s"):format(#body, body))
    return true
end

function Transport:_closed(code, signal)
    if self.closed then
        return
    end
    self.closed = true
    vim.schedule(function()
        if self.handlers.on_exit then
            self.handlers.on_exit(code, signal)
        end
    end)
end

--- Spawn an adapter speaking DAP on stdio.
---@param opts {command: string[], cwd?: string, env?: table, on_message: fun(msg), on_exit?: fun(code, signal), on_stderr?: fun(data)}
function M.spawn(opts)
    local t = new(opts)
    local ok, proc = pcall(vim.system, opts.command, {
        stdin = true,
        cwd = opts.cwd,
        env = opts.env,
        text = false,
        stdout = function(_, data)
            if data then
                t:_feed(data)
            end
        end,
        stderr = function(_, data)
            if data and opts.on_stderr then
                vim.schedule(function()
                    opts.on_stderr(data)
                end)
            end
        end,
    }, function(obj)
        t:_closed(obj.code, obj.signal)
    end)
    if not ok then
        return nil, tostring(proc)
    end
    t.proc = proc
    t.pid = proc.pid
    t._write = function(data)
        pcall(proc.write, proc, data)
    end
    t.close = function(self)
        if self.closed then
            return
        end
        pcall(proc.write, proc, nil)
        -- give the adapter a moment to exit on its own after stdin closes
        vim.defer_fn(function()
            if not self.closed then
                pcall(proc.kill, proc, "sigterm")
            end
        end, 500)
    end
    return t
end

--- Connect to an adapter listening on host:port; cb(transport) or cb(nil, err).
function M.connect(host, port, opts, cb)
    local addr = host
    if not host:match("^[%d.]+$") and not host:find(":") then
        ---@diagnostic disable-next-line: missing-fields
        local info = vim.uv.getaddrinfo(host, nil, { family = "inet", socktype = "stream" })
        addr = info and info[1] and info[1].addr or "127.0.0.1"
    end
    local t = new(opts)
    local tcp = assert(vim.uv.new_tcp())
    t._write = function(data)
        tcp:write(data)
    end
    t.close = function(self)
        if not tcp:is_closing() then
            tcp:close()
        end
        self:_closed(0)
    end
    tcp:connect(addr, port, function(err)
        if err then
            tcp:close()
            vim.schedule(function()
                cb(nil, err)
            end)
            return
        end
        tcp:read_start(function(rerr, data)
            if data then
                t:_feed(data)
            else
                if not tcp:is_closing() then
                    tcp:close()
                end
                t:_closed(rerr and 1 or 0)
            end
        end)
        vim.schedule(function()
            cb(t)
        end)
    end)
end

return M
