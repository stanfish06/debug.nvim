local util = require("dbg.util")

local M = {
    name = "c",
    filetypes = { c = true, cpp = true },
    extensions = { c = true, h = true, cc = true, cpp = true, cxx = true, hpp = true },
}

--- Executable built from src: looks for <stem>, <stem>.out, a.out next to it and in build dirs.
function M.find_program(src, cwd)
    local stem = vim.fn.fnamemodify(src, ":t:r")
    local srcdir = vim.fs.dirname(src)
    local dirs = { srcdir, cwd, cwd .. "/build", cwd .. "/bin", cwd .. "/out", srcdir .. "/build" }
    for _, d in ipairs(dirs) do
        for _, name in ipairs({ stem, stem .. ".out", "a.out" }) do
            local p = vim.fs.joinpath(d, name)
            if util.is_binary(p) then
                return util.abspath(p)
            end
        end
    end
end

function M.launch(t, adapter)
    if adapter == "lldb-dap" then
        local env = {}
        for k, v in pairs(t.env or {}) do
            env[#env + 1] = k .. "=" .. v
        end
        return {
            request = "launch",
            name = t.label,
            program = t.program,
            args = t.args or {},
            cwd = t.cwd,
            env = env,
            stopOnEntry = t.stop_on_entry or false,
        }
    end
    return {
        request = "launch",
        name = t.label,
        program = t.program,
        args = t.args or {},
        cwd = t.cwd,
        env = t.env,
        stopAtBeginningOfMainSubprogram = t.stop_on_entry or false,
    }
end

function M.attach(t)
    return { request = "attach", name = t.label, pid = t.pid, program = t.program }
end

return M
