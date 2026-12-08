-- Turn run/attach arguments into a launch spec for core.launch.
local async = require("dbg.async")
local util = require("dbg.util")

local M = {}

M.langs = {
    python = require("dbg.adapters.python"),
    c = require("dbg.adapters.c"),
}

local function enabled(lang)
    return vim.tbl_contains(require("dbg.config").languages, lang)
end

local function ctx_file(ctx)
    if ctx.buf and vim.api.nvim_buf_is_valid(ctx.buf) then
        return util.buf_path(ctx.buf)
    end
end

function M.lang_of_path(path)
    if not path then
        return nil
    end
    local ext = path:match("%.([%w_]+)$")
    for name, L in pairs(M.langs) do
        if ext and L.extensions[ext] then
            return name
        end
    end
    if util.is_binary(path) then
        return "c"
    end
end

function M.detect(a, ctx, target)
    if a.lang then
        return a.lang
    end
    if a.module then
        return "python"
    end
    local lang = M.lang_of_path(target)
    if lang then
        return lang
    end
    if ctx.buf and vim.api.nvim_buf_is_valid(ctx.buf) then
        local ft = vim.bo[ctx.buf].filetype
        for name, L in pairs(M.langs) do
            if L.filetypes[ft] then
                return name
            end
        end
    end
end

local function check_lang(lang)
    if not lang then
        async.fail("cannot tell the language; pass --lang python or --lang c")
    end
    if not M.langs[lang] then
        async.fail("unsupported language %q", lang)
    end
    if not enabled(lang) then
        async.fail("%s is not in setup({ languages = ... })", lang)
    end
end

---@class dbg.LaunchSpec
---@field lang string
---@field adapter_name string
---@field config table DAP launch/attach arguments
---@field label string
---@field cwd string
---@field build? string
---@field kind "launch"|"attach"

--- Inside a task (may run a build command).
---@return dbg.LaunchSpec
function M.spec(a, ctx)
    local cwd = a.cwd and util.abspath(a.cwd, ctx.cwd) or ctx.cwd or vim.uv.cwd()
    local target = a.target and util.abspath(a.target, ctx.cwd) or (not a.module and ctx_file(ctx)) or nil
    local lang = M.detect(a, ctx, target)
    check_lang(lang)
    local cfg = require("dbg.config")[lang]
    local adapter = cfg.adapter
    local t = { args = a.args, cwd = cwd, stop_on_entry = a.stop_on_entry, root = ctx.cwd or cwd }
    local build = a.build or cfg.build
    if build then
        require("dbg.build").run(build, cwd)
    end
    if lang == "python" then
        if a.module then
            t.module = a.module
            t.label = "python -m " .. a.module
        else
            if not target then
                async.fail("nothing to run: pass a .py file or --module")
            end
            ---@cast target string
            if not vim.uv.fs_stat(target) then
                async.fail("no such file: %s", a.target or target)
            end
            t.program = target
            t.label = vim.fs.basename(target)
        end
    else
        if not target then
            async.fail("nothing to run: pass the program, e.g. run ./build/app")
        end
        local program = target
        if not util.is_binary(target) then
            program = M.langs.c.find_program(target, cwd)
            if not program then
                async.fail(
                    "no executable found for %s; build it with -g and pass its path, e.g. run ./build/app (or --build 'make')",
                    util.rel(target, ctx.cwd)
                )
            end
        end
        t.program = program
        t.label = vim.fs.basename(program)
    end
    return {
        lang = lang,
        adapter_name = adapter,
        config = M.langs[lang].launch(t, adapter),
        label = t.label,
        cwd = cwd,
        build = build, -- rerun (run without a target) rebuilds with the same command
        kind = "launch",
    }
end

function M.attach_spec(a, ctx)
    local lang = a.lang
        or (a.port and "python")
        or (a.program and M.lang_of_path(util.abspath(a.program, ctx.cwd)))
    check_lang(lang)
    if not a.pid and not a.port then
        async.fail("attach needs --pid or --port")
    end
    local cfg = require("dbg.config")[lang]
    local t = {
        pid = a.pid,
        port = a.port,
        host = a.host,
        program = a.program and util.abspath(a.program, ctx.cwd),
        label = a.pid and ("pid " .. a.pid) or (("%s:%d"):format(a.host or "127.0.0.1", a.port)),
    }
    return {
        lang = lang,
        adapter_name = cfg.adapter,
        config = M.langs[lang].attach(t),
        label = t.label,
        cwd = ctx.cwd,
        kind = "attach",
    }
end

return M
