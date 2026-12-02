-- Small cross-platform path helpers shared by the bundled runtime plugins.
-- Paths are handled internally with `/` separators (Windows APIs accept them);
-- `M.native()` converts back to `\` where a Windows program or loader needs it.

local M = {}

local is_win = nil

function M.is_windows()
    if is_win == nil then
        local ok, p = pcall(function()
            return geul.platform().os
        end)
        if ok and p then
            is_win = (p == "windows")
        else
            is_win = package.config:sub(1, 1) == "\\"
        end
    end
    return is_win
end

--- Overrides platform detection (tests exercise Windows rules on any OS).
function M.set_windows(flag)
    is_win = flag
end

--- `C:\Users\me\` -> `C:/Users/me`; keeps `/`, `C:/`, and `//server/share` roots.
function M.normalize(p)
    if not p or p == "" then
        return p
    end
    p = p:gsub("\\", "/")
    local unc = p:match("^//[^/]") ~= nil
    p = p:gsub("/+", "/")
    if unc then
        p = "/" .. p
    end
    if #p > 1 and p:sub(-1) == "/" and not p:match("^%a:/$") then
        p = p:sub(1, -2)
    end
    if p:match("^%a:$") then
        p = p .. "/"
    end
    return p
end

function M.is_absolute(p)
    if not p or p == "" then
        return false
    end
    return p:match("^[/\\]") ~= nil or p:match("^%a:[/\\]") ~= nil
end

--- `true` for `/`, `C:/` (and `C:`), or a bare `//server/share` UNC root.
function M.is_root(p)
    p = M.normalize(p or "")
    return p == "/" or p:match("^%a:/$") ~= nil or p:match("^//[^/]+/[^/]+$") ~= nil
end

function M.join(...)
    local out = nil
    for _, part in ipairs({ ... }) do
        if part and part ~= "" then
            if not out or M.is_absolute(part) then
                out = part
            elseif out:sub(-1) == "/" or out:sub(-1) == "\\" then
                out = out .. part
            else
                out = out .. "/" .. part
            end
        end
    end
    return M.normalize(out or "")
end

function M.basename(p)
    p = M.normalize(p or "")
    return p:match("([^/]+)$") or p
end

--- Parent directory; roots are their own parent, relative single names give `.`.
function M.dirname(p)
    p = M.normalize(p or "")
    if p == "" or M.is_root(p) then
        return p
    end
    local d = p:match("^(.*)/[^/]+$")
    if d == nil then
        return "."
    end
    if d == "" then
        return "/"
    end
    if d:match("^%a:$") then
        return d .. "/"
    end
    if d == "/" or d:match("^//[^/]+$") then
        return p:match("^(//[^/]+/[^/]+)") or d
    end
    return d
end

--- Converts to the platform's native separator (`\` on Windows).
function M.native(p)
    if p and M.is_windows() then
        return (p:gsub("/", "\\"))
    end
    return p
end

--- Case-insensitive comparison on Windows, exact elsewhere.
function M.same(a, b)
    if not a or not b then
        return false
    end
    a, b = M.normalize(a), M.normalize(b)
    if M.is_windows() then
        return a:lower() == b:lower()
    end
    return a == b
end

--- `true` when `p` equals `dir` or lives below it.
function M.is_under(p, dir)
    if not p or not dir or dir == "" then
        return false
    end
    p, dir = M.normalize(p), M.normalize(dir)
    if M.is_windows() then
        p, dir = p:lower(), dir:lower()
    end
    if p == dir then
        return true
    end
    local prefix = dir:sub(-1) == "/" and dir or (dir .. "/")
    return p:sub(1, #prefix) == prefix
end

return M
