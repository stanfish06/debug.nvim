local M = {}

function M.show(lines)
    return vim.lsp.util.open_floating_preview(lines, "", {
        focus_id = "dbg",
        max_width = math.min(120, vim.o.columns - 4),
        max_height = math.min(30, vim.o.lines - 4),
    })
end

return M
