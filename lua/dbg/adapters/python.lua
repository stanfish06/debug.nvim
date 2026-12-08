local M = {
    name = "python",
    filetypes = { python = true },
    extensions = { py = true, pyw = true },
}

--- Interpreter that runs the user's program (debugpy itself may live elsewhere).
function M.interpreter(root)
    local cfg = require("dbg.config").python
    if cfg.interpreter then
        return type(cfg.interpreter) == "function" and cfg.interpreter(root) or cfg.interpreter
    end
    if vim.env.VIRTUAL_ENV then
        local p = vim.fs.joinpath(vim.env.VIRTUAL_ENV, "bin", "python")
        if vim.fn.executable(p) == 1 then
            return p
        end
    end
    local dir = root
    while dir do
        for _, v in ipairs({ ".venv", "venv", ".env" }) do
            local p = vim.fs.joinpath(dir, v, "bin", "python")
            if vim.fn.executable(p) == 1 then
                return p
            end
        end
        local parent = vim.fs.dirname(dir)
        if parent == dir or dir == vim.env.HOME then
            break
        end
        dir = parent
    end
    local py = vim.fn.exepath("python3")
    return py ~= "" and py or "python3"
end

function M.launch(t)
    local cfg = require("dbg.config").python
    return {
        type = "python",
        request = "launch",
        name = t.label,
        program = t.program,
        module = t.module,
        args = t.args or {},
        cwd = t.cwd,
        env = vim.tbl_extend(
            "force",
            { PYTHONUNBUFFERED = "1", PYDEVD_DISABLE_FILE_VALIDATION = "1" },
            cfg.env or {},
            t.env or {}
        ),
        python = { M.interpreter(t.root or t.cwd) },
        console = "internalConsole",
        justMyCode = cfg.just_my_code,
        stopOnEntry = t.stop_on_entry or false,
        showReturnValue = true,
    }
end

function M.attach(t)
    local cfg = require("dbg.config").python
    if t.port then
        return {
            type = "python",
            request = "attach",
            name = t.label,
            connect = { host = t.host or "127.0.0.1", port = t.port },
            justMyCode = cfg.just_my_code,
        }
    end
    return {
        type = "python",
        request = "attach",
        name = t.label,
        processId = t.pid,
        justMyCode = cfg.just_my_code,
    }
end

return M
