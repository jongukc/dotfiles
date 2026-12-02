-- Oil-style editable directory buffer (`<leader>e`, `:Oil [dir]`, `-` in any Oil
-- buffer). Each line is a hidden entry id plus the file name; permissions, size,
-- modification time, and a file-type icon are drawn in front of the name as
-- decorations, so the name is the only text you edit. Rename a line, `dd` to
-- delete, add a line (`name` or `dir/`) to create, then `:w` applies everything
-- through `geul.fs` (the workspace backend) without a confirmation prompt.

local path = require("geul.path")
local icons = require("geul.icons")

local M = {}

M.show_hidden = true
-- Columns drawn before each name, in this order (`icon` sits next to the name).
M.columns = { "permissions", "size", "mtime", "icon" }

-- Per-buffer state survives `:reload` (module tables are rebuilt; `geul` is not):
-- { dir = string, entries = { ["/001"] = { name, is_dir, size, mode, modified } } }
geul._oil_state = geul._oil_state or {}
local oil_state = geul._oil_state

local NS = "oil"

-- Directories use `/` separators; drive roots stay `C:/` (a bare `C:` would mean
-- "the current directory on drive C" on Windows) and UNC roots `//server/share`.
local function normalize_dir(dir)
    if not dir or dir == "" or dir == "." then
        return "."
    end
    return path.normalize(dir)
end

local function join_path(dir, name)
    dir = normalize_dir(dir)
    if dir == "." then
        return name
    end
    return path.join(dir, name)
end

local function parent_dir(dir)
    dir = normalize_dir(dir)
    if dir == "." then
        return path.dirname(geul.fs.cwd())
    end
    return path.dirname(dir)
end

-- `drwxr-xr-x` split into colored runs; `nil` when the backend reports no mode
-- (Windows has no Unix permission bits).
local PERM_BITS = {
    { 0x100, "r" }, { 0x080, "w" }, { 0x040, "x" },
    { 0x020, "r" }, { 0x010, "w" }, { 0x008, "x" },
    { 0x004, "r" }, { 0x002, "w" }, { 0x001, "x" },
}
local PERM_GROUP = { r = "OilPermRead", w = "OilPermWrite", x = "OilPermExec", ["-"] = "OilPermNone" }

local function permission_runs(mode, is_dir)
    if not mode then
        return nil
    end
    local runs = { { is_dir and "d" or "-", is_dir and "OilPermType" or "OilPermNone" } }
    for _, b in ipairs(PERM_BITS) do
        local ch = ((mode & b[1]) ~= 0) and b[2] or "-"
        local group = PERM_GROUP[ch]
        local last = runs[#runs]
        if last[2] == group then
            last[1] = last[1] .. ch
        else
            runs[#runs + 1] = { ch, group }
        end
    end
    return runs
end

--- Human-readable size like oil.nvim: `512`, `4.2k`, `37k`, `1.3M`, `12G`.
function M.format_size(sz, is_dir)
    if is_dir or not sz then
        return "-"
    end
    local units = { "", "k", "M", "G", "T" }
    local v, u = sz, 1
    while v >= 1000 and u < #units do
        v = v / 1024
        u = u + 1
    end
    if u == 1 then
        return tostring(sz)
    elseif v < 10 then
        return string.format("%.1f%s", v, units[u])
    end
    return string.format("%d%s", math.floor(v + 0.5), units[u])
end

local MONTHS = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }

--- `Dec 01 14:03` for this year, `Mar 14  2023` for older files.
function M.format_mtime(t)
    if not t then
        return ""
    end
    local month = MONTHS[tonumber(os.date("%m", t))]
    if os.date("%Y", t) == os.date("%Y") then
        return month .. os.date(" %d %H:%M", t)
    end
    return month .. os.date(" %d  %Y", t)
end

local function parse_line_entry(line)
    local id_key, rest = line:match("^(/%d+)%s(.*)$")
    if id_key then
        rest = (rest or ""):gsub("^%s+", ""):gsub("%s+$", "")
        return id_key, rest
    end
    local clean = line:gsub("^%s+", ""):gsub("%s+$", "")
    if clean == "" then
        return nil, nil
    end
    return nil, clean
end

local function pad_left(s, w)
    return string.rep(" ", math.max(0, w - utf8.len(s))) .. s
end

local function pad_right(s, w)
    return s .. string.rep(" ", math.max(0, w - (utf8.len(s) or #s)))
end

-- Draws the columns for every line. Cheap enough to redo on each edit, which
-- keeps the columns attached to the right names while lines are moved around.
local function render_decorations(buf_id)
    local st = oil_state[buf_id]
    if not st then
        return
    end
    local entries = st.entries
    geul.extmark.clear(NS, buf_id)

    local has_perm = false
    local size_w, mtime_w = 1, 0
    for _, meta in pairs(entries) do
        has_perm = has_perm or meta.mode ~= nil
        size_w = math.max(size_w, #M.format_size(meta.size, meta.is_dir))
        local mtime = M.format_mtime(meta.modified)
        mtime_w = math.max(mtime_w, utf8.len(mtime) or #mtime)
    end

    geul.extmark.add_virtual_line(NS, 0, "  " .. select(1, icons.kind("oil")) .. " " .. st.display_dir, "OilDir", true, buf_id)

    local lines = geul.buf.get_lines(buf_id, 0, -1)
    for idx, line in ipairs(lines) do
        local line0 = idx - 1
        local base = geul.buf.line_start_byte(buf_id, line0)
        local id_key, name = parse_line_entry(line)
        local meta = id_key and entries[id_key] or nil
        local name_start = base
        if id_key then
            name_start = base + #id_key + 1
            geul.extmark.add_conceal(NS, base, name_start, "", nil, buf_id)
        end
        if name and name ~= "" then
            local is_dir = (meta and meta.is_dir) or name:sub(-1) == "/"
            local function vt(text, group)
                geul.extmark.add_virtual_text(NS, name_start, text, group, false, buf_id)
            end
            for _, col in ipairs(M.columns) do
                if col == "permissions" and has_perm then
                    local runs = meta and permission_runs(meta.mode, is_dir)
                    if runs then
                        for _, r in ipairs(runs) do
                            vt(r[1], r[2])
                        end
                    else
                        vt("          ", "OilMeta")
                    end
                    vt("  ", "OilMeta")
                elseif col == "size" then
                    vt(pad_left(meta and M.format_size(meta.size, is_dir) or "", size_w) .. "  ", "OilSize")
                elseif col == "mtime" and mtime_w > 0 then
                    vt(pad_right(meta and M.format_mtime(meta.modified) or "", mtime_w) .. "  ", "OilMtime")
                elseif col == "icon" then
                    local glyph, group = icons.get(name, is_dir)
                    vt(glyph .. " ", group)
                end
            end
            local group = is_dir and "OilDir" or (name:sub(1, 1) == "." and "OilHidden" or "OilFile")
            geul.extmark.add_span(NS, name_start, base + #line, group, 80, buf_id)
        end
    end
end

local function populate_oil_buffer(buf_id, dir, focus_name)
    dir = normalize_dir(dir)
    local entries, err = geul.fs.list_dir(dir)
    if not entries then
        geul.notify("Oil error: " .. tostring(err), "error")
        return false
    end

    local lines = {}
    local map = {}
    local id_width = math.max(3, #tostring(#entries))
    local id_format = "/%0" .. id_width .. "d"
    local seq = 0
    local focus_line = 0
    for _, e in ipairs(entries) do
        if M.show_hidden or e.name:sub(1, 1) ~= "." then
            seq = seq + 1
            local id_key = string.format(id_format, seq)
            local display_name = e.is_dir and (e.name .. "/") or e.name
            lines[#lines + 1] = id_key .. " " .. display_name
            map[id_key] = {
                name = e.name,
                is_dir = e.is_dir,
                size = e.size or 0,
                mode = e.mode,
                modified = e.modified,
            }
            if focus_name and e.name == focus_name then
                focus_line = #lines - 1
            end
        end
    end

    local display_dir = dir
    if dir == "." then
        display_dir = path.normalize(geul.fs.cwd() or ".")
    end
    oil_state[buf_id] = { dir = dir, entries = map, display_dir = display_dir }
    geul.buf.set_text(buf_id, table.concat(lines, "\n"))
    geul.buf.mark_saved(buf_id)
    render_decorations(buf_id)
    if #lines > 0 then
        local id_key = parse_line_entry(lines[focus_line + 1])
        geul.cursor.set(focus_line, #id_key + 1, buf_id)
    end
    return true
end

function M.apply_changes(buf_id)
    local st = oil_state[buf_id]
    if not st then
        return
    end
    local dir = st.dir
    local old_entries = st.entries
    local lines = geul.buf.get_lines(buf_id, 0, -1)

    local seen_ids = {}
    local renames = {}
    local creates = {}

    for _, line in ipairs(lines) do
        local id_key, name = parse_line_entry(line)
        if id_key and old_entries[id_key] and not seen_ids[id_key] then
            seen_ids[id_key] = true
            local orig = old_entries[id_key]
            local target_name = name:gsub("/+$", "")
            if target_name ~= "" and target_name ~= orig.name then
                renames[#renames + 1] = {
                    from = join_path(dir, orig.name),
                    to = join_path(dir, target_name),
                }
            end
        elseif name and name ~= "" then
            local is_dir = name:sub(-1) == "/"
            local clean_name = name:gsub("/+$", "")
            if clean_name ~= "" then
                creates[#creates + 1] = {
                    path = join_path(dir, clean_name),
                    is_dir = is_dir,
                }
            end
        end
    end

    local deletes = {}
    for id_key, orig in pairs(old_entries) do
        if not seen_ids[id_key] then
            deletes[#deletes + 1] = join_path(dir, orig.name)
        end
    end

    local ops = 0
    local had_failure = false
    local function report_failure(message, level)
        had_failure = true
        geul.notify(message, level)
    end
    for _, p in ipairs(deletes) do
        local ok, err = geul.fs.remove(p)
        if not ok then
            report_failure("Oil remove failed: " .. tostring(err), "error")
        else
            ops = ops + 1
        end
    end

    -- A directory listing also sees dangling symlinks, which `exists` can miss.
    local listings = {}
    local function listed(p)
        local parent = path.dirname(p)
        if not listings[parent] then
            local names = {}
            for _, entry in ipairs(geul.fs.list_dir(parent) or {}) do
                names[entry.name] = true
            end
            listings[parent] = names
        end
        return listings[parent][path.basename(p)]
    end
    local function remember(p, present)
        local names = listings[path.dirname(p)]
        if names then
            names[path.basename(p)] = present
        end
    end
    local function exists(p)
        return geul.fs.exists(p) or listed(p)
    end

    local pending, destinations = {}, {}
    for _, r in ipairs(renames) do
        pending[r.from] = r
        destinations[r.to] = true
    end
    for _, c in ipairs(creates) do
        destinations[c.path] = true
    end

    local function move(from, to)
        if exists(to) then
            report_failure("Oil rename skipped: " .. to .. " already exists (source: " .. from .. ")", "warn")
            return false
        end
        local ok, err = geul.fs.rename(from, to)
        if not ok then
            report_failure("Oil rename failed: " .. from .. " -> " .. to .. ": " .. tostring(err), "error")
            return false
        end
        remember(from, nil)
        remember(to, true)
        return true
    end

    local next_temp = 0
    local function stage(r)
        local temp
        repeat
            next_temp = next_temp + 1
            temp = join_path(dir, ".geul-oil-tmp-" .. next_temp)
        until not destinations[temp] and not exists(temp)
        if move(r.from, temp) then
            r.temp = temp
        end
    end

    -- Free destinations first. A cycle needs one temporary path before any
    -- of its destinations can be freed.
    local function rename(r)
        if r.visiting then
            stage(r)
            return
        end
        r.visiting = true
        local blocker = pending[r.to]
        if blocker then
            rename(blocker)
        elseif r.from:lower() == r.to:lower() and geul.fs.exists(r.to) and not listed(r.to) then
            -- A case-only rename on a case-insensitive filesystem.
            stage(r)
        end
        if move(r.temp or r.from, r.to) then
            ops = ops + 1
        elseif r.temp then
            move(r.temp, r.from)
        end
        pending[r.from] = nil
    end
    for _, r in ipairs(renames) do
        if pending[r.from] then
            rename(r)
        end
    end

    for _, c in ipairs(creates) do
        if exists(c.path) then
            report_failure("Oil create skipped: " .. c.path .. " already exists", "warn")
        else
            local ok, err
            if c.is_dir then
                ok, err = geul.fs.mkdir(c.path)
            else
                ok, err = geul.fs.write(c.path, "")
            end
            if not ok then
                report_failure("Oil create failed: " .. tostring(err), "error")
            else
                remember(c.path, true)
                ops = ops + 1
            end
        end
    end

    if populate_oil_buffer(buf_id, dir) and not had_failure then
        geul.notify(string.format("Oil: applied %d change(s) in %s", ops, dir))
    end
end

-- Whether a pane other than the focused one shows `buf`. Each pane browses
-- with its own Oil buffer, so panes never change each other's listing.
local function shown_elsewhere(buf)
    local here = geul.pane.current()
    for _, p in ipairs(geul.pane.list()) do
        if p.id ~= here and p.kind == "editor" and p.buffer == buf then
            return true
        end
    end
    return false
end

local attach_keys

-- The Oil buffer the focused pane should list `dir` in: `buf_id` itself, or a
-- new one when another pane shows `buf_id` too (after a split).
local function own_buffer(buf_id, dir)
    if not shown_elsewhere(buf_id) then
        return buf_id
    end
    local fresh = geul.buf.create_virtual("oil", "oil://" .. dir, "", { filetype = "oil" })
    attach_keys(fresh)
    return fresh
end

local function entry_at_cursor(buf_id)
    local st = oil_state[buf_id]
    if not st then
        return nil
    end
    local cur = geul.cursor.get(buf_id)
    if not cur then
        return nil
    end
    local line = geul.buf.get_lines(buf_id, cur.line, cur.line + 1)[1] or ""
    local id_key, name = parse_line_entry(line)
    if not name or name == "" then
        return nil
    end
    local is_dir = name:sub(-1) == "/"
    local clean = name:gsub("/+$", "")
    if id_key and st.entries[id_key] then
        is_dir = st.entries[id_key].is_dir
    end
    return { name = clean, is_dir = is_dir, path = join_path(st.dir, clean) }
end

function M.select_current(buf_id)
    local e = entry_at_cursor(buf_id)
    if not e then
        return
    end
    if e.is_dir then
        populate_oil_buffer(own_buffer(buf_id, e.path), e.path)
    elseif e.path:lower():match("%.pdf$") then
        require("geul.pdfium").open(e.path, { split = "vertical", focus = true })
    else
        geul.buf.open(e.path)
    end
end

function M.go_parent(buf_id)
    local st = oil_state[buf_id]
    if not st then
        return
    end
    local from = st.dir == "." and path.basename(geul.fs.cwd()) or path.basename(st.dir)
    local parent = parent_dir(st.dir)
    populate_oil_buffer(own_buffer(buf_id, parent), parent, from)
end

--- The directory shown in an Oil buffer (`nil` for other buffers).
function M.current_dir(buf_id)
    local st = oil_state[(buf_id == nil or buf_id == 0) and geul.buf.current() or buf_id]
    return st and st.dir or nil
end

local HELP = {
    "<CR>   open file / enter directory",
    "-      parent directory",
    "g.     toggle hidden files",
    "g?     this help",
    ":w     apply renames, deletes, and new entries",
    "",
    "Edit names in place; `dd` deletes, a new line creates",
    "(end it with / for a directory).",
}

local function find_reusable_buffer()
    for _, id in ipairs(geul.buf.list()) do
        if oil_state[id] and geul.buf.kind(id) == "virtual:oil" and not geul.buf.is_modified(id)
            and not shown_elsewhere(id)
        then
            return id
        end
    end
    return nil
end


function M.open(dir)
    local focus_name = nil
    if not dir or dir == "" then
        local cur_path = geul.buf.path(0)
        if cur_path and not cur_path:match("^%w+://") then
            dir = path.dirname(cur_path)
            focus_name = path.basename(cur_path)
        elseif oil_state[geul.buf.current()] then
            dir = parent_dir(oil_state[geul.buf.current()].dir)
        else
            dir = "."
        end
    end
    dir = normalize_dir(dir)
    -- If Oil is opened while focused on a PDF or terminal pane, focus an
    -- existing editor pane (or split vertically if none exists).
    local cur_pane = geul.pane.current()
    for _, p in ipairs(geul.pane.list()) do
        if p.id == cur_pane and p.kind ~= "editor" then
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
    local buf_id = find_reusable_buffer()
    if buf_id then
        geul.buf.set_active(buf_id)
    else
        buf_id = geul.buf.create_virtual("oil", "oil://" .. dir, "", { filetype = "oil" })
    end
    if not populate_oil_buffer(buf_id, dir, focus_name) then
        return nil
    end
    attach_keys(buf_id)
    return buf_id
end

-- Buffer-local Oil keys.
attach_keys = function(buf_id)
    geul.keymap.set("n", "<CR>", function()
        M.select_current(buf_id)
    end, { buffer = buf_id, desc = "Oil: open entry" })

    geul.keymap.set("n", "-", function()
        M.go_parent(buf_id)
    end, { buffer = buf_id, desc = "Oil: parent directory" })

    geul.keymap.set("n", "g.", function()
        M.show_hidden = not M.show_hidden
        populate_oil_buffer(buf_id, oil_state[buf_id].dir)
    end, { buffer = buf_id, desc = "Oil: toggle hidden files" })

    geul.keymap.set("n", "g?", function()
        geul.ui.float({ title = "Oil", lines = HELP, max_width = 60, max_height = 12 })
    end, { buffer = buf_id, desc = "Oil: help" })
end

function M.setup()
    geul.off("geul.oil")
    geul.on("BufWriteCmd", function(ev)
        if ev and ev.buffer and oil_state[ev.buffer] then
            M.apply_changes(ev.buffer)
        end
    end, { group = "geul.oil" })

    -- Keep columns glued to their names while lines are edited, moved, or deleted.
    geul.on("TextChanged", function(ev)
        if ev and ev.buffer and oil_state[ev.buffer] then
            render_decorations(ev.buffer)
        end
    end, { group = "geul.oil" })

    geul.on("BufDelete", function(ev)
        if ev and ev.buffer then
            oil_state[ev.buffer] = nil
        end
    end, { group = "geul.oil" })

    geul.cmd.ex("Oil", function(args)
        local dir = (args and args ~= "") and args or nil
        M.open(dir)
    end, { desc = "Open Oil directory editor" })

    geul.keymap.set("n", "<leader>e", function()
        M.open()
    end, { desc = "File explorer (Oil)" })

    -- Oil buffers that outlived a `:reload` get their decorations back.
    for id in pairs(oil_state) do
        local ok = pcall(render_decorations, id)
        if not ok then
            oil_state[id] = nil
        end
    end
end

return M
