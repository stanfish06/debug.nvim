local M = {}

function M.check()
    local h = vim.health
    h.start("dbg.nvim")
    if vim.fn.has("nvim-0.12") == 1 then
        h.ok("Neovim " .. tostring(vim.version()))
    else
        h.error("Neovim 0.12 or newer is required")
    end
    local config = require("dbg.config")
    local install = require("dbg.install")
    for _, lang in ipairs(config.languages) do
        local name = install.adapter_for(lang)
        local found, why = install.resolve(name or "")
        if found then
            h.ok(("%s: %s via %s (%s)"):format(lang, name, found.source, table.concat(found.command, " ")))
        else
            h.warn(("%s: %s"):format(lang, why), { ":Dbg install " .. lang })
        end
    end
    for _, b in ipairs(config.install.backends) do
        if vim.fn.executable(b) == 1 then
            h.ok("install backend available: " .. b)
        else
            h.info("install backend not found: " .. b)
        end
    end
    h.start("dbg.nvim agent access")
    h.info("server address: " .. (vim.v.servername ~= "" and vim.v.servername or "none"))
    local root = vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(debug.getinfo(1, "S").source:sub(2))))
    local bin = vim.fs.joinpath(root, "bin", "dbg")
    if vim.fn.executable("dbg") == 1 then
        h.ok("dbg CLI on PATH: " .. vim.fn.exepath("dbg"))
    else
        h.info("dbg CLI is not on PATH; link it: ln -s " .. bin .. " ~/.local/bin/dbg")
    end
    h.info("MCP: claude mcp add dbg -- " .. bin .. " mcp")
end

return M
