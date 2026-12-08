local M = {}

M.defaults = {
    -- languages to enable; each maps to a debug adapter below
    languages = { "python", "c" },
    -- install a missing adapter on first use (through mise or nix, see install.backends)
    auto_install = true,
    install = { backends = { "mise", "nix" } },
    python = {
        adapter = "debugpy",
        -- interpreter that runs your program; nil = $VIRTUAL_ENV, .venv/venv near the project, python3
        interpreter = nil,
        just_my_code = true,
        env = {},
        -- exception filters; nil = adapter defaults (uncaught)
        exceptions = nil,
    },
    c = {
        adapter = vim.fn.has("mac") == 1 and "lldb-dap" or "gdb",
        -- shell command run before each launch, e.g. "make"; failures go to the quickfix list
        build = nil,
        exceptions = nil,
    },
    -- per-adapter command overrides: adapters = { gdb = { command = { "gdb", "-q", "--interpreter=dap" } } }
    adapters = {},
    ui = {
        -- move the editor to each stop (does not steal focus from the window you are in)
        follow = true,
        inline_values = true,
        -- show breakpoint notes as virtual text
        notes = true,
    },
    icons = {
        breakpoint = "●",
        agent = "◆",
        condition = "◐",
        log = "◇",
        probe = "◎",
        rejected = "○",
        pc = "▶",
    },
    agent = {
        -- "full": agents may launch, step and evaluate; "propose": breakpoints, probes and reads only
        allow = "full",
        -- vim.notify when an agent starts or stops a session
        notify = true,
    },
    -- lhs -> action; set to false to skip all, or map a key to false. Keys already mapped are left alone.
    keys = {
        ["<F5>"] = "continue",
        ["<S-F5>"] = "stop",
        ["<F9>"] = "toggle",
        ["<F10>"] = "next",
        ["<F11>"] = "step",
        ["<S-F11>"] = "out",
        ["<leader>db"] = "toggle",
        ["<leader>dB"] = "condition",
        ["<leader>dc"] = "continue",
        ["<leader>dn"] = "next",
        ["<leader>di"] = "step",
        ["<leader>do"] = "out",
        ["<leader>dC"] = "run_to_cursor",
        ["<leader>dx"] = "stop",
        ["<leader>de"] = "eval",
        ["<leader>dk"] = "hover",
        ["<leader>dl"] = "console",
        ["<leader>dp"] = "probe",
    },
    -- what a stop snapshot (returned to agents after run/continue/step) includes
    snapshot = {
        context = 3,
        frames = 8,
        max_vars = 25,
        max_value = 120,
        output_lines = 20,
    },
    -- seconds run/continue/step wait for the next stop
    timeout = 30,
    -- save breakpoints per working directory under stdpath("state")/dbg
    persist = true,
    -- a headless server started by the CLI quits after this many idle seconds (0 = never)
    headless = { idle_exit = 1800 },
}

local values = vim.deepcopy(M.defaults)
M.did_setup = false

-- Lists replace, dicts merge (vim.tbl_deep_extend would merge lists index by index).
local function merge(base, over)
    if type(base) ~= "table" or type(over) ~= "table" or vim.islist(over) or vim.islist(base) then
        return over
    end
    local out = vim.deepcopy(base)
    for k, v in pairs(over) do
        out[k] = merge(base[k], v)
    end
    return out
end

function M.set(opts)
    vim.validate("opts", opts, "table", true)
    values = merge(vim.deepcopy(M.defaults), opts or {})
    M.did_setup = true
    return values
end

function M.get()
    return values
end

return setmetatable(M, {
    __index = function(_, k)
        return values[k]
    end,
})
