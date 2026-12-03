-- Telescope-style pickers on `geul.search` (`ignore` + `nucleo-matcher`) and the
-- native `geul.ui.picker` overlay. Items carry file-type icons; the buffers
-- picker treats terminals and PDF panes as buffers too ("everything is a buffer").
--
--   <leader>sf files   <leader>sg live grep   <leader>sw grep word   <leader>s. recent
--   <leader><leader> buffers   <leader>/ this buffer   <leader>s/ open buffers
--   <leader>sh help   <leader>sk keymaps   <leader>sc commands   <leader>sr resume
--   <leader>ss all pickers

local path = require("geul.path")
local icons = require("geul.icons")

local M = {}

-- Like the user's telescope `find_files`: hidden and git-ignored files too, but
-- never the contents of these directories.
M.ignore_dirs = { ".git", "node_modules", ".venv" }
M.oldfiles_max = 200

local last_launcher = nil

-- Survives `:reload`: recently opened files and buffer recency.
geul._picker = geul._picker or { oldfiles = nil, seen = {}, tick = 0 }
local P = geul._picker

local function is_virtual_path(p)
    return p == nil or p == "" or p:match("^%w+://") ~= nil
end

local function ignored(p)
    for _, d in ipairs(M.ignore_dirs) do
        if p == d or p:sub(1, #d + 1) == d .. "/" or p:find("/" .. d .. "/", 1, true) then
            return true
        end
    end
    return false
end

local function with_icon(label, p, is_dir)
    if not icons.enabled() then
        return label
    end
    return icons.get(p or label, is_dir) .. " " .. label
end

---------------------------------------------------------------------------
-- Recent files (persisted for local workspaces)
---------------------------------------------------------------------------

local function oldfiles_file()
    local ok, sdir = pcall(geul.state_dir)
    if not ok or not sdir or sdir == "" then
        return nil
    end
    return path.join(sdir, "oldfiles.txt")
end

local function is_remote()
    return geul.backend ~= nil and geul.backend.is_remote()
end

local function load_oldfiles()
    if P.oldfiles then
        return P.oldfiles
    end
    P.oldfiles = {}
    local file = not is_remote() and oldfiles_file()
    local text = file and geul.host and geul.host.read(file)
    if text then
        for line in text:gmatch("[^\r\n]+") do
            P.oldfiles[#P.oldfiles + 1] = line
        end
    end
    return P.oldfiles
end

local function save_oldfiles()
    local file = not is_remote() and oldfiles_file()
    if file and geul.host then
        geul.host.write(file, table.concat(P.oldfiles, "\n") .. "\n")
    end
end

local function abs_workspace_path(p)
    if path.is_absolute(p) then
        return path.normalize(p)
    end
    return path.join(path.normalize(geul.fs.cwd() or "."), p)
end

-- Workspace-relative when the file lives in the workspace, else absolute.
local function display_path(abs)
    local root = path.normalize(geul.fs.cwd() or ".")
    if path.is_under(abs, root) and not path.same(abs, root) then
        return (abs:sub(#root + 1):gsub("^/+", ""))
    end
    return abs
end

local function record_oldfile(p)
    if is_virtual_path(p) then
        return
    end
    local list = load_oldfiles()
    local abs = is_remote() and p or abs_workspace_path(p)
    if list[1] == abs then
        return
    end
    for i, existing in ipairs(list) do
        if path.same(existing, abs) then
            table.remove(list, i)
            break
        end
    end
    table.insert(list, 1, abs)
    while #list > M.oldfiles_max do
        table.remove(list)
    end
    save_oldfiles()
end

local function touch(buf)
    if buf then
        P.tick = P.tick + 1
        P.seen[buf] = P.tick
    end
end

local function is_word_char(line, byte)
    local cp = utf8.codepoint(line, byte)
    if cp < 0x80 then
        return line:sub(byte, byte):match("[%w_]") ~= nil
    end
    -- Lua's %w is byte-based. Keep non-ASCII words together across UTF-8
    -- characters, with boundaries for common punctuation, spaces and symbols.
    if cp >= 0xff00 and cp <= 0xffef then
        return (cp >= 0xff10 and cp <= 0xff19) or (cp >= 0xff21 and cp <= 0xff3a)
            or (cp >= 0xff41 and cp <= 0xff5a) or (cp >= 0xff66 and cp <= 0xffdc)
    end
    return cp >= 0xc0 and cp ~= 0xd7 and cp ~= 0xf7
        and not (cp >= 0x2000 and cp <= 0x2bff)
        and not (cp >= 0x3000 and cp <= 0x303f)
        and not (cp >= 0xfe10 and cp <= 0xfe6f)
        and not (cp >= 0x1f000 and cp <= 0x1faff)
end

local function word_under_cursor()
    local cur = geul.cursor.get(0)
    if not cur then
        return ""
    end
    local line = geul.buf.get_lines(0, cur.line, cur.line + 1)[1] or ""
    if line == "" then
        return ""
    end
    local base = geul.buf.line_start_byte(0, cur.line)
    local col = (cur.byte - base) + 1
    if col < 1 or col > #line then
        return ""
    end
    local first = utf8.offset(line, 0, col)
    if not is_word_char(line, first) then
        return ""
    end
    local s, e = first, utf8.offset(line, 2, first)
    local prev = utf8.offset(line, -1, s)
    while prev and is_word_char(line, prev) do
        s = prev
        prev = utf8.offset(line, -1, s)
    end
    while e and e <= #line and is_word_char(line, e) do
        e = utf8.offset(line, 2, e)
    end
    return line:sub(s, (e or #line + 1) - 1)
end

---------------------------------------------------------------------------
-- Files and grep
---------------------------------------------------------------------------

function M.find_files(opts)
    opts = opts or {}
    last_launcher = function()
        M.find_files(opts)
    end
    local files = geul.search.find_files({
        hidden = true,
        no_ignore = opts.no_ignore ~= false,
        max_results = 20000,
    })
    local items = {}
    for _, p in ipairs(files) do
        if not ignored(p) then
            items[#items + 1] = { id = p, label = with_icon(p, p), path = p }
        end
    end
    geul.ui.picker({
        title = "Find Files",
        prompt = "Files ❯ ",
        items = items,
        on_select = function(item)
            if item and item.path then
                geul.buf.open(item.path)
            end
        end,
    })
end

function M.live_grep(initial_query, opts)
    opts = opts or {}
    last_launcher = function()
        M.live_grep(initial_query, opts)
    end
    local only = nil
    if opts.paths then
        only = {}
        for _, p in ipairs(opts.paths) do
            only[p] = true
        end
    end
    local function run_query(q)
        if not q or q == "" then
            return {}
        end
        local hits = geul.search.grep(q, {
            hidden = true,
            no_ignore = false,
            case_insensitive = true,
            regex = true,
            max_results = 400,
        })
        local items = {}
        for _, h in ipairs(hits) do
            if not ignored(h.path) and (not only or only[h.path]) then
                items[#items + 1] = {
                    id = string.format("%s:%d:%d", h.path, h.line, h.col),
                    label = with_icon(string.format("%s:%d  %s", h.path, h.line + 1, h.preview), h.path),
                    detail = string.format("L%d", h.line + 1),
                    path = h.path,
                    line = h.line,
                    col = h.col,
                }
            end
        end
        return items
    end

    local initial_items = (initial_query and initial_query ~= "") and run_query(initial_query) or {}
    geul.ui.picker({
        title = opts.title or "Live Grep",
        prompt = "Grep ❯ ",
        live = true,
        query = initial_query or "",
        items = initial_items,
        on_query = run_query,
        on_select = function(item)
            if item and item.path then
                geul.buf.open(item.path, { line = item.line or 0, col = item.col or 0 })
            end
        end,
    })
end

function M.grep_word()
    M.live_grep(word_under_cursor(), { title = "Grep Word" })
end

---------------------------------------------------------------------------
-- Buffers: files, special buffers, terminals, and PDF panes
---------------------------------------------------------------------------

local function buffer_kind(id)
    local ok, kind = pcall(geul.buf.kind, id)
    kind = ok and kind or "normal"
    local scheme = kind:match("^virtual:(.+)$")
    return kind, scheme
end

-- Shows `buf`, preferring a pane that already displays it.
local function show_buffer(buf)
    for _, p in ipairs(geul.pane.list()) do
        if p.kind == "editor" and p.buffer == buf then
            geul.pane.focus(p.id)
            geul.buf.set_active(buf)
            return
        end
    end
    local cur = geul.pane.current()
    for _, p in ipairs(geul.pane.list()) do
        if p.id == cur and p.kind ~= "editor" then
            -- Focused pane is a terminal or PDF: use the first editor pane,
            -- or open a split when no editor pane exists yet.
            local found = false
            for _, q in ipairs(geul.pane.list()) do
                if q.kind == "editor" then
                    geul.pane.focus(q.id)
                    found = true
                    break
                end
            end
            if not found then
                geul.cmd.exec("pane.split_vertical")
            end
            break
        end
    end
    geul.buf.set_active(buf)
end

function M.buffers()
    last_launcher = M.buffers
    local cur_id = geul.buf.current()
    local rows = {}
    local output = geul.output and geul.output.buffer()
    for _, id in ipairs(geul.buf.list()) do
        if id == output then
            goto continue -- the command output panel (`g<` shows it)
        end
        local p = geul.buf.path(id)
        local kind, scheme = buffer_kind(id)
        local name, glyph, label
        if p and p ~= "" then
            name = p
        else
            name = "[No Name]"
        end
        if scheme then
            glyph = icons.kind(icons.kinds[scheme] and scheme or "scratch")
        else
            glyph = select(1, icons.get(name, false))
        end
        local flags = ""
        if id == cur_id then
            flags = flags .. " %"
        end
        if geul.buf.is_modified(id) then
            flags = flags .. " [+]"
        end
        label = (icons.enabled() and (glyph .. " ") or "") .. name .. flags
        rows[#rows + 1] = {
            id = "buf:" .. id,
            label = label,
            detail = (kind == "normal") and ("#" .. id) or (scheme or kind),
            path = (kind == "normal" and not is_virtual_path(p)) and p or nil,
            buf_id = id,
            rank = (id == cur_id) and math.huge or (P.seen[id] or 0),
        }
        ::continue::
    end
    -- Terminals and PDFs live in panes; list them as buffers too.
    for _, pane in ipairs(geul.pane.list()) do
        if pane.kind == "terminal" then
            local glyph = select(1, icons.kind("terminal"))
            rows[#rows + 1] = {
                id = "pane:" .. pane.id,
                label = (icons.enabled() and (glyph .. " ") or "") .. "term://" .. pane.terminal,
                detail = "terminal",
                preview_lines = { "Terminal #" .. pane.terminal, "", "Enter focuses its pane." },
                pane = pane.id,
                rank = P.seen["pane:" .. pane.id] or 0,
            }
        elseif pane.kind == "pdf" then
            local info = geul.pdf.info and geul.pdf.info(pane.pdf)
            local p = info and info.path or ("pdf #" .. pane.pdf)
            local glyph = select(1, icons.kind("pdf"))
            rows[#rows + 1] = {
                id = "pane:" .. pane.id,
                label = (icons.enabled() and (glyph .. " ") or "") .. display_path(path.normalize(p)),
                detail = info and string.format("pdf p.%d/%d", (info.current_page or 0) + 1, info.page_count or 0) or "pdf",
                preview_lines = { "PDF " .. p, "", "Enter focuses its pane." },
                pane = pane.id,
                rank = P.seen["pane:" .. pane.id] or 0,
            }
        end
    end
    table.sort(rows, function(a, b)
        if a.rank ~= b.rank then
            return a.rank > b.rank
        end
        return a.id < b.id
    end)
    -- Most recent first, but the current buffer last-but-not-first like `:ls`:
    -- move it after the previous buffer so <CR> toggles between the two.
    if #rows > 1 and rows[1].buf_id == cur_id then
        local first = table.remove(rows, 1)
        table.insert(rows, 2, first)
    end
    geul.ui.picker({
        title = "Buffers",
        prompt = "Buffers ❯ ",
        items = rows,
        on_select = function(item)
            if not item then
                return
            end
            if item.pane then
                P.seen["pane:" .. item.pane] = P.tick + 1
                P.tick = P.tick + 1
                geul.pane.focus(item.pane)
            elseif item.buf_id then
                show_buffer(item.buf_id)
                touch(item.buf_id)
            end
        end,
    })
end

---------------------------------------------------------------------------
-- Lines in buffers
---------------------------------------------------------------------------

--- Live grep restricted to the files open in buffers (`<leader>s/`).
function M.grep_open_files()
    last_launcher = M.grep_open_files
    geul.ui.picker({
        title = "Live Grep in Open Files",
        prompt = "Grep ❯ ",
        live = true,
        on_query = function(query)
            local items = {}
            if not query or query == "" then
                return items
            end
            local needle = query:lower()
            for _, id in ipairs(geul.buf.list()) do
                local p = geul.buf.path(id)
                if buffer_kind(id) == "normal" and not is_virtual_path(p) then
                    local total = geul.buf.line_count(id)
                    -- Read in batches so a full result list stops the scan early.
                    for start = 0, total - 1, 512 do
                        local lines = geul.buf.get_lines(id, start, math.min(total, start + 512))
                        for i, text in ipairs(lines) do
                            local byte = text:lower():find(needle, 1, true)
                            if byte then
                                local line = start + i - 1
                                local col = utf8.len(text, 1, byte - 1) or byte - 1
                                local preview = text:match("^%s*(.-)%s*$")
                                local after = utf8.offset(preview, 161)
                                if after then
                                    preview = preview:sub(1, after - 1)
                                end
                                items[#items + 1] = {
                                    id = string.format("%d:%d:%d", id, line, col),
                                    label = with_icon(string.format("%s:%d  %s", p, line + 1, preview), p),
                                    detail = string.format("L%d", line + 1),
                                    buf_id = id,
                                    path = p,
                                    line = line,
                                    col = col,
                                }
                                if #items == 400 then
                                    return items
                                end
                            end
                        end
                    end
                end
            end
            return items
        end,
        on_select = function(item)
            if item and item.buf_id then
                show_buffer(item.buf_id)
                geul.cursor.set(item.line, item.col)
            end
        end,
    })
end

function M.current_buffer_lines()
    last_launcher = M.current_buffer_lines
    local buf_id = geul.buf.current()
    local lines = geul.buf.get_lines(buf_id, 0, -1)
    local p = geul.buf.path(buf_id) or "[Current Buffer]"
    local items = {}
    for i, text in ipairs(lines) do
        items[#items + 1] = {
            id = tostring(i - 1),
            label = string.format("%4d  %s", i, text),
            buf_id = buf_id,
            line = i - 1,
            path = not is_virtual_path(p) and p ~= "[Current Buffer]" and p or nil,
        }
    end
    geul.ui.picker({
        title = "Current Buffer Fuzzy",
        prompt = "Line ❯ ",
        items = items,
        on_select = function(item)
            if item and item.line ~= nil then
                geul.cursor.set(item.line, 0)
            end
        end,
    })
end

function M.open_files_lines()
    last_launcher = M.open_files_lines
    local items = {}
    for _, id in ipairs(geul.buf.list()) do
        local p = geul.buf.path(id) or ("buf#" .. id)
        local lines = geul.buf.get_lines(id, 0, 400)
        for i, text in ipairs(lines) do
            if text ~= "" then
                items[#items + 1] = {
                    id = tostring(id) .. ":" .. tostring(i - 1),
                    label = with_icon(string.format("%s:%d  %s", p, i, (text:gsub("^%s+", ""))), p),
                    buf_id = id,
                    line = i - 1,
                    detail = "#" .. id,
                    path = not is_virtual_path(p) and p or nil,
                }
            end
        end
    end
    geul.ui.picker({
        title = "Search Open Buffers",
        prompt = "Open ❯ ",
        items = items,
        on_select = function(item)
            if not item then
                return
            end
            local bid, lnum = item.id:match("^(%d+):(%d+)$")
            if bid then
                show_buffer(tonumber(bid))
                geul.cursor.set(tonumber(lnum) or 0, 0)
            end
        end,
    })
end

---------------------------------------------------------------------------
-- Keymaps, commands, help
---------------------------------------------------------------------------

-- Runs a named command or `:Ex` command picked from a palette.
local function run_named(name)
    if not name or name == "" then
        return
    end
    if name:sub(1, 1) == ":" then
        geul.vim.feedkeys(name .. "<CR>")
    else
        geul.cmd.exec(name)
    end
end

function M.keymaps()
    last_launcher = M.keymaps
    local items = {}
    for _, mode in ipairs({ "n", "v", "V", "vb", "i", "R", "c", "/", "t", "pdf" }) do
        for _, e in ipairs(geul.keymap.list(mode) or {}) do
            items[#items + 1] = {
                id = mode .. " " .. e.lhs,
                label = string.format("%s  %-16s  %s", mode, e.lhs, (e.desc and e.desc ~= "") and e.desc or e.command),
                detail = e.source or "",
                command = e.command,
                mode = mode,
                preview_lines = {
                    "Mode:    " .. mode,
                    "Keymap:  " .. e.lhs,
                    "Command: " .. tostring(e.command),
                    "Desc:    " .. tostring(e.desc or ""),
                    "Source:  " .. tostring(e.source or ""),
                },
            }
        end
    end
    geul.ui.picker({
        title = "Keymaps (Enter runs Normal-mode maps)",
        prompt = "Keys ❯ ",
        items = items,
        on_select = function(item)
            if item and item.mode == "n" then
                run_named(item.command)
            end
        end,
    })
end

-- Command palette: every named command and `:Ex` command with its description
-- and (when bound) the Normal-mode key that triggers it.
function M.commands()
    last_launcher = M.commands
    local keys_for = {}
    for _, e in ipairs(geul.keymap.list("n") or {}) do
        if e.command and not keys_for[e.command] then
            keys_for[e.command] = e.lhs
        end
    end
    local items = {}
    for _, c in ipairs(geul.cmd.list() or {}) do
        local name = c.name or ""
        local internal = name:match("^__") ~= nil
        if not internal then
            local key = keys_for[name]
            local desc = (c.desc and c.desc ~= "") and c.desc or ""
            items[#items + 1] = {
                id = name,
                label = string.format("%-26s %s", name, desc),
                detail = key or "",
                command = name,
            }
        end
    end
    -- Anonymous Lua keymap callbacks only make sense with their key, so list them too.
    for _, e in ipairs(geul.keymap.list("n") or {}) do
        if e.command and e.command:match("^__") and e.desc and e.desc ~= "" then
            items[#items + 1] = {
                id = e.lhs,
                label = string.format("%-26s %s", e.desc, ""),
                detail = e.lhs,
                command = e.command,
            }
        end
    end
    table.sort(items, function(a, b)
        return a.label < b.label
    end)
    geul.ui.picker({
        title = "Commands (Enter runs)",
        prompt = "Cmd ❯ ",
        items = items,
        on_select = function(item)
            if item then
                run_named(item.command)
            end
        end,
    })
end

local function doc_dirs()
    local dirs, seen = {}, {}
    local function add(d)
        if d and d ~= "" then
            d = path.join(d, "doc")
            if not seen[d] and geul.host and geul.host.is_dir(d) then
                seen[d] = true
                dirs[#dirs + 1] = d
            end
        end
    end
    add(geul.config_dir and geul.config_dir())
    add(geul.runtime_dir and geul.runtime_dir())
    return dirs
end

--- Help topics and their sections from `runtime/doc` (`<leader>sh`).
function M.help()
    last_launcher = M.help
    local items, seen = {}, {}
    local book = icons.enabled() and (select(1, icons.kind("help")) .. " ") or ""
    for _, dir in ipairs(doc_dirs()) do
        local entries = geul.host.readdir(dir) or {}
        for _, e in ipairs(entries) do
            local topic = e.name:match("^(.+)%.md$")
            if topic and not seen[topic] then
                seen[topic] = true
                local text = geul.host.read(path.join(dir, e.name)) or ""
                local lines = {}
                for l in (text .. "\n"):gmatch("([^\r\n]*)\r?\n") do
                    lines[#lines + 1] = l
                end
                local title = lines[1]:match("^#%s+(.+)$") or topic
                items[#items + 1] = {
                    id = topic,
                    label = string.format("%s%-18s %s", book, topic, title),
                    topic = topic,
                    preview_lines = lines,
                }
                for i, l in ipairs(lines) do
                    local h = l:match("^##+%s+(.+)$")
                    if h then
                        local slice = {}
                        for j = i, math.min(#lines, i + 60) do
                            slice[#slice + 1] = lines[j]
                        end
                        items[#items + 1] = {
                            id = topic .. "#" .. i,
                            label = string.format("%s%-18s › %s", book, topic, h),
                            topic = topic .. "#" .. h,
                            preview_lines = slice,
                        }
                    end
                end
            end
        end
    end
    table.sort(items, function(a, b)
        return a.id < b.id
    end)
    geul.ui.picker({
        title = "Help",
        prompt = "Help ❯ ",
        items = items,
        on_select = function(item)
            if item then
                geul.cmd.exec("help.open", item.topic)
            end
        end,
    })
end

function M.oldfiles_picker()
    last_launcher = M.oldfiles_picker
    local items = {}
    for _, abs in ipairs(load_oldfiles()) do
        local shown = is_remote() and abs or display_path(abs)
        items[#items + 1] = { id = abs, label = with_icon(shown, abs), path = shown }
    end
    geul.ui.picker({
        title = "Recent Files",
        prompt = "Recent ❯ ",
        items = items,
        on_select = function(item)
            if item and item.path then
                geul.buf.open(item.path)
            end
        end,
    })
end

function M.resume()
    if last_launcher then
        last_launcher()
    else
        geul.notify("Picker: nothing to resume")
    end
end

local function lsp_call(name, ...)
    local ok, lsp = pcall(require, "geul.lsp")
    if ok and lsp[name] then
        return lsp[name](...)
    end
    geul.notify("Picker: geul.lsp is not loaded", "warn")
end

-- Every picker in one list (telescope's `builtin`), `<leader>ss`.
M.builtin_list = {
    { "Find files", "<leader>sf", function() M.find_files() end },
    { "Live grep", "<leader>sg", function() M.live_grep() end },
    { "Grep word under cursor", "<leader>sw", function() M.grep_word() end },
    { "Buffers, terminals & PDFs", "<leader><leader>", function() M.buffers() end },
    { "Recent files", "<leader>s.", function() M.oldfiles_picker() end },
    { "Fuzzy search this buffer", "<leader>/", function() M.current_buffer_lines() end },
    { "Live grep in open files", "<leader>s/", function() M.grep_open_files() end },
    { "Help topics", "<leader>sh", function() M.help() end },
    { "Keymaps", "<leader>sk", function() M.keymaps() end },
    { "Commands", "<leader>sc", function() M.commands() end },
    { "Diagnostics (workspace)", "<leader>sd", function() lsp_call("diagnostics_picker", true) end },
    { "LSP document symbols", "<leader>ds", function() lsp_call("document_symbols") end },
    { "LSP workspace symbols", "<leader>sS", function() lsp_call("workspace_symbols") end },
    { "Resume last picker", "<leader>sr", function() M.resume() end },
    { "Themes (live preview)", "<leader>st", function() require("geul.colorscheme").pick() end },
}

function M.builtin()
    local items = {}
    for i, b in ipairs(M.builtin_list) do
        items[#items + 1] = { id = tostring(i), label = b[1], detail = b[2], index = i }
    end
    geul.ui.picker({
        title = "Pickers",
        prompt = "Pick ❯ ",
        items = items,
        on_select = function(item)
            local b = item and M.builtin_list[item.index]
            if b then
                b[3]()
            end
        end,
    })
end

function M.setup()
    geul.off("geul.picker")
    geul.on("BufRead", function(ev)
        if ev and ev.buffer then
            local kind = buffer_kind(ev.buffer)
            if kind == "normal" then
                record_oldfile(geul.buf.path(ev.buffer))
            end
            touch(ev.buffer)
        end
    end, { group = "geul.picker" })
    geul.on("PaneFocusChanged", function()
        touch(geul.buf.current())
    end, { group = "geul.picker" })
    geul.on("CursorMoved", function(ev)
        if ev and ev.buffer and P.seen[ev.buffer] ~= P.tick then
            touch(ev.buffer)
        end
    end, { group = "geul.picker" })
    geul.on("BufDelete", function(ev)
        if ev and ev.buffer then
            P.seen[ev.buffer] = nil
        end
    end, { group = "geul.picker" })

    for _, id in ipairs(geul.buf.list()) do
        if buffer_kind(id) == "normal" then
            record_oldfile(geul.buf.path(id))
        end
    end

    geul.cmd.ex("FindFiles", function() M.find_files() end, { desc = "Fuzzy find workspace files" })
    geul.cmd.ex("LiveGrep", function(args) M.live_grep(args) end, { desc = "Live grep workspace" })
    geul.cmd.ex("Buffers", function() M.buffers() end, { desc = "Pick buffers, terminals, and PDFs" })
    geul.cmd.ex("Commands", function() M.commands() end, { desc = "Command palette" })
    geul.cmd.ex("Keymaps", function() M.keymaps() end, { desc = "Search keymaps" })
    geul.cmd.ex("HelpTopics", function() M.help() end, { desc = "Search help topics" })
    geul.cmd.ex("Pickers", function() M.builtin() end, { desc = "List every picker" })

    local map = geul.keymap.set
    map("n", "<leader>sf", function() M.find_files() end, { desc = "Search files" })
    map("n", "<leader>sg", function() M.live_grep() end, { desc = "Search by grep" })
    map("n", "<leader>sw", function() M.grep_word() end, { desc = "Search current word" })
    map("n", "<leader>s.", function() M.oldfiles_picker() end, { desc = "Search recent files" })
    map("n", "<leader>sr", function() M.resume() end, { desc = "Search resume" })
    map("n", "<leader>sh", function() M.help() end, { desc = "Search help" })
    map("n", "<leader>sk", function() M.keymaps() end, { desc = "Search keymaps" })
    map("n", "<leader>sc", function() M.commands() end, { desc = "Command palette" })
    map("n", "<leader>ss", function() M.builtin() end, { desc = "Search select picker" })
    map("n", "<leader><leader>", function() M.buffers() end, { desc = "Find buffers, terminals, PDFs" })
    map("n", "<leader>/", function() M.current_buffer_lines() end, { desc = "Fuzzy search this buffer" })
    map("n", "<leader>s/", function() M.grep_open_files() end, { desc = "Search in open files" })
end

return M
