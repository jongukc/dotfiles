-- `gf`: open the file named under the cursor, like Vim's `gf`. Plain names
-- are looked up beside the current file and in the workspace root, with the
-- filetype's usual extensions. Filetype plugins add resolvers for their own
-- syntax (LaTeX: `\input{...}`, `\includegraphics{...}`; see latex.lua).
-- Lookups go through the workspace backend, so this works over SSH too.

local path = require("geul.path")

local M = {}

--- filetype -> function(buf, line, col) returning `{ candidates = {...},
--- what = "..." }` (paths to try in order), or nil for the generic lookup.
M.resolvers = {}

--- Extensions tried after the name as written, per filetype.
M.suffixes = {
    latex = { ".tex" },
    tex = { ".tex" },
    lua = { ".lua" },
    python = { ".py" },
    rust = { ".rs" },
    c = { ".h", ".c" },
    cpp = { ".h", ".hpp", ".cpp" },
    javascript = { ".js", ".mjs" },
    typescript = { ".ts", ".tsx", ".d.ts" },
    markdown = { ".md" },
}

local NAME_CHAR = "[^%s\"'`<>%(%)%[%]{},;]"

local function name_under_cursor(line, col)
    if col < 1 or col > #line then
        return nil
    end
    local s = utf8.offset(line, 0, col)
    local e = utf8.offset(line, 2, s) or (#line + 1)
    if not line:sub(s, e - 1):match(NAME_CHAR) then
        return nil
    end
    while s > 1 do
        local prev = utf8.offset(line, -1, s)
        if not line:sub(prev, s - 1):match(NAME_CHAR) then
            break
        end
        s = prev
    end
    while e <= #line do
        local next_char = utf8.offset(line, 2, e) or (#line + 1)
        if not line:sub(e, next_char - 1):match(NAME_CHAR) then
            break
        end
        e = next_char
    end
    local name = line:sub(s, e - 1):gsub("[.:]+$", "")
    return name ~= "" and name or nil
end

local function is_file(p)
    local st = geul.fs.stat(p)
    return st ~= nil and st.is_file
end

local function is_home_relative(name)
    return name:match("^~[/\\]") ~= nil
end

--- Paths to try for `name`: in each of `dirs` (unless absolute), as written
--- and with each suffix added when the name has no extension of its own.
function M.candidates(name, dirs, suffixes)
    local home_relative = is_home_relative(name)
    if home_relative and not (geul.backend and geul.backend.is_remote()) then
        local home = geul.home_dir()
        if home and home ~= "" then
            name = path.join(home, name:sub(3))
        end
    end
    local bases = {}
    if home_relative or path.is_absolute(name) then
        bases = { name }
    else
        for _, d in ipairs(dirs) do
            bases[#bases + 1] = (d == "" or d == ".") and name or path.join(d, name)
        end
    end
    local out = {}
    local has_ext = path.basename(name):match("%.[^.]+$") ~= nil
    for _, b in ipairs(bases) do
        out[#out + 1] = b
        if not has_ext then
            for _, sfx in ipairs(suffixes or {}) do
                out[#out + 1] = b .. sfx
            end
        end
    end
    return out
end

local function is_host_file(p)
    return geul.host ~= nil and geul.host.is_file(p) == true
end

--- Opens the first candidate that exists (PDFs in the viewer). Returns whether
--- one was opened. With `on_host`, the candidates are files on this computer
--- (configuration, the bundled runtime), also in an SSH workspace.
function M.open_first(candidates, on_host)
    for _, p in ipairs(candidates) do
        if on_host then
            if is_host_file(p) then
                require("geul.hostfile").open(p)
                return true
            end
        elseif is_file(p) then
            if p:lower():match("%.pdf$") then
                require("geul.pdfium").open(p, { split = "vertical", focus = true })
            else
                geul.buf.open(p)
            end
            return true
        end
    end
    return false
end

-- Current line text and the 1-based byte column of the cursor.
function M.cursor_context(buf)
    local cur = geul.cursor.get(buf)
    if not cur then
        return nil
    end
    local line = geul.buf.get_lines(buf, cur.line, cur.line + 1)[1] or ""
    local col = (cur.byte - geul.buf.line_start_byte(buf, cur.line)) + 1
    return line, col
end

function M.gf()
    local buf = geul.buf.current()
    local line, col = M.cursor_context(buf)
    if not line then
        return
    end
    local ft = geul.buf.filetype(buf) or ""
    local resolver = M.resolvers[ft]
    if resolver then
        local found = resolver(buf, line, col)
        if found then
            if not M.open_first(found.candidates, found.on_host) then
                geul.notify("gf: " .. (found.what or "file") .. " not found", "warn")
            end
            return
        end
    end
    local name = name_under_cursor(line, col)
    if not name then
        geul.notify("gf: no file name under the cursor")
        return
    end
    if is_home_relative(name) and geul.backend and geul.backend.is_remote() then
        -- The workspace filesystem API takes paths literally. Ask the remote
        -- shell for its home before stat'ing the file over the backend.
        local res = geul.proc.run("sh", { "-c", 'printf "%s" "$HOME"' })
        if res and res.status == 0 and path.is_absolute(res.stdout) then
            name = path.join(res.stdout, name:sub(3))
        end
    end
    local here = path.dirname(geul.buf.path(buf) or ".")
    local dirs = { here, geul.fs.cwd() }
    if not M.open_first(M.candidates(name, dirs, M.suffixes[ft])) then
        geul.notify("gf: can't find file \"" .. name .. "\"", "warn")
    end
end

-- The string literal around 1-based column `col` of `line`, if any.
local function string_at(line, col)
    local i = 1
    while i <= #line do
        local q = line:sub(i, i)
        if q == '"' or q == "'" then
            local close = i + 1
            while close <= #line and line:sub(close, close) ~= q do
                close = close + (line:sub(close, close) == "\\" and 2 or 1)
            end
            if close > #line then
                return nil
            end
            if col >= i and col <= close then
                return line:sub(i + 1, close - 1)
            end
            i = close + 1
        elseif line:sub(i, i + 1) == "--" then
            break
        else
            i = i + 1
        end
    end
    return nil
end

--- Lua: `gf` on a module name such as `require("geul.oil")` opens the module's
--- file (`geul/oil.lua` or `geul/oil/init.lua`), found the way `require` finds
--- it: Lua's `package.path` (the configuration and the bundled runtime), then
--- the workspace's `lua/` directory.
function M.lua_module(_, line, col)
    local name = string_at(line, col)
    if not name or not name:match("^[%w_%-]+[%w_%.%-]*$") then
        return nil
    end
    local rel = name:gsub("%.", "/")
    local candidates = {}
    for template in (package and package.path or ""):gmatch("[^;]+") do
        if template:find("?", 1, true) and not template:match("^%./") then
            candidates[#candidates + 1] = (template:gsub("%?", rel))
        end
    end
    for _, dir in ipairs({ geul.config_dir and geul.config_dir(), geul.runtime_dir and geul.runtime_dir() }) do
        if dir and dir ~= "" then
            candidates[#candidates + 1] = path.join(dir, "lua", rel .. ".lua")
            candidates[#candidates + 1] = path.join(dir, "lua", rel, "init.lua")
            candidates[#candidates + 1] = path.join(dir, rel .. ".lua")
        end
    end
    local remote = geul.backend ~= nil and geul.backend.is_remote()
    if not remote then
        -- A plugin being developed in the workspace: `lua/<name>.lua` there.
        local root = geul.fs.cwd()
        candidates[#candidates + 1] = path.join(root, "lua", rel .. ".lua")
        candidates[#candidates + 1] = path.join(root, "lua", rel, "init.lua")
    end
    return { candidates = candidates, what = "module " .. name, on_host = true }
end

function M.setup()
    M.resolvers.lua = M.lua_module
    geul.keymap.set("n", "gf", M.gf, { desc = "Open the file under the cursor" })
end

return M
