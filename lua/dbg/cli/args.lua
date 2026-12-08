-- Argument parsing shared by :Dbg and the dbg CLI, driven by each op's params.
local M = {}

--- Split a command line into words; '...' and "..." group, backslash escapes the next char.
function M.split(s)
    local out, cur, quote = {}, nil, nil
    local i, n = 1, #s
    while i <= n do
        local ch = s:sub(i, i)
        if quote then
            if ch == quote then
                quote = nil
            elseif ch == "\\" and quote == '"' and i < n then
                i = i + 1
                cur = cur .. s:sub(i, i)
            else
                cur = cur .. ch
            end
        elseif ch == "'" or ch == '"' then
            quote = ch
            cur = cur or ""
        elseif ch == "\\" and i < n then
            i = i + 1
            cur = (cur or "") .. s:sub(i, i)
        elseif ch:match("%s") then
            if cur then
                out[#out + 1] = cur
                cur = nil
            end
        else
            cur = (cur or "") .. ch
        end
        i = i + 1
    end
    if cur then
        out[#out + 1] = cur
    end
    return out
end

local function find_param(op, key)
    local norm = key:gsub("-", "_")
    for _, p in ipairs(op.params) do
        if p.name == norm or p.cli == key then
            return p
        end
    end
end

--- Parse argv words for op into an args table; returns nil, err on bad input.
function M.parse(op, argv)
    local a, positional, dashdash = {}, {}, nil
    local i = 1
    while i <= #argv do
        local w = argv[i]
        if w == "--" then
            dashdash = vim.list_slice(argv, i + 1)
            break
        elseif w:match("^%-%-.") then
            local key, val = w:match("^%-%-([^=]+)=(.*)$")
            key = key or w:sub(3)
            local negate = false
            local p = find_param(op, key)
            if not p and key:match("^no%-") then
                p, negate = find_param(op, key:sub(4)), true
            end
            if not p then
                return nil, ("unknown option --%s for %s"):format(key, op.name)
            end
            if p.type == "boolean" then
                a[p.name] = not negate and (val == nil or val == "true" or val == "1")
            else
                if val == nil then
                    i = i + 1
                    val = argv[i]
                    if val == nil then
                        return nil, ("--%s needs a value"):format(key)
                    end
                end
                if p.type == "string[]" then
                    a[p.name] = a[p.name] or {}
                    table.insert(a[p.name], val)
                else
                    a[p.name] = val
                end
            end
        else
            positional[#positional + 1] = w
        end
        i = i + 1
    end
    local pos = {}
    for _, p in ipairs(op.params) do
        if p.pos then
            pos[#pos + 1] = p
        end
    end
    table.sort(pos, function(x, y)
        return x.pos < y.pos
    end)
    local idx = 1
    for n, p in ipairs(pos) do
        if idx > #positional then
            break
        end
        if p.type == "string[]" then
            a[p.name] = vim.list_extend(a[p.name] or {}, vim.list_slice(positional, idx))
            idx = #positional + 1
        elseif p.join and n == #pos then
            a[p.name] = table.concat(vim.list_slice(positional, idx), " ")
            idx = #positional + 1
        else
            a[p.name] = positional[idx]
            idx = idx + 1
        end
    end
    if idx <= #positional then
        return nil, ("unexpected argument %q for %s"):format(positional[idx], op.name)
    end
    if dashdash then
        local target
        for _, p in ipairs(op.params) do
            if p.dashdash then
                target = p
            end
        end
        if not target then
            return nil, ("%s takes no arguments after --"):format(op.name)
        end
        a[target.name] = dashdash
    end
    return a
end

return M
