-- Append-only log at stdpath("log")/dbg.log. DAP traffic is traced when $DBG_TRACE is set.
local M = {}

local path

function M.file()
    path = path or vim.fs.joinpath(vim.fn.stdpath("log"), "dbg.log")
    return path
end

local function write(level, fmt, ...)
    local ok, msg = pcall(string.format, fmt, ...)
    local f = io.open(M.file(), "a")
    if f then
        f:write(tostring(os.date("%Y-%m-%d %H:%M:%S ")), level, " ", ok and msg or fmt, "\n")
        f:close()
    end
end

M.tracing = vim.env.DBG_TRACE ~= nil and vim.env.DBG_TRACE ~= ""

function M.trace(...)
    if M.tracing then
        write("TRACE", ...)
    end
end

function M.info(...)
    write("INFO", ...)
end

function M.error(...)
    write("ERROR", ...)
end

return M
