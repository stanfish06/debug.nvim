-- runInTerminal reverse request: start the program in a hidden terminal buffer.
local async = require("dbg.async")

local M = {}

function M.run(s, args)
    local buf = vim.api.nvim_create_buf(false, true)
    local job
    vim.api.nvim_buf_call(buf, function()
        job = vim.fn.jobstart(args.args, { term = true, cwd = args.cwd, env = args.env })
    end)
    if not job or job <= 0 then
        async.fail("could not start %s in a terminal", tostring(args.args and args.args[1]))
    end
    s.terminal_buf = buf
    return { processId = vim.fn.jobpid(job) }
end

return M
