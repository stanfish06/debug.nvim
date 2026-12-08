-- dbg command-line client, run as: nvim --clean --headless -l lua/dbg/cli/main.lua ARGS
local root = vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(arg[0])))))
package.path = ("%s/lua/?.lua;%s/lua/?/init.lua;%s"):format(root, root, package.path)
_G.__dbg_client = true
-- this process is a client; do not show up as a server to other dbg clients
pcall(vim.fn.serverstop, vim.v.servername)

local function out(s)
    io.stdout:write(s, s:sub(-1) == "\n" and "" or "\n")
    io.stdout:flush()
end

local function die(msg, code)
    io.stderr:write("dbg: ", msg, "\n")
    io.stderr:flush()
    os.exit(code or 1)
end

local argv = {}
for i = 1, #arg do
    argv[i] = arg[i]
end

local flags = { root = root }
while argv[1] and argv[1]:match("^%-") do
    local f = table.remove(argv, 1)
    if f == "--server" then
        flags.server = table.remove(argv, 1)
    elseif f == "--json" then
        flags.json = true
    elseif f == "--by" then
        flags.by = table.remove(argv, 1)
    elseif f == "--timeout" then
        flags.timeout = tonumber(table.remove(argv, 1))
    elseif f == "-h" or f == "--help" then
        argv = { "help" }
        break
    else
        die("unknown flag " .. f)
    end
end

local ops = require("dbg.ops")
local cmd = table.remove(argv, 1)

if not cmd or cmd == "help" then
    out(ops.help(argv[1]))
    os.exit(0)
end

if cmd == "mcp" then
    require("dbg.cli.mcp").main(flags)
    os.exit(0)
end

local client = require("dbg.cli.client")

if cmd == "server" then
    local conn, err = client.connect(flags)
    if not conn then
        die(err)
    end
    local info = conn:info() or {}
    out(("%s  cwd=%s%s"):format(conn.addr, info.cwd or "?", info.headless and "  (headless)" or ""))
    os.exit(0)
end

local op, preset = ops.resolve(cmd)
if not op then
    die(("unknown command %q (dbg help)"):format(cmd))
end
local args, perr = require("dbg.cli.args").parse(op, argv)
if not args then
    die(perr .. "\nusage: " .. ops.usage(op))
end
for k, v in pairs(preset or {}) do
    if args[k] == nil then
        args[k] = v
    end
end

local conn, cerr = client.connect(flags)
if not conn then
    die(cerr)
end
local wait_s = (tonumber(args.timeout) or 30) + 30
if op.name == "install" then
    wait_s = 1800
end
local err, res = conn:call(op.name, args, {
    by = flags.by or vim.env.DBG_BY or "agent",
    cwd = vim.uv.cwd(),
}, (flags.timeout or wait_s) * 1000)
if err then
    die(err)
end
if flags.json then
    out(vim.json.encode(res or vim.empty_dict()))
else
    out(res and res.text or "")
end
os.exit(0)
