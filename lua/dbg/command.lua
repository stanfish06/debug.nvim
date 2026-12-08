-- :Dbg {command} [args] - same commands and arguments as the dbg CLI.
local M = {}

local function args()
    return require("dbg.cli.args")
end

function M.show(text)
    local lines = vim.split(text, "\n", { plain = true })
    if #lines == 1 and #text < vim.o.columns - 12 then
        vim.notify(text)
    else
        require("dbg.ui.float").show(lines)
    end
end

local UI = {
    console = function()
        require("dbg.ui.console").toggle()
    end,
    log = function()
        vim.cmd.split(require("dbg.log").file())
    end,
    help = function(words)
        M.show(require("dbg.ops").help(words[1]))
    end,
}

function M.run(o)
    require("dbg").ensure_setup()
    local words = args().split(o.args or "")
    local name = table.remove(words, 1) or "status"
    if UI[name] then
        return UI[name](words)
    end
    local ops = require("dbg.ops")
    local op, preset = ops.resolve(name)
    if not op then
        return vim.notify(("dbg: unknown command %q (:Dbg help)"):format(name), vim.log.levels.ERROR)
    end
    local a, err = args().parse(op, words)
    if not a then
        return vim.notify("dbg: " .. err, vim.log.levels.ERROR)
    end
    for k, v in pairs(preset or {}) do
        if a[k] == nil then
            a[k] = v
        end
    end
    -- the editor shows stops itself, so control commands return without a report
    if op.control and a.wait == nil then
        a.wait = false
    end
    local ctx = require("dbg.actions").ctx()
    if o.range and o.range > 0 then
        ctx.selection = table.concat(vim.api.nvim_buf_get_lines(0, o.line1 - 1, o.line2, false), "\n")
    end
    ops.invoke(op.name, a, ctx, function(e, res)
        if e then
            vim.notify("dbg: " .. e, vim.log.levels.ERROR)
        elseif res and res.text and res.text ~= "" and not op.control then
            M.show(res.text)
        end
    end)
end

function M.complete(arglead, cmdline)
    local ops = require("dbg.ops")
    local words = vim.split((cmdline:gsub("^%s*%S+%s*", "")), "%s+")
    if #words <= 1 then
        local names = vim.tbl_keys(UI)
        for _, op in ipairs(ops.list) do
            names[#names + 1] = op.name
        end
        vim.list_extend(names, vim.tbl_keys(ops.aliases))
        table.sort(names)
        return vim.tbl_filter(function(n)
            return vim.startswith(n, arglead)
        end, names)
    end
    local op = ops.resolve(words[1])
    if op and arglead:match("^%-") then
        local flags = {}
        for _, p in ipairs(op.params) do
            if not p.pos then
                flags[#flags + 1] = "--" .. (p.cli or p.name):gsub("_", "-")
            end
        end
        return vim.tbl_filter(function(n)
            return vim.startswith(n, arglead)
        end, flags)
    end
    if op and op.name == "install" then
        return require("dbg.config").languages
    end
    return vim.fn.getcompletion(arglead, "file")
end

return M
