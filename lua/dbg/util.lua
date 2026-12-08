local M = {}

--- Absolute, symlink-resolved path; relative paths resolve against cwd.
function M.abspath(p, cwd)
    if not p or p == "" then
        return nil
    end
    p = vim.fs.normalize(p)
    if p:sub(1, 1) ~= "/" then
        p = vim.fs.joinpath(cwd or vim.uv.cwd(), p)
    end
    p = vim.fs.normalize(p)
    return vim.uv.fs_realpath(p) or p
end

--- Loaded or listed buffer whose file is path (compares resolved paths; bufnr() would glob-match).
function M.find_buf(path)
    if not path then
        return nil
    end
    for _, b in ipairs(vim.api.nvim_list_bufs()) do
        local name = vim.api.nvim_buf_get_name(b)
        if name ~= "" and (name == path or vim.uv.fs_realpath(name) == path) then
            return b
        end
    end
end

function M.buf_path(buf)
    local name = vim.api.nvim_buf_get_name(buf)
    if name == "" or vim.bo[buf].buftype ~= "" then
        return nil
    end
    return M.abspath(name)
end

--- Path relative to cwd when inside it, else ~-abbreviated.
function M.rel(path, cwd)
    if not path then
        return "?"
    end
    cwd = vim.uv.fs_realpath(cwd or vim.uv.cwd()) or cwd
    if cwd and path:sub(1, #cwd + 1) == cwd .. "/" then
        return path:sub(#cwd + 2)
    end
    local home = vim.env.HOME
    if home and path:sub(1, #home + 1) == home .. "/" then
        return "~/" .. path:sub(#home + 2)
    end
    return path
end

function M.trunc(s, n)
    s = tostring(s or ""):gsub("\n", "\\n")
    if vim.fn.strchars(s) > n then
        return vim.fn.strcharpart(s, 0, n - 1) .. "…"
    end
    return s
end

--- Lines from..to (1-based, inclusive) from the loaded buffer if any, else from disk.
function M.read_lines(path, from, to)
    from = math.max(1, from)
    local buf = M.find_buf(path)
    if buf and vim.api.nvim_buf_is_loaded(buf) then
        return vim.api.nvim_buf_get_lines(buf, from - 1, to, false)
    end
    local f = io.open(path, "r")
    if not f then
        return {}
    end
    local out, n = {}, 0
    for line in f:lines() do
        n = n + 1
        if n > to then
            break
        end
        if n >= from then
            out[#out + 1] = line
        end
    end
    f:close()
    return out
end

--- True for ELF or Mach-O files.
function M.is_binary(path)
    if not path then
        return false
    end
    local st = vim.uv.fs_stat(path)
    if not st or st.type ~= "file" then
        return false
    end
    local f = io.open(path, "rb")
    if not f then
        return false
    end
    local magic = f:read(4) or ""
    f:close()
    return magic == "\127ELF"
        or magic == "\207\250\237\254"
        or magic == "\206\250\237\254"
        or magic == "\254\237\250\207"
end

function M.slug(s)
    if vim.fs.slug then
        return vim.fs.slug(s)
    end
    local base = s:gsub("^" .. vim.pesc(vim.env.HOME or "") .. "/", "~-"):gsub("[^%w%-_.~]", "-")
    return base:sub(-60) .. "-" .. vim.fn.sha256(s):sub(1, 8)
end

function M.read_json(path)
    local f = io.open(path, "r")
    if not f then
        return nil
    end
    local s = f:read("*a")
    f:close()
    local ok, v = pcall(vim.json.decode, s, { luanil = { object = true, array = true } })
    return ok and v or nil
end

function M.write_json(path, value)
    vim.fn.mkdir(vim.fs.dirname(path), "p")
    local ok, s = pcall(vim.json.encode, value, { indent = "  ", sort_keys = true })
    if not ok then
        s = vim.json.encode(value)
    end
    local f = assert(io.open(path, "w"))
    f:write(s, "\n")
    f:close()
end

--- Last n lines of text.
function M.tail(text, n)
    local lines = vim.split(vim.trim(text or ""), "\n", { plain = true })
    if #lines > n then
        lines = vim.list_slice(lines, #lines - n + 1)
    end
    return table.concat(lines, "\n")
end

return M
