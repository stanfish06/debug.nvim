-- Editor actions behind the default keymaps.
local M = {}

local function ops()
    return require("dbg.ops")
end

--- Call context from the current window: cursor position, word under cursor.
function M.ctx(extra)
    local cur = vim.api.nvim_win_get_cursor(0)
    return vim.tbl_extend("force", {
        by = "user",
        cwd = vim.uv.cwd(),
        buf = vim.api.nvim_get_current_buf(),
        line = cur[1],
        cword = vim.fn.expand("<cword>"),
    }, extra or {})
end

local function call(name, args, ctx, on_result)
    require("dbg").ensure_setup()
    ops().invoke(name, args or {}, ctx or M.ctx(), function(err, res)
        if err then
            vim.notify("dbg: " .. err, vim.log.levels.ERROR)
        elseif on_result then
            on_result(res)
        end
    end)
end

M.actions = {}

function M.actions.continue()
    local s = require("dbg.core").active()
    if not s then
        return call("run", { wait = false })
    end
    if s.state == "stopped" then
        return call("continue", { wait = false })
    end
    vim.notify("dbg: the program is " .. s.state)
end

function M.actions.next()
    call("step", { kind = "over", wait = false })
end

function M.actions.step()
    call("step", { kind = "in", wait = false })
end

function M.actions.out()
    call("step", { kind = "out", wait = false })
end

function M.actions.stop()
    call("stop")
end

function M.actions.toggle()
    call("toggle")
end

function M.actions.run_to_cursor()
    call("until", { wait = false })
end

function M.actions.condition()
    local c = M.ctx()
    vim.ui.input({ prompt = "Breakpoint condition: " }, function(input)
        if input and input ~= "" then
            call("break", { condition = input }, c)
        end
    end)
end

function M.actions.probe()
    local c = M.ctx()
    local path = require("dbg.util").buf_path(c.buf)
    if not path then
        return vim.notify("dbg: not a file buffer", vim.log.levels.WARN)
    end
    vim.ui.input({ prompt = "Record expressions: " }, function(input)
        if input and input ~= "" then
            call(
                "probe",
                { location = path .. ":" .. c.line, exprs = require("dbg.cli.args").split(input) },
                c
            )
        end
    end)
end

function M.actions.eval()
    local c = M.ctx()
    local mode = vim.fn.mode()
    if mode == "v" or mode == "V" or mode == "\22" then
        c.selection =
            table.concat(vim.fn.getregion(vim.fn.getpos("v"), vim.fn.getpos("."), { type = mode }), "\n")
        vim.api.nvim_feedkeys(vim.keycode("<Esc>"), "n", false)
    end
    call("eval", { depth = 1 }, c, function(res)
        require("dbg.ui.float").show(vim.split(res.text, "\n", { plain = true }))
    end)
end

M.actions.hover = M.actions.eval

function M.actions.console()
    require("dbg.ui.console").toggle()
end

local mapped = {}

function M.setup_keys()
    for lhs, modes in pairs(mapped) do
        for _, m in ipairs(modes) do
            pcall(vim.keymap.del, m, lhs)
        end
    end
    mapped = {}
    local keys = require("dbg.config").keys
    if not keys then
        return
    end
    for lhs, action in pairs(keys) do
        local fn = action and M.actions[action]
        if fn then
            local modes = action == "eval" and { "n", "x" } or { "n" }
            local free = vim.tbl_filter(function(m)
                return vim.fn.maparg(lhs, m) == ""
            end, modes)
            if #free > 0 then
                vim.keymap.set(free, lhs, fn, { desc = "dbg: " .. action })
                mapped[lhs] = free
            end
        end
    end
end

return M
