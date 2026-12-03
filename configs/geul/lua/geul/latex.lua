-- Pure-Lua LaTeX workflow policy layered on top of Geul's native Rust PDF viewer
-- (`geul.pdf` + `geul.term`, `PLAN.md` Section 4 #10 & M5).
-- Note: The PDF viewer itself is native Rust and works even under `--clean`.
-- This module adds optional LaTeX auto-build, Paper Workspace (`<C-S-p>`),
-- SyncTeX helpers, and VimTeX text objects (`ie`/`ae`/`im`/`am`/`dse`/`cse`).

local path = require("geul.path")

local M = {}

M.auto_build = true

--- How to build the document. `nil` detects it per project (see
--- `M.build_command`); otherwise a list such as `{ "latexmk", "-pdf" }`, or a
--- function `(root_tex) -> list` (it runs in the root `.tex` file's directory).
M.build_cmd = nil

local function dirname(p)
    if not p then return "." end
    return path.dirname(p)
end

-- Directory -> root `.tex` found beside it (or false), and root `.tex` ->
-- detected build command: looked up once, since over SSH every file check is
-- a round trip. Writing a Makefile or latexmkrc forgets them.
local root_scan = {}
local detected_cmd = {}

local function is_tex_buffer(buf_id)
    local ft = geul.buf.filetype(buf_id)
    if ft == "latex" or ft == "tex" then
        return true
    end
    local buf_path = geul.buf.path(buf_id) or ""
    return buf_path:lower():match("%.tex$") ~= nil
end

--- Finds the root `.tex` file for a buffer (honoring `% !TEX root = ...`,
--- sibling `main.tex` / `paper.tex`, or the current `.tex` buffer).
function M.find_root_tex(buf_id)
    buf_id = buf_id or 0
    local buf_path = geul.buf.path(buf_id)
    if not buf_path or buf_path == "" then
        return nil
    end
    local head = geul.buf.get_lines(buf_id, 0, 5)
    for _, line in ipairs(head) do
        local root = line:match("^%%%s*!TEX%s+root%s*=%s*(%S+)")
        if root then
            if path.is_absolute(root) then
                return path.normalize(root)
            end
            local dir = dirname(buf_path)
            return (dir == "." and root) or path.join(dir, root)
        end
    end
    local text = table.concat(geul.buf.get_lines(buf_id, 0, 80), "\n")
    if text:find("\\documentclass", 1, true) then
        return buf_path
    end
    -- Look for `main.tex`, `paper.tex`, or `p.tex` beside the file or in the
    -- workspace root (remembered per directory: each check is a round trip over SSH).
    local dir = dirname(buf_path)
    local found = root_scan[dir]
    if found == nil then
        found = false
        for _, cand in ipairs({
            path.join(dir, "main.tex"),
            path.join(dir, "paper.tex"),
            path.join(dir, "p.tex"),
            "main.tex",
            "paper.tex",
            "p.tex",
        }) do
            if geul.fs.exists(cand) then
                found = cand
                break
            end
        end
        root_scan[dir] = found
    end
    return found or buf_path
end

function M.pdf_path_for(tex_path)
    return tex_path:gsub("%.tex$", ".pdf")
end

--- The project's own build, so the document builds the way its author builds
--- it (style paths, output directories, bibliography, shell escape):
---   1. `M.build_cmd`, when set;
---   2. `make`, when a Makefile beside the root `.tex` mentions LaTeX/PDFs;
---   3. `latexmk`, when a `latexmkrc` / `.latexmkrc` is there;
---   4. otherwise `pdflatex` with SyncTeX.
--- Returns the command list and a short name for messages.
function M.build_command(root_tex)
    local dir = dirname(root_tex)
    local base = root_tex:match("([^/\\]+)$") or root_tex
    if M.build_cmd then
        local cmd = M.build_cmd
        if type(cmd) == "function" then
            cmd = cmd(root_tex)
        end
        return cmd, cmd[1]
    end
    local cached = detected_cmd[root_tex]
    if cached then
        return cached[1], cached[2]
    end
    local cmd, name = M.detect_build_command(root_tex, dir, base)
    detected_cmd[root_tex] = { cmd, name }
    return cmd, name
end

function M.detect_build_command(root_tex, dir, base)
    dir = dir or dirname(root_tex)
    base = base or root_tex:match("([^/\\]+)$") or root_tex
    for _, name in ipairs({ "Makefile", "makefile", "GNUmakefile" }) do
        local makefile = path.join(dir, name)
        if geul.fs.exists(makefile) then
            local text = geul.fs.read(makefile) or ""
            if text:find("tex", 1, true) or text:find("pdf", 1, true) then
                return { "make" }, "make"
            end
        end
    end
    for _, rc in ipairs({ "latexmkrc", ".latexmkrc" }) do
        if geul.fs.exists(path.join(dir, rc)) then
            return { "latexmk", "-pdf", "-synctex=1", "-interaction=nonstopmode", "-file-line-error", base }, "latexmk"
        end
    end
    return { "pdflatex", "-synctex=1", "-interaction=nonstopmode", "-file-line-error", base }, "pdflatex"
end

-- The first error line of a build log (`file:line: message` or `! message`).
local function first_error(text)
    for line in (text or ""):gmatch("[^\r\n]+") do
        if line:match("^%S+%.tex:%d+: ") or line:match("^! ") then
            return line
        end
    end
    for line in (text or ""):gmatch("[^\r\n]+") do
        if line:lower():find("error", 1, true) then
            return line
        end
    end
    return nil
end

local building = false
local queued = nil -- a save during a build: build once more afterwards

-- Over SSH, reading the PDF and looking up SyncTeX are network round trips
-- (megabytes for the PDF), so they run in the background there.
local function remote()
    return geul.backend ~= nil and geul.backend.is_remote() == true
end

--- Builds the root document in the background (through the workspace backend, so
--- also over SSH) and never blocks typing. `on_done(ok, pdf_path)` runs after
--- it finishes; saves during a build queue one more build. Returns false when
--- there is nothing to build.
function M.build(buf_id, on_done)
    buf_id = (buf_id == nil or buf_id == 0) and geul.buf.current() or buf_id
    local root_tex = M.find_root_tex(buf_id)
    if not root_tex then
        geul.notify("LaTeX: no .tex file in buffer")
        return false
    end
    if building then
        queued = { buf = buf_id, on_done = on_done }
        return true
    end
    local cmd, name = M.build_command(root_tex)
    local pdf_path = M.pdf_path_for(root_tex)
    building = true
    geul.notify("LaTeX: building with " .. name .. "...")
    local args = {}
    for i = 2, #cmd do
        args[#args + 1] = cmd[i]
    end
    local id, err = geul.proc.spawn(cmd[1], args, {
        cwd = dirname(root_tex),
        on_exit = function(res)
            building = false
            local ok = res.status == 0
            local function finish()
                if on_done then
                    on_done(ok, pdf_path)
                end
                if queued then
                    local next_build = queued
                    queued = nil
                    M.build(next_build.buf, next_build.on_done)
                end
            end
            if not ok then
                local why = first_error(res.stdout .. "\n" .. res.stderr) or ("exit " .. tostring(res.status))
                geul.notify("LaTeX build failed (" .. name .. "): " .. why, "error")
                return finish()
            end
            -- Fetch the new PDF in the background (over SSH it is megabytes
            -- through the network) and swap it in when it has arrived.
            local function reloaded()
                geul.notify("LaTeX: built " .. pdf_path)
                finish()
            end
            if geul.pdf.reload_async and remote() then
                geul.pdf.reload_async(nil, reloaded)
            else
                geul.pdf.reload()
                reloaded()
            end
        end,
    })
    if not id then
        building = false
        geul.notify("LaTeX build failed: " .. tostring(err), "error")
        return false
    end
    return true
end

--- Forward SyncTeX from active `.tex` cursor to the open native PDF pane.
function M.synctex_forward(buf_id)
    buf_id = buf_id or 0
    local info = geul.pdf.info()
    if not info then
        geul.notify("SyncTeX: no PDF pane open")
        return false
    end
    local tex_path = geul.buf.path(buf_id)
    if not tex_path then
        return false
    end
    local cur = geul.cursor.get(buf_id)
    if not cur then
        return false
    end
    local function done(rect, err)
        if not rect then
            geul.notify("SyncTeX: " .. tostring(err))
            return false
        end
        geul.notify(string.format("SyncTeX -> page %d", (rect.page or 0) + 1))
        return true
    end
    if geul.pdf.synctex_forward_async and remote() then
        geul.pdf.synctex_forward_async(info.id, tex_path, cur.line + 1, cur.col + 1, done)
        return true
    end
    return done(geul.pdf.synctex_forward(info.id, tex_path, cur.line + 1, cur.col + 1))
end

--- Opens side-by-side `.tex` + native `.pdf` paper workspace (`Ctrl+Shift+P`).
function M.paper_workspace(did_build, buf_id, pdf_path)
    buf_id = buf_id or geul.buf.current()
    if not pdf_path then
        local root_tex = M.find_root_tex(buf_id)
        if not root_tex then
            geul.notify("PaperWorkspace: open a .tex file first")
            return
        end
        pdf_path = M.pdf_path_for(root_tex)
    end
    if not geul.fs.exists(pdf_path) then
        if did_build then
            geul.notify("PaperWorkspace: PDF not found after build: " .. pdf_path, "warn")
            return
        end
        -- Build first (in the background), then open the result.
        M.build(buf_id, function(ok, built_pdf)
            if ok then
                M.paper_workspace(true, buf_id, built_pdf)
            end
        end)
        return
    end
    local pdfium = require("geul.pdfium")
    local id, err = pdfium.open(pdf_path, { split = "vertical", focus = false }, function()
        M.synctex_forward(buf_id)
    end)
    if not id and not pdfium.is_missing(err) then
        geul.notify("PaperWorkspace PDF error: " .. tostring(err), "error")
    end
end

---------------------------------------------------------------------------
-- Navigation: `gd` on references, citations, and macros; `gf` on file commands
---------------------------------------------------------------------------

--- The `\command[opt]{arg}` around 1-based byte column `col` of `line`:
--- `{ name, arg, key }`, where `key` is the comma-separated item of the
--- argument under the cursor (the first one when the cursor is on the name).
function M.command_at(line, col)
    for start, name, after in line:gmatch("()\\([%a@]+)%*?()") do
        local i = after
        -- Skip whitespace and optional `[...]` arguments.
        while true do
            local ws = line:match("^%s*", i)
            i = i + #ws
            if line:sub(i, i) == "[" then
                local close = line:find("]", i, true)
                if not close then
                    break
                end
                i = close + 1
            else
                break
            end
        end
        if line:sub(i, i) == "{" then
            local close = line:find("}", i + 1, true) or (#line + 1)
            if col >= start and col <= close then
                local arg = line:sub(i + 1, close - 1)
                local key, pos = nil, i + 1
                for item in (arg .. ","):gmatch("([^,]*),") do
                    local item_end = pos + #item
                    if not key or (col >= pos and col <= item_end) then
                        key = item:match("^%s*(.-)%s*$")
                    end
                    if col >= pos and col <= item_end then
                        break
                    end
                    pos = item_end + 1
                end
                return { name = name, arg = arg, key = key }
            end
        elseif col >= start and col < after then
            return { name = name }
        end
    end
    return nil
end

-- Directories a document's files are relative to: the root `.tex` file's
-- directory (as LaTeX resolves them), then the current file's.
local function doc_dirs(buf)
    local root = M.find_root_tex(buf)
    local dirs, seen = {}, {}
    for _, d in ipairs({ root and dirname(root) or false, dirname(geul.buf.path(buf)) }) do
        if d and not seen[d] then
            seen[d] = true
            dirs[#dirs + 1] = d
        end
    end
    return dirs
end

-- Commands whose argument names a file, with the extensions LaTeX tries.
local FILE_COMMANDS = {
    input = { ".tex" },
    include = { ".tex" },
    subfile = { ".tex" },
    includeonly = { ".tex" },
    InputIfFileExists = { ".tex" },
    includegraphics = { ".pdf", ".png", ".jpg", ".jpeg", ".eps", ".svg" },
    includesvg = { ".svg" },
    includepdf = { ".pdf" },
    bibliography = { ".bib" },
    addbibresource = {},
    usepackage = { ".sty" },
    RequirePackage = { ".sty" },
    documentclass = { ".cls" },
    lstinputlisting = {},
    verbatiminput = {},
}

-- `dir/rel`, without a `./` prefix for the workspace root.
local function under(dir, rel)
    if path.is_absolute(rel) or dir == nil or dir == "" or dir == "." then
        return rel
    end
    return path.join(dir, rel)
end

-- Files under the document directory whose name is `base` (+ a suffix): for
-- packages in a `sty/` directory or figures found through `\graphicspath`.
local function find_in_project(dir, base, suffixes)
    local want = {}
    local leaf = base:match("([^/]+)$") or base
    want[leaf] = true
    for _, s in ipairs(suffixes) do
        want[leaf .. s] = true
    end
    local out = {}
    for _, rel in ipairs(geul.search.find_files({ root = dir, max_results = 20000 }) or {}) do
        if want[rel:match("([^/\\]+)$") or rel] then
            out[#out + 1] = under(dir, rel)
        end
    end
    return out
end

--- `gf` resolver for LaTeX buffers (registered with `geul.gotofile`).
function M.resolve_file(buf, line, col)
    local c = M.command_at(line, col)
    if not c or not c.key or c.key == "" then
        return nil
    end
    local suffixes = FILE_COMMANDS[c.name]
    if not suffixes then
        return nil
    end
    local dirs = doc_dirs(buf)
    local gotofile = require("geul.gotofile")
    local candidates = gotofile.candidates(c.key, dirs, suffixes)
    -- Not beside the document: search the project (packages in `sty/`, figures).
    local exists = false
    for _, p in ipairs(candidates) do
        if geul.fs.exists(p) then
            exists = true
            break
        end
    end
    if not exists and dirs[1] then
        for _, p in ipairs(find_in_project(dirs[1], c.key, suffixes)) do
            candidates[#candidates + 1] = p
        end
    end
    return { candidates = candidates, what = "\\" .. c.name .. "{" .. c.key .. "}" }
end

-- Opens one search hit, or a picker for several.
local function jump_to_hits(hits, root, title)
    if #hits == 1 then
        local h = hits[1]
        geul.buf.open(h.path, { line = h.line, col = h.col })
        return
    end
    local items = {}
    for _, h in ipairs(hits) do
        items[#items + 1] = {
            label = string.format("%s:%d  %s", h.rel, h.line + 1, h.preview or ""),
            path = h.path,
            line = h.line,
            col = h.col,
        }
    end
    geul.ui.picker({
        title = title,
        items = items,
        on_select = function(item)
            if item then
                geul.buf.open(item.path, { line = item.line, col = item.col })
            end
        end,
    })
end

-- Searches the document's directory for `query` (literal unless `regex`) and
-- keeps hits in files whose name matches `file_pat`.
local function search_doc(buf, query, file_pat, regex, line_pat)
    local root = doc_dirs(buf)[1] or geul.fs.cwd()
    local hits = {}
    local found = geul.search.grep(query, {
        root = root,
        regex = regex or false,
        case_insensitive = false,
        max_results = 200,
    }) or {}
    for _, h in ipairs(found) do
        if h.path:match(file_pat) and (not line_pat or (h.preview or ""):match(line_pat)) then
            hits[#hits + 1] = {
                rel = h.path,
                path = under(root, h.path),
                line = h.line,
                col = h.col or 0,
                preview = h.preview,
            }
        end
    end
    return hits
end

--- `gd` in LaTeX: a reference jumps to its `\label`, a citation to its
--- BibTeX entry, a file command opens the file, and a macro to its
--- `\newcommand` / `\def`. Anything else asks the language server.
function M.goto_definition()
    local buf = geul.buf.current()
    local gotofile = require("geul.gotofile")
    local line, col = gotofile.cursor_context(buf)
    local c = line and M.command_at(line, col)
    if c and c.key and c.key ~= "" then
        local name = c.name
        if name:match("ref$") or name == "Cref" or name == "labelcref" then
            local hits = search_doc(buf, "\\label{" .. c.key .. "}", "%.tex$")
            if #hits == 0 then
                geul.notify("no \\label{" .. c.key .. "} in the document", "warn")
            else
                jump_to_hits(hits, nil, "\\label{" .. c.key .. "}")
            end
            return
        end
        if name:lower():match("cite") then
            local hits = search_doc(buf, "{" .. c.key .. ",", "%.bib$", false, "^@")
            if #hits == 0 then
                geul.notify("no BibTeX entry " .. c.key .. " in the document's .bib files", "warn")
            else
                jump_to_hits(hits, nil, "@" .. c.key)
            end
            return
        end
        if FILE_COMMANDS[name] then
            gotofile.gf()
            return
        end
        if name == "label" then
            -- On a label: list the references to it (`\ref`, `\cref{a,key}`, ...).
            local refs = {}
            for _, h in ipairs(search_doc(buf, c.key, "%.tex$")) do
                for arg in (h.preview or ""):gmatch("ref%*?%s*(%b{})") do
                    for item in arg:sub(2, -2):gmatch("[^,]+") do
                        if item:match("^%s*(.-)%s*$") == c.key then
                            refs[#refs + 1] = h
                            goto next_hit
                        end
                    end
                end
                ::next_hit::
            end
            if #refs == 0 then
                geul.notify("no references to " .. c.key)
            else
                jump_to_hits(refs, nil, "References to " .. c.key)
            end
            return
        end
    end
    -- Any other command under the cursor: find where the macro is defined.
    local macro = c and c.name
    if macro then
        local defs = "(new|renew|provide)command\\*?\\s*\\{?\\\\" .. macro .. "[^a-zA-Z@]"
            .. "|\\\\(e|g|x)?def\\\\" .. macro .. "[^a-zA-Z@]"
            .. "|DeclareMathOperator\\*?\\s*\\{?\\\\" .. macro .. "[^a-zA-Z@]"
            .. "|(New|Renew|Provide|Declare)DocumentCommand\\s*\\{?\\\\" .. macro .. "[^a-zA-Z@]"
            .. "|newenvironment\\s*\\{" .. macro .. "\\}"
        local hits = search_doc(buf, defs, "%.[sct][tel][xys]$", true)
        if #hits > 0 then
            jump_to_hits(hits, nil, "\\" .. macro)
            return
        end
    end
    require("geul.lsp").navigate("definition", "Definition")
end

local function is_escaped(text, pos)
    local first = pos
    while first > 1 and text:sub(first - 1, first - 1) == "\\" do
        first = first - 1
    end
    return (pos - first) % 2 == 1
end

local function without_comment(text)
    for pos in text:gmatch("()%%") do
        if not is_escaped(text, pos) then
            return text:sub(1, pos - 1)
        end
    end
    return text
end

-- Find the innermost pair around the cursor, with byte ranges for both delimiters.
local function find_enclosing_env(buf_id)
    local cur = geul.cursor.get(buf_id)
    if not cur then return nil end
    local lines = geul.buf.get_lines(buf_id, 0, -1)
    local col = cur.byte - geul.buf.line_start_byte(buf_id, cur.line) + 1
    local indent_end = #(lines[cur.line + 1] or ""):match("^%s*") + 1
    local stack = {}
    for i, line in ipairs(lines) do
        local line0 = i - 1
        local text = without_comment(line)
        for first, command, arg in text:gmatch("()\\([%a]+)()") do
            if (command == "begin" or command == "end") and not is_escaped(text, first) then
                local name, after = text:match("^%{([^}]+)%}()", arg)
                if name and command == "begin" then
                    stack[#stack + 1] = { name = name, line = line0, first = first, after = after }
                elseif name and stack[#stack] and stack[#stack].name == name then
                    local open = table.remove(stack)
                    local after_open = open.line < cur.line or (open.line == cur.line
                        and open.first <= math.max(col, indent_end))
                    local before_close = line0 > cur.line or (line0 == cur.line and col < after)
                    if after_open and before_close then
                        return {
                            open = open,
                            close = { line = line0, first = first, after = after },
                            cursor = cur,
                            lines = lines,
                        }
                    end
                end
            end
        end
    end
end

local function replace_delimiter(line, delimiter, replacement)
    return line:sub(1, delimiter.first - 1) .. replacement .. line:sub(delimiter.after)
end

local function edit_env_delimiters(buf_id, env, begin_text, end_text)
    local open, close = env.open, env.close
    local lines = env.lines
    local last = replace_delimiter(lines[close.line + 1], close, end_text)
    if open.line == close.line then
        geul.buf.set_lines(buf_id, open.line, open.line + 1, { replace_delimiter(last, open, begin_text) })
    else
        local first = replace_delimiter(lines[open.line + 1], open, begin_text)
        if begin_text == "" and end_text == "" then
            -- Remove delimiter-only lines and keep both deletions in one edit.
            local kept = {}
            if first:match("%S") then
                kept[#kept + 1] = first
            end
            for i = open.line + 2, close.line do
                kept[#kept + 1] = lines[i]
            end
            if last:match("%S") then
                kept[#kept + 1] = last
            end
            geul.buf.set_lines(buf_id, open.line, close.line + 1, kept)
        else
            geul.buf.set_lines(buf_id, open.line, open.line + 1, { first })
            geul.buf.set_lines(buf_id, close.line, close.line + 1, { last })
        end
    end
end

--- `dse`: delete surrounding `\begin{...}` and `\end{...}` delimiters.
function M.delete_surrounding_env(buf_id)
    buf_id = buf_id or 0
    local env = find_enclosing_env(buf_id)
    if not env then
        geul.notify("dse: no enclosing LaTeX environment")
        return false
    end
    edit_env_delimiters(buf_id, env, "", "")
    geul.cursor.set(env.open.line, 0, buf_id)
    return true
end

--- `cse` / `:ChangeEnv <new>`: change surrounding `\begin{old}` / `\end{old}` name.
function M.change_surrounding_env(new_name, buf_id)
    buf_id = buf_id or 0
    if not new_name or new_name == "" then
        return false
    end
    local env = find_enclosing_env(buf_id)
    if not env then
        geul.notify("cse: no enclosing LaTeX environment")
        return false
    end
    edit_env_delimiters(buf_id, env, "\\begin{" .. new_name .. "}", "\\end{" .. new_name .. "}")
    geul.cursor.set(env.cursor.line, env.cursor.col, buf_id)
    return true
end

local function parse_obj_args(raw)
    local buf_id = tonumber((raw or ""):match('"buf":(%d+)')) or 0
    local op = (raw or ""):match('"op":"([^"]+)"') or "delete"
    return buf_id, op
end

local function apply_line_object(buf_id, op, start_line, end_line)
    local lines = geul.buf.get_lines(buf_id, 0, -1)
    local yanked = {}
    for l = start_line, end_line do
        yanked[#yanked + 1] = lines[l + 1] or ""
    end
    geul.vim.set_register('"', table.concat(yanked, "\n"), "linewise")
    if op == "yank" then
        return
    end
    local kept = {}
    for i = 1, #lines do
        local l0 = i - 1
        if l0 < start_line or l0 > end_line then
            kept[#kept + 1] = lines[i]
        elseif op == "change" and l0 == start_line then
            kept[#kept + 1] = ""
        end
    end
    geul.buf.set_text(buf_id, table.concat(kept, "\n"))
    geul.cursor.set(math.min(start_line, math.max(0, #kept - 1)), 0, buf_id)
    if op == "change" then
        geul.vim.feedkeys("i")
    end
end

local function env_text_object(around)
    return function(raw)
        local buf_id, op = parse_obj_args(raw)
        local env = find_enclosing_env(buf_id)
        if not env then
            return
        end
        local start_line, end_line = env.open.line, env.close.line
        if around then
            apply_line_object(buf_id, op, start_line, end_line)
        elseif end_line > start_line + 1 then
            apply_line_object(buf_id, op, start_line + 1, end_line - 1)
        end
    end
end

local function math_span(line, col)
    local text = without_comment(line)
    local pos, left, width = 1, nil, nil
    while true do
        local dollar = text:find("$", pos, true)
        if not dollar then
            return
        end
        pos = dollar + 1
        if not is_escaped(text, dollar) then
            local double = text:sub(pos, pos) == "$"
            if not left then
                left, width = dollar, double and 2 or 1
                pos = dollar + width
            elseif width == 1 or double then
                if left <= col and col < dollar + width then
                    return left, dollar, width
                end
                pos = dollar + width
                left = nil
            end
        end
    end
end

local function math_text_object(around)
    return function(raw)
        local buf_id, op = parse_obj_args(raw)
        local cur = geul.cursor.get(buf_id)
        if not cur then return end
        local line = geul.buf.get_lines(buf_id, cur.line, cur.line + 1)[1] or ""
        local base = geul.buf.line_start_byte(buf_id, cur.line)
        local col = (cur.byte - base) + 1
        local left, right, width = math_span(line, col)
        if not left or (not around and right == left + width) then
            return
        end
        local s_idx = around and left or (left + width)
        local e_idx = around and (right + width - 1) or (right - 1)
        local snippet = line:sub(s_idx, e_idx)
        geul.vim.set_register('"', snippet, "charwise")
        if op == "yank" then
            return
        end
        local prefix = line:sub(1, s_idx - 1)
        local new_line = prefix .. line:sub(e_idx + 1)
        geul.buf.set_lines(buf_id, cur.line, cur.line + 1, { new_line })
        geul.cursor.set(cur.line, utf8.len(prefix) or #prefix, buf_id)
        if op == "change" then
            geul.vim.feedkeys("i")
        end
    end
end

function M.setup()
    geul.off("geul.latex")
    -- Register VimTeX text objects (`ie`/`ae` environment, `im`/`am` inline math)
    geul.vim.register_text_object("ie", env_text_object(false), { desc = "Inner LaTeX environment" })
    geul.vim.register_text_object("ae", env_text_object(true), { desc = "Around LaTeX environment" })
    geul.vim.register_text_object("im", math_text_object(false), { desc = "Inner LaTeX math" })
    geul.vim.register_text_object("am", math_text_object(true), { desc = "Around LaTeX math" })

    -- Auto-rebuild `.tex` on save when a PDF pane is open
    geul.on("BufWritePost", function(ev)
        local name = ev and ev.buffer and (geul.buf.path(ev.buffer) or ""):match("([^/\\]+)$") or ""
        if name:lower():match("makefile$") or name:match("latexmkrc$") then
            detected_cmd = {}
        end
        if M.auto_build and ev and ev.buffer and is_tex_buffer(ev.buffer) and geul.pdf.info() then
            local buf = ev.buffer
            M.build(buf, function(ok)
                if ok then
                    M.synctex_forward(buf)
                end
            end)
        end
    end, { group = "geul.latex" })

    -- `gf` on `\input{...}`, `\includegraphics{...}`, `\usepackage{...}`, ...
    local gotofile = require("geul.gotofile")
    gotofile.resolvers.latex = M.resolve_file
    gotofile.resolvers.tex = M.resolve_file

    -- Keep the mappings buffer-local so the normal operators stay instant in code files.
    local attached = {}
    local function attach_tex_maps(buf_id)
        -- The initial unnamed buffer can be reused for a file, clearing its maps.
        local buf_path = geul.buf.path(buf_id) or false
        if attached[buf_id] ~= buf_path and is_tex_buffer(buf_id) then
            attached[buf_id] = buf_path
            geul.keymap.set("n", "gd", M.goto_definition, {
                buffer = buf_id,
                desc = "LaTeX: go to label, citation, file, or macro definition",
            })
            geul.keymap.set("n", "dse", function()
                M.delete_surrounding_env(buf_id)
            end, { buffer = buf_id, desc = "Delete surrounding LaTeX env" })
            geul.keymap.set("n", "cse", function()
                if not find_enclosing_env(buf_id) then
                    geul.notify("cse: no enclosing LaTeX environment")
                    return
                end
                geul.ui.picker({
                    title = "Change LaTeX environment",
                    prompt = "Environment: ",
                    live = true,
                    on_query = function(name)
                        return name ~= "" and { { label = name } } or {}
                    end,
                    on_select = function(item)
                        M.change_surrounding_env(item.label, buf_id)
                    end,
                })
            end, { buffer = buf_id, desc = "Change surrounding LaTeX env" })
        end
    end
    for _, event in ipairs({ "BufRead", "BufNew", "FileType" }) do
        geul.on(event, function(ev)
            if ev and ev.buffer then
                attach_tex_maps(ev.buffer)
            end
        end, { group = "geul.latex" })
    end
    geul.on("BufDelete", function(ev)
        if ev and ev.buffer then
            attached[ev.buffer] = nil
        end
    end, { group = "geul.latex" })
    for _, id in ipairs(geul.buf.list()) do
        attach_tex_maps(id)
    end

    geul.cmd.ex("PaperWorkspace", function() M.paper_workspace() end, { desc = "Open LaTeX + PDF workspace" })
    geul.cmd.ex("LatexBuild", function() M.build(0) end, { desc = "Compile active LaTeX document" })
    geul.cmd.ex("LatexView", function() M.synctex_forward(0) end, { desc = "Forward SyncTeX to PDF" })
    geul.cmd.ex("DeleteEnv", function() M.delete_surrounding_env(0) end, { desc = "Delete surrounding LaTeX env" })
    geul.cmd.ex("ChangeEnv", function(args) M.change_surrounding_env(args, 0) end, { desc = "Change surrounding LaTeX env" })

    geul.keymap.set("n", "<C-S-p>", function() M.paper_workspace() end, { desc = "LaTeX + PDF paper workspace" })
    geul.keymap.set("n", "<leader>lb", function() M.build(0) end, { desc = "Build LaTeX paper" })
    geul.keymap.set("n", "<leader>lv", function() M.synctex_forward(0) end, { desc = "SyncTeX forward view" })
end

return M
