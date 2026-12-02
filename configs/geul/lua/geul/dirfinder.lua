-- Fuzzy directory finder for the workspace switcher (`Ctrl+Shift+O`).
--
-- Typing a *place* turns the picker into a directory search, in the spirit of
-- electrovim's start picker:
--
--   ~/pa/kvg        directories under the deepest existing prefix (`~`), fuzzy
--                   matched across levels -> ~/papers/kvguard-paper
--   /srv/www  C:\Users\me\code   absolute paths (drive letters on Windows)
--   mundo:co/geul   the same on an SSH host, listed in the background over ssh
--
-- Anything else filters recent workspaces and SSH hosts. Enter switches the
-- workspace, Tab / Ctrl+E completes the selected directory into the prompt so
-- you can keep narrowing. Hidden directories are searched once the pattern
-- names one (`~/.con`).

local M = {}

-- Scan limits per root (breadth first): a keystroke never waits more than
-- `budget_ms`, and huge trees are cut at `max` entries.
M.scan = { depth = 4, max = 20000, budget_ms = 250 }
-- Rows shown for a directory search.
M.limit = 60
-- Seconds a local listing stays cached (remote listings: until the picker is reopened).
M.local_ttl = 30

local local_cache = {} -- "<root>|<hidden>" -> { paths, complete, at }
local remote_cache = {} -- "<host>|<root>|<hidden>" -> { paths, complete, pending, error }
local remote_known = {} -- host -> set of directories seen in listings

-- The UI exposes the new picker ID when opening and only the overlay kind
-- afterward. Track replacements through its single picker entry point.
local function track_pickers()
    if not geul._dirfinder_picker then
        local tracker = {}
        local open = geul.ui.picker
        geul.ui.picker = function(spec)
            local opening = {}
            tracker.active = opening
            local id = open(spec)
            opening.id = id
            return id
        end
        geul._dirfinder_picker = tracker
    end
end

local function norm(p)
    return ((p or ""):gsub("\\", "/"):gsub("/+", "/"))
end

local function home()
    return norm(geul.home_dir() or "")
end

local function expand(p)
    if p == "~" then
        return home()
    end
    if p:sub(1, 2) == "~/" then
        return home() .. p:sub(2)
    end
    return p
end

local function is_local_dir(p)
    return geul.host.is_dir(expand(p))
end

local function join(root, rel)
    if rel == nil or rel == "" then
        return root
    end
    if root:sub(-1) == "/" then
        return root .. rel
    end
    return root .. "/" .. rel
end

local function shell_quote(s)
    return "'" .. s:gsub("'", "'\\''") .. "'"
end

local function ulen(s)
    return utf8.len(s) or #s
end

local function folder_icon()
    local ok, icons = pcall(require, "geul.icons")
    if ok then
        return icons.prefix("folder", true)
    end
    return ""
end

local function kind_icon(kind)
    local ok, icons = pcall(require, "geul.icons")
    if ok then
        local g = icons.kind(kind)
        return (g and g ~= "") and (g .. " ") or ""
    end
    return ""
end

--- Splits a typed local path into the deepest existing directory (`root`, as
--- typed) and the rest (`pattern`), e.g. "~/pa/kvg" -> "~", "pa/kvg".
function M.split_local(typed, is_dir)
    is_dir = is_dir or is_local_dir
    local t = norm(typed)
    local drive = t:match("^%a:") and (t:sub(1, 2) .. "/") or nil
    local function prefix(i) -- t up to (not including) the "/" at byte i
        if i == 1 then
            return "/"
        end
        if drive and i == 3 then
            return drive
        end
        return t:sub(1, i - 1)
    end
    if #t > 1 and t:sub(-1) == "/" and is_dir(prefix(#t)) then
        return prefix(#t), ""
    end
    local slashes = {}
    for i = 1, #t do
        if t:sub(i, i) == "/" then
            slashes[#slashes + 1] = i
        end
    end
    for k = #slashes, 1, -1 do
        local i = slashes[k]
        local root = prefix(i)
        if is_dir(root) then
            return root, t:sub(i + 1)
        end
    end
    if drive then
        return drive, t:sub(4)
    end
    if t:sub(1, 1) == "~" then
        return "~", (t:gsub("^~/?", ""))
    end
    return "/", (t:gsub("^/+", ""))
end

--- Remote counterpart: checking each prefix would cost an ssh round trip, so the
--- deepest prefix an earlier listing showed is used, else `~` or the dir part.
function M.split_remote(host, typed)
    local t = norm(typed)
    if t:sub(1, 1) ~= "~" and t:sub(1, 1) ~= "/" then
        t = "~/" .. t
    end
    if t == "~" or t == "~/" then
        return "~", ""
    end
    local known = remote_known[host] or {}
    if #t > 1 and t:sub(-1) == "/" and known[t:sub(1, -2)] then
        return t:sub(1, -2), ""
    end
    for i = #t, 2, -1 do
        if t:sub(i, i) == "/" then
            local root = t:sub(1, i - 1)
            if root ~= "~" and known[root] then
                return root, t:sub(i + 1)
            end
        end
    end
    if t:sub(1, 2) == "~/" then
        return "~", t:sub(3)
    end
    local i = t:match("^.*()/")
    if i == 1 then
        return "/", t:sub(2)
    end
    return t:sub(1, i - 1), t:sub(i + 1)
end

--- The query as a place: `{ host = nil|"name", typed = "..." }`, or nil for a
--- plain filter.
function M.parse_place(query)
    local q = (query or ""):match("^%s*(.-)%s*$")
    if q == "" then
        return nil
    end
    if q:match("^%a:[\\/]") or (q:match("^%a:$") and geul.platform().os == "windows") then
        q = norm(q)
        return { typed = (#q == 2) and (q .. "/") or q }
    end
    if q:sub(1, 1) == "~" or q:sub(1, 1) == "/" then
        return { typed = q }
    end
    local host, rest = q:match("^([%w][%w_%.%-]*):(.*)$")
    if host then
        rest = rest:match("^%s*(.-)%s*$")
        return { host = host, typed = (rest == "") and "~" or rest }
    end
    return nil
end

local function local_listing(root, hidden)
    local key = root .. "|" .. tostring(hidden)
    local hit = local_cache[key]
    if hit and os.time() - hit.at <= M.local_ttl then
        return hit
    end
    local scan = geul.host.scan_dirs(expand(root), {
        depth = M.scan.depth,
        max = M.scan.max,
        budget_ms = M.scan.budget_ms,
        hidden = hidden,
    })
    hit = { paths = scan.paths or {}, complete = scan.complete, at = os.time() }
    local_cache[key] = hit
    return hit
end

-- Same limits as the local scan; inline for `sh -c` (no single quotes inside).
local function remote_list_command(hidden)
    return table.concat({
        'd=$1; case $d in "~") d=$HOME ;; "~/"*) d=$HOME/${d#??} ;; esac',
        'cd "$d" 2>/dev/null || exit 0',
        'T=; command -v timeout >/dev/null 2>&1 && T="timeout 5"',
        '$T find . -mindepth 1 -maxdepth 4 '
            .. (hidden and '' or '-name ".*" -prune -o ')
            .. '-name node_modules -prune -o -name __pycache__ -prune -o -name venv -prune'
            .. ' -o -name site-packages -prune -o -name target -prune -o -type d -print 2>/dev/null | head -n 20000',
    }, "; ")
end

local function remote_listing(host, root, hidden, picker_id)
    local key = host .. "|" .. root .. "|" .. tostring(hidden)
    local hit = remote_cache[key]
    if hit then
        hit.picker_id = picker_id or hit.picker_id
        return hit
    end
    hit = { paths = {}, complete = false, pending = true, picker_id = picker_id }
    remote_cache[key] = hit
    local cmd = "sh -c " .. shell_quote(remote_list_command(hidden)) .. " sh " .. shell_quote(root)
    local id, err = geul.host.spawn("ssh", {
        "-o", "BatchMode=yes",
        "-o", "ConnectTimeout=5",
        host,
        cmd,
    }, {
        on_exit = function(res)
            hit.pending = false
            local paths = {}
            for line in (res.stdout or ""):gmatch("[^\r\n]+") do
                local p = line:gsub("^%./", "")
                if p ~= "" and p ~= "." then
                    paths[#paths + 1] = p
                end
            end
            hit.paths = paths
            hit.complete = #paths < 20000
            if #paths == 0 and (res.status or 0) ~= 0 then
                hit.error = (res.stderr or ""):match("[^\r\n]+") or ("ssh exited " .. tostring(res.status))
            end
            local known = remote_known[host] or {}
            for _, p in ipairs(paths) do
                known[join(root, p)] = true
            end
            remote_known[host] = known
            local tracker = geul._dirfinder_picker
            local active = tracker and tracker.active
            if hit.picker_id and active and active.id == hit.picker_id and geul.ui.is_open() == "picker" then
                geul.ui.picker_refresh()
            end
        end,
    })
    if not id then
        hit.pending = false
        hit.error = err or "could not start ssh"
    end
    return hit
end

--- Ranked directory rows for a place query.
function M.place_items(place, picker_id)
    local host = place.host
    local root, pattern
    if host then
        root, pattern = M.split_remote(host, place.typed)
    else
        root, pattern = M.split_local(place.typed)
    end
    local hidden = pattern:match("^%.") ~= nil or pattern:match("/%.") ~= nil
    local listing = host and remote_listing(host, root, hidden, picker_id) or local_listing(root, hidden)

    local rows = {}
    local icon = folder_icon()
    local function display(rel)
        local p = join(root, rel)
        return host and (host .. ":" .. p) or p
    end
    local function add(rel, indices)
        local shown = display(rel)
        local positions
        if indices and #indices > 0 then
            local offset = ulen(icon) + ulen(display(""))
            if root:sub(-1) ~= "/" then
                offset = offset + 1 -- the "/" join() inserts before `rel`
            end
            positions = {}
            for _, i in ipairs(indices) do
                positions[#positions + 1] = offset + i
            end
        end
        rows[#rows + 1] = {
            id = shown,
            label = icon .. shown,
            detail = host and "ssh" or "dir",
            positions = positions,
            value = host and shown or expand(join(root, rel)),
            complete = shown .. "/",
        }
    end

    if pattern == "" then
        local children = {}
        for _, p in ipairs(listing.paths) do
            if not p:find("/", 1, true) then
                children[#children + 1] = p
            end
        end
        table.sort(children, function(a, b)
            return a:lower() < b:lower()
        end)
        for i = 1, math.min(#children, M.limit) do
            add(children[i])
        end
    else
        for _, m in ipairs(geul.search.fuzzy_filter(pattern, listing.paths, M.limit) or {}) do
            add(listing.paths[m.index], m.indices)
        end
    end

    local status
    if listing.pending then
        status = "listing directories on " .. host .. "…"
    elseif listing.error then
        status = host .. ": " .. listing.error .. " (Enter opens what is typed)"
    elseif not listing.complete then
        status = "searched the first " .. #listing.paths .. " directories under " .. display("")
    end
    if status then
        table.insert(rows, 1, { id = "#status", label = status, detail = "", kind = "status" })
    end

    -- Enter on what is typed when nothing (else) fits: an existing local dir, or any host path.
    local typed_target = host and (host .. ":" .. norm(place.typed)) or expand(norm(place.typed))
    local typed_ok = host ~= nil or is_local_dir(norm(place.typed))
    if typed_ok and #rows == (status and 1 or 0) then
        rows[#rows + 1] = {
            id = "#typed",
            label = icon .. (host and typed_target or norm(place.typed)),
            detail = "open",
            value = typed_target,
            complete = (host and typed_target or norm(place.typed)) .. "/",
        }
    end
    return rows
end

--- Rows for a plain query: recent workspaces, SSH hosts, the native dialog, and a hint.
function M.base_items(query, recent, hosts)
    local rows = {}
    local seen = {}
    for _, ws in ipairs(recent or {}) do
        if not seen[ws] then
            seen[ws] = true
            local is_ssh = ws:match("^[%w][%w_%.%-]*:.+$") ~= nil and not ws:match("^%a:[\\/]")
            rows[#rows + 1] = {
                id = ws,
                label = (is_ssh and kind_icon("ssh") or folder_icon()) .. ws,
                detail = is_ssh and "recent · ssh" or "recent",
                value = ws,
                complete = is_ssh and (ws .. "/") or nil,
            }
        end
    end
    for _, host in ipairs(hosts or {}) do
        local target = host .. ":~"
        if not seen[target] then
            seen[target] = true
            rows[#rows + 1] = {
                id = target,
                label = kind_icon("ssh") .. target,
                detail = "ssh config",
                value = target,
                complete = host .. ":",
            }
        end
    end
    rows[#rows + 1] = {
        id = "#dialog",
        label = folder_icon() .. "Browse for a folder…",
        detail = "dialog",
        kind = "dialog",
    }

    local q = (query or ""):match("^%s*(.-)%s*$")
    if q == "" then
        table.insert(rows, 1, {
            id = "#hint",
            label = "Type ~/…, /…, C:\\… or host:dir to search folders · Tab completes",
            detail = "",
            kind = "status",
        })
        return rows
    end
    local labels = {}
    for i, r in ipairs(rows) do
        labels[i] = r.label
    end
    local out = {}
    for _, m in ipairs(geul.search.fuzzy_filter(q, labels, 200) or {}) do
        local r = rows[m.index]
        r.positions = m.indices
        out[#out + 1] = r
    end
    return out
end

--- Opens the folder finder. `opts.recent` / `opts.hosts` seed the plain list.
function M.open(opts)
    opts = opts or {}
    local_cache = {}
    remote_cache = {}
    track_pickers()
    local picker_id
    local function items_for(query)
        local place = M.parse_place(query)
        if place then
            return M.place_items(place, picker_id)
        end
        return M.base_items(query, opts.recent, opts.hosts)
    end
    picker_id = geul.ui.picker({
        title = opts.title or "Open Folder",
        prompt = "Folder ❯ ",
        live = true,
        items = items_for(""),
        on_query = items_for,
        on_select = function(item)
            if not item then
                return
            end
            if item.kind == "dialog" then
                geul.cmd.exec("workspace.open_folder")
            elseif item.value then
                geul.workspace.switch(item.value)
            end
        end,
    })
end

return M
