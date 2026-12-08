-- dbg://console: program output, agent actions and a REPL prompt (prompt buffer).
-- Typing an expression evaluates it in the selected frame; :cmd runs :Dbg cmd.
local M = {}

local buf
local queue = {}
local scheduled = false
local partial = ""

local function ensure()
    if buf and vim.api.nvim_buf_is_valid(buf) then
        return buf
    end
    buf = vim.api.nvim_create_buf(false, true)
    pcall(vim.api.nvim_buf_set_name, buf, "dbg://console")
    vim.bo[buf].buftype = "prompt"
    vim.bo[buf].bufhidden = "hide"
    vim.bo[buf].swapfile = false
    vim.bo[buf].filetype = "dbgconsole"
    pcall(function()
        vim.bo[buf].scrollback = 5000
    end)
    vim.fn.prompt_setprompt(buf, "dbg> ")
    vim.fn.prompt_setcallback(buf, M.submit)
    return buf
end

function M.buf()
    return ensure()
end

local function flush()
    scheduled = false
    if #queue == 0 then
        return
    end
    local b = ensure()
    local lines = queue
    queue = {}
    -- insert above the prompt line; prompt_appendbuf() on nightly joins the first item onto the
    -- previous append instead of starting a new line
    local n = vim.api.nvim_buf_line_count(b)
    vim.api.nvim_buf_set_lines(b, n - 1, n - 1, false, lines)
    local last = vim.api.nvim_buf_line_count(b)
    for _, win in ipairs(vim.fn.win_findbuf(b)) do
        if win ~= vim.api.nvim_get_current_win() then
            pcall(vim.api.nvim_win_set_cursor, win, { last, 0 })
        end
    end
end

local function push(lines)
    vim.list_extend(queue, lines)
    if not scheduled then
        scheduled = true
        vim.defer_fn(flush, 30)
    end
end

function M.output(e)
    local lines = vim.split(partial .. e.text, "\n", { plain = true })
    partial = table.remove(lines)
    if #lines > 0 then
        push(lines)
    end
end

--- Print a pending line that has no newline yet (a prompt before input, output before a stop).
function M.flush_partial()
    if partial ~= "" then
        push({ partial })
        partial = ""
    end
end

function M.action(by, text)
    push({ ("[%s] %s"):format(by, text) })
end

--- Result of an agent's eval/set, indented under the action line.
function M.result(text)
    local lines = {}
    for _, l in ipairs(vim.split(text, "\n", { plain = true })) do
        lines[#lines + 1] = "  " .. l
    end
    push(lines)
end

function M.system(text)
    push({ "-- " .. text })
end

function M.submit(text)
    text = vim.trim(text or "")
    if text == "" then
        return
    end
    if text:sub(1, 1) == ":" then
        vim.cmd("Dbg " .. text:sub(2))
        return
    end
    require("dbg.ops").invoke(
        "eval",
        { expr = text, depth = 1 },
        { by = "user", cwd = vim.uv.cwd() },
        function(err, res)
            push(vim.split(err and ("error: " .. err) or (res.text or ""), "\n", { plain = true }))
        end
    )
end

function M.toggle()
    local b = ensure()
    local wins = vim.fn.win_findbuf(b)
    if #wins > 0 then
        for _, w in ipairs(wins) do
            pcall(vim.api.nvim_win_close, w, false)
        end
        return
    end
    local win = vim.api.nvim_open_win(b, true, { split = "below", win = -1, height = 12 })
    vim.wo[win].number = false
    vim.wo[win].relativenumber = false
    vim.wo[win].signcolumn = "no"
    vim.wo[win].winfixheight = true
    vim.cmd("startinsert!")
end

return M
