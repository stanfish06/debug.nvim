-- Find debug adapters, or install them through mise or nix.
-- Lookup order: config.adapters[name].command, PATH, then installs recorded in
-- stdpath("data")/dbg/installs.json by a previous :Dbg install.
local async = require("dbg.async")
local util = require("dbg.util")

local M = {}

M.specs = {
    debugpy = {
        lang = "python",
        exe = { "debugpy-adapter" },
        command = function(bin)
            return { bin }
        end,
        mise = { tool = "pipx:debugpy", bin = "debugpy-adapter" },
        nix = {
            expr = '(builtins.getFlake "nixpkgs").legacyPackages.${builtins.currentSystem}.python3.withPackages (ps: [ ps.debugpy ])',
            command = function(out)
                return { out .. "/bin/python3", "-m", "debugpy.adapter" }
            end,
        },
    },
    gdb = {
        lang = "c",
        exe = { "gdb" },
        -- the DAP interpreter exists since gdb 14
        min_major = 14,
        command = function(bin)
            return { bin, "-q", "--interpreter=dap" }
        end,
        nix = {
            installable = "nixpkgs#gdb",
            command = function(out)
                return { out .. "/bin/gdb", "-q", "--interpreter=dap" }
            end,
        },
    },
    ["lldb-dap"] = {
        lang = "c",
        exe = { "lldb-dap", "lldb-vscode" },
        command = function(bin)
            return { bin }
        end,
        nix = {
            installable = "nixpkgs#lldb",
            command = function(out)
                return { out .. "/bin/lldb-dap" }
            end,
        },
    },
}

local function data_dir()
    return vim.fs.joinpath(vim.fn.stdpath("data"), "dbg")
end

local function records_file()
    return vim.fs.joinpath(data_dir(), "installs.json")
end

local function records()
    return util.read_json(records_file()) or {}
end

-- A mise shim only works where the tool is active (mise use); resolve it to the real binary
-- or drop it, otherwise the adapter dies with "No version is set for shim".
local function real_bin(bin)
    if bin == "" or not bin:find("/shims/", 1, true) or vim.fn.executable("mise") ~= 1 then
        return bin
    end
    local ok, res = pcall(function()
        return vim.system({ "mise", "which", vim.fs.basename(bin) }, { text = true }):wait(5000)
    end)
    local real = ok and res.code == 0 and vim.trim(res.stdout or "") or ""
    return vim.fn.executable(real) == 1 and real or ""
end

local version_ok = {}
local function check_version(name, spec, bin)
    if not spec.min_major then
        return true
    end
    local key = name .. ":" .. bin
    if version_ok[key] == nil then
        local ok, res = pcall(function()
            return vim.system({ bin, "--version" }, { text = true }):wait(5000)
        end)
        local major = ok and res.stdout and tonumber(res.stdout:match("(%d+)%.%d+")) or 0
        version_ok[key] = major >= spec.min_major
    end
    return version_ok[key]
end

--- Resolve an adapter to {command, source} without installing; nil, reason when missing.
function M.resolve(name)
    local spec = M.specs[name]
    local override = require("dbg.config").adapters[name]
    if override and override.command then
        return { id = name, command = override.command, source = "config", env = override.env }
    end
    if not spec then
        return nil, ("unknown adapter %q"):format(name)
    end
    for _, exe in ipairs(spec.exe) do
        local bin = real_bin(vim.fn.exepath(exe))
        if bin ~= "" and check_version(name, spec, bin) then
            return { id = name, command = spec.command(bin), source = "PATH" }
        end
    end
    local rec = records()[name]
    if rec and rec.command and vim.fn.executable(rec.command[1]) == 1 then
        return { id = name, command = rec.command, source = rec.backend }
    end
    return nil, ("%s is not installed"):format(name)
end

local function backends_for(spec)
    local out = {}
    for _, b in ipairs(require("dbg.config").install.backends) do
        if spec[b] and vim.fn.executable(b) == 1 then
            out[#out + 1] = b
        end
    end
    return out
end

local function progress(state, msg, status)
    local ok, id = pcall(vim.api.nvim_echo, { { msg } }, true, {
        kind = "progress",
        id = state.id,
        title = "dbg",
        source = "dbg",
        status = status or "running",
    })
    if ok then
        state.id = id
    else
        vim.notify("dbg: " .. msg)
    end
    require("dbg.log").info("install: %s", msg)
end

local installers = {}

function installers.mise(_, spec)
    local tool = spec.mise.tool .. "@latest"
    local res = async.system({ "mise", "install", "--yes", tool })
    if res.code ~= 0 then
        return nil, util.tail((res.stderr or "") .. (res.stdout or ""), 15)
    end
    res = async.system({ "mise", "where", tool })
    local dir = vim.trim(res.stdout or "")
    local bin = vim.fs.joinpath(dir, "bin", spec.mise.bin)
    if res.code ~= 0 or vim.fn.executable(bin) ~= 1 then
        return nil, ("mise installed %s but %s is missing"):format(tool, bin)
    end
    return spec.command(bin)
end

function installers.nix(name, spec)
    local out = vim.fs.joinpath(data_dir(), "nix", name)
    vim.fn.mkdir(vim.fs.dirname(out), "p")
    local cmd = { "nix", "--extra-experimental-features", "nix-command flakes", "build", "--out-link", out }
    if spec.nix.expr then
        vim.list_extend(cmd, { "--impure", "--expr", spec.nix.expr })
    else
        cmd[#cmd + 1] = spec.nix.installable
    end
    local res = async.system(cmd)
    if res.code ~= 0 then
        return nil, util.tail((res.stderr or "") .. (res.stdout or ""), 15)
    end
    local command = spec.nix.command(vim.uv.fs_realpath(out) or out)
    if vim.fn.executable(command[1]) ~= 1 then
        return nil, ("nix built %s but %s is missing"):format(out, command[1])
    end
    return command
end

--- Inside a task: install name with the first backend that works; returns the resolved adapter.
function M.install(name, backend)
    local spec = M.specs[name]
    if not spec then
        async.fail("unknown adapter %q", name)
    end
    local list = backend and { backend } or backends_for(spec)
    if #list == 0 then
        async.fail(
            "cannot install %s: none of the configured backends (%s) is available for it",
            name,
            table.concat(require("dbg.config").install.backends, ", ")
        )
    end
    local state = {}
    local errors = {}
    for _, b in ipairs(list) do
        progress(state, ("installing %s with %s"):format(name, b))
        local command, err = installers[b](name, spec)
        if command then
            local recs = records()
            recs[name] = { backend = b, command = command, time = os.time() }
            util.write_json(records_file(), recs)
            progress(state, ("installed %s with %s"):format(name, b), "success")
            return { id = name, command = command, source = b }
        end
        errors[#errors + 1] = b .. ": " .. tostring(err)
    end
    progress(state, ("could not install %s"):format(name), "failed")
    async.fail("could not install %s\n%s", name, table.concat(errors, "\n"))
end

--- Inside a task: resolve, installing on demand when config.auto_install is set.
function M.ensure(name)
    local found, why = M.resolve(name)
    if found then
        return found
    end
    if not require("dbg.config").auto_install then
        async.fail("%s; run :Dbg install %s", why, M.specs[name] and M.specs[name].lang or name)
    end
    return M.install(name)
end

function M.adapter_for(lang)
    local cfg = require("dbg.config")[lang]
    return type(cfg) == "table" and cfg.adapter or nil
end

--- Status lines for every enabled language.
function M.status()
    local cfg = require("dbg.config")
    local lines = {}
    for _, lang in ipairs(cfg.languages) do
        local name = M.adapter_for(lang)
        local found, why = M.resolve(name or "")
        if found then
            lines[#lines + 1] = ("%s: %s via %s (%s)"):format(
                lang,
                name,
                found.source,
                table.concat(found.command, " ")
            )
        else
            lines[#lines + 1] = ("%s: %s missing - %s"):format(lang, tostring(name), why)
        end
    end
    local b = {}
    for _, name in ipairs(cfg.install.backends) do
        b[#b + 1] = name .. (vim.fn.executable(name) == 1 and "" or " (not found)")
    end
    lines[#lines + 1] = "install backends: " .. table.concat(b, ", ")
    return lines
end

return M
