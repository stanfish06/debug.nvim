-- Test runner: nvim --clean --headless -l tests/run.lua [FILTER...]
-- Runs tests/spec/*.lua; a spec returns {name = string, requires? = string[], setup?, teardown?, tests = {{name, fn}}}.
-- FILTER words match spec or test names; specs whose required executables are missing are skipped.
local root = vim.fs.dirname(vim.fs.dirname(vim.fs.normalize(debug.getinfo(1, "S").source:sub(2))))
vim.opt.rtp:prepend(root)
package.path = root .. "/tests/?.lua;" .. package.path

local H = require("helpers")
local filters = _G.arg or {}

local function wanted(spec, test)
    if #filters == 0 then
        return true
    end
    for _, f in ipairs(filters) do
        if spec.name:find(f, 1, true) or (test and test.name:find(f, 1, true)) then
            return true
        end
    end
    return false
end

local files = vim.fn.glob(root .. "/tests/spec/*.lua", false, true)
table.sort(files)
local passed, failed, skipped = 0, {}, 0
local t0 = vim.uv.hrtime()

for _, file in ipairs(files) do
    local spec = dofile(file)
    local tests = vim.tbl_filter(function(t)
        return wanted(spec, t)
    end, spec.tests)
    local missing = vim.tbl_filter(function(bin)
        return not H.which(bin)
    end, spec.requires or {})
    if #tests == 0 then
        -- filtered out
    elseif #missing > 0 then
        skipped = skipped + #tests
        print(("SKIP %s (missing %s)"):format(spec.name, table.concat(missing, ", ")))
    else
        local ctx = {}
        local ok, err = true, nil
        if spec.setup then
            ok, err = pcall(spec.setup, ctx)
        end
        if not ok then
            for _, t in ipairs(tests) do
                failed[#failed + 1] = spec.name .. " / " .. t.name
            end
            print(("FAIL %s setup: %s"):format(spec.name, err))
        else
            for _, t in ipairs(tests) do
                local s = vim.uv.hrtime()
                local tok, terr = xpcall(t.fn, debug.traceback, ctx)
                local ms = (vim.uv.hrtime() - s) / 1e6
                if tok then
                    passed = passed + 1
                    print(("ok   %s / %s (%.0f ms)"):format(spec.name, t.name, ms))
                else
                    failed[#failed + 1] = spec.name .. " / " .. t.name
                    print(("FAIL %s / %s\n%s"):format(spec.name, t.name, terr))
                end
            end
        end
        if spec.teardown then
            pcall(spec.teardown, ctx)
        end
    end
end

vim.fn.delete(H.tmp, "rf")
print(
    ("\n%d passed, %d failed, %d skipped in %.1fs"):format(
        passed,
        #failed,
        skipped,
        (vim.uv.hrtime() - t0) / 1e9
    )
)
for _, f in ipairs(failed) do
    print("  failed: " .. f)
end
os.exit(#failed == 0 and 0 or 1)
