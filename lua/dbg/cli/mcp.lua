-- MCP server on stdio (newline-delimited JSON-RPC). Tools are the agent-visible ops; each
-- call is forwarded to the Neovim that owns the debug session.
local M = {}

local PROTOCOLS = { "2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05" }

M.instructions = [[
dbg drives a debugger inside the user's Neovim; the user sees your breakpoints, notes and the current line live.
Typical flow: break FILE:LINE with a note -> run TARGET -> read the snapshot -> step / continue / eval -> stop.
run, continue, step and until wait for the next stop and return a snapshot: location, source, stack, locals, watches and program output since the last report; when the program ends they return the exit code and output.
probe FILE:LINE EXPRS records values every time a line runs, without stopping; the tables appear in snapshots, exit reports and probes. Use it instead of stepping through loops.
#N after a value is a reference: vars N expands it.]]

local function send(msg)
    msg.jsonrpc = "2.0"
    io.stdout:write(vim.json.encode(msg), "\n")
    io.stdout:flush()
end

local function result(id, r)
    send({ id = id, result = r })
end

local function rpc_error(id, code, message)
    send({ id = id, error = { code = code, message = message } })
end

function M.main(flags)
    local ops = require("dbg.ops")
    local client = require("dbg.cli.client")
    local conn
    local by = flags.by or vim.env.DBG_BY or "agent"

    local function call_tool(name, args)
        if not conn or not conn:alive() then
            local err
            conn, err = client.connect(flags)
            if not conn then
                return err
            end
        end
        local timeout = ((type(args) == "table" and tonumber(args.timeout)) or 30) + 30
        if name == "install" then
            timeout = 1800
        end
        return conn:call(name, args, { by = by, cwd = vim.uv.cwd() }, timeout * 1000)
    end

    local handlers = {}

    function handlers.initialize(params)
        local want = params and params.protocolVersion
        local version = vim.tbl_contains(PROTOCOLS, want) and want or PROTOCOLS[1]
        if
            params
            and params.clientInfo
            and params.clientInfo.name
            and not flags.by
            and not vim.env.DBG_BY
        then
            -- label actions with the agent's name, e.g. claude-code
            by = tostring(params.clientInfo.name)
        end
        return {
            protocolVersion = version,
            capabilities = { tools = { listChanged = false } },
            serverInfo = { name = "dbg.nvim", version = require("dbg").version },
            instructions = M.instructions,
        }
    end

    function handlers.ping()
        return vim.empty_dict()
    end

    handlers["tools/list"] = function()
        return { tools = ops.mcp_tools() }
    end

    handlers["tools/call"] = function(params)
        local name = params and params.name
        local op = name and ops.resolve(name)
        if not op or op.agent == false then
            return {
                content = { { type = "text", text = "unknown tool " .. tostring(name) } },
                isError = true,
            }
        end
        local err, res = call_tool(op.name, params.arguments or vim.empty_dict())
        if err then
            return { content = { { type = "text", text = err } }, isError = true }
        end
        return {
            content = { { type = "text", text = (res and res.text ~= "" and res.text) or "ok" } },
            isError = false,
        }
    end

    handlers["resources/list"] = function()
        return { resources = {} }
    end
    handlers["prompts/list"] = function()
        return { prompts = {} }
    end

    local function handle(msg)
        if type(msg) ~= "table" or not msg.method then
            return
        end
        local h = handlers[msg.method]
        if msg.id == nil then
            return -- notification (initialized, cancelled, ...)
        end
        if not h then
            return rpc_error(msg.id, -32601, "method not found: " .. msg.method)
        end
        local ok, r = pcall(h, msg.params)
        if ok then
            result(msg.id, r)
        else
            rpc_error(msg.id, -32603, tostring(r))
        end
    end

    local queue, eof, buf = {}, false, ""
    local function feed(data)
        buf = buf .. data
        while true do
            local nl = buf:find("\n", 1, true)
            if not nl then
                break
            end
            local line = buf:sub(1, nl - 1)
            buf = buf:sub(nl + 1)
            if line:match("%S") then
                local ok, msg = pcall(vim.json.decode, line, { luanil = { object = true, array = true } })
                if not ok then
                    send({ id = vim.NIL, error = { code = -32700, message = "parse error" } })
                elseif msg.method == "ping" and msg.id ~= nil then
                    -- answer pings even while a tool call waits for a stop
                    send({ id = msg.id, result = vim.empty_dict() })
                else
                    queue[#queue + 1] = msg
                end
            end
        end
    end
    if vim.uv.guess_handle(0) == "file" then
        -- stdin redirected from a file: libuv cannot poll regular files
        for line in io.lines() do
            feed(line .. "\n")
        end
        eof = true
    else
        local stdin = assert(vim.uv.new_pipe(false))
        stdin:open(0)
        stdin:read_start(function(_, data)
            if data then
                feed(data)
            else
                eof = true
            end
        end)
    end
    while true do
        vim.wait(3600000, function()
            return #queue > 0 or eof
        end, 20)
        while #queue > 0 do
            handle(table.remove(queue, 1))
        end
        if eof and #queue == 0 then
            break
        end
    end
end

return M
