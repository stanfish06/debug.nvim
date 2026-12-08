if vim.g.loaded_dbg then
    return
end
vim.g.loaded_dbg = true

vim.api.nvim_create_user_command("Dbg", function(o)
    require("dbg.command").run(o)
end, {
    nargs = "*",
    range = true,
    desc = "dbg.nvim debugger",
    complete = function(arglead, cmdline)
        return require("dbg.command").complete(arglead, cmdline)
    end,
})
