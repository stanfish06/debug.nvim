local async = require("dbg.async")
local util = require("dbg.util")

local M = {}

--- Inside a task: run a build command; on failure fill the quickfix list and raise.
function M.run(cmd, cwd)
    local res = async.system({ "sh", "-c", cmd }, { cwd = cwd })
    if res.code ~= 0 then
        local out = (res.stdout or "") .. (res.stderr or "")
        vim.fn.setqflist({}, " ", {
            title = "dbg build: " .. cmd,
            lines = vim.split(out, "\n", { plain = true }),
            efm = vim.o.errorformat,
        })
        async.fail(
            "build failed (%s, exit %d); errors are in the quickfix list:\n%s",
            cmd,
            res.code,
            util.tail(out, 30)
        )
    end
end

return M
