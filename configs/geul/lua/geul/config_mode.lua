-- Pure-Lua Config Mode (`Ctrl+,`) and Recent Workspaces / SSH `host:dir` Switcher (`Ctrl+Shift+O`)
-- (`PLAN.md` Section 4 #12 & M8).

local path = require("geul.path")

local M = {}

-- Case-insensitive on Windows, where `C:\Users\Me` and `c:/users/me` are the same.
local function is_under_dir(p, dir)
    return path.is_under(p, dir)
end

local function workspaces_state_file()
    local sdir = geul.state_dir()
    if not sdir or #sdir == 0 then
        return nil
    end
    return path.join(sdir, "workspaces.txt")
end

-- State files live on the local machine even in remote SSH workspaces, so they use
-- `geul.host` (UTF-8 paths, e.g. non-ASCII Windows user names) instead of `geul.fs`.
local function read_local_file_raw(p)
    if geul.host then
        return (geul.host.read(p))
    end
    local f = io.open(p, "r")
    if not f then
        return nil
    end
    local content = f:read("*a")
    f:close()
    return content
end

local function write_local_file_raw(p, content)
    if geul.host then
        return (geul.host.write(p, content))
    end
    local f = io.open(p, "w")
    if not f then
        return false
    end
    f:write(content)
    f:close()
    return true
end

local function dir_is_writable(dir)
    if not geul.host then
        return true
    end
    local probe = path.join(dir, ".geul-write-test")
    if geul.host.write(probe, "") then
        geul.host.remove(probe)
        return true
    end
    return false
end

function M.load_recent_workspaces()
    local file = workspaces_state_file()
    if not file then
        return {}
    end
    local text = read_local_file_raw(file)
    if not text then
        return {}
    end
    local out = {}
    local seen = {}
    for line in text:gmatch("[^\r\n]+") do
        local trimmed = line:match("^%s*(.-)%s*$")
        if trimmed and #trimmed > 0 and not seen[trimmed] then
            seen[trimmed] = true
            table.insert(out, trimmed)
        end
    end
    return out
end

function M.record_current_workspace()
    local file = workspaces_state_file()
    if not file then
        return
    end
    local cur
    if geul.backend and geul.backend.is_remote() then
        cur = (geul.backend.host() or "ssh") .. ":" .. (geul.backend.root() or "~")
    else
        cur = geul.backend and geul.backend.root() or nil
    end
    if not cur or #cur == 0 then
        return
    end
    local list = M.load_recent_workspaces()
    local updated = { cur }
    for _, item in ipairs(list) do
        if item ~= cur and #updated < 25 then
            table.insert(updated, item)
        end
    end
    write_local_file_raw(file, table.concat(updated, "\n") .. "\n")
end

-- Read-only parse of `~/.ssh/config` for `Host <alias>` shortcuts in the workspace switcher.
function M.discover_ssh_hosts()
    local home = (geul.home_dir and geul.home_dir()) or os.getenv("HOME") or os.getenv("USERPROFILE")
    if not home or #home == 0 then
        return {}
    end
    local text = read_local_file_raw(path.join(home, ".ssh/config"))
    if not text then
        return {}
    end
    local hosts = {}
    local seen = {}
    for line in text:gmatch("[^\r\n]+") do
        local rest = line:gsub("#.*$", ""):match("^%s*[Hh][Oo][Ss][Tt]%s+(.+)$")
        if rest then
            for token in rest:gmatch("%S+") do
                if not token:find("[*?]") and not token:match("^!") and not seen[token] then
                    seen[token] = true
                    table.insert(hosts, token)
                end
            end
        end
    end
    return hosts
end

local function focused_is_editor()
    local cur = geul.pane.current()
    for _, pane in ipairs(geul.pane.list()) do
        if pane.id == cur then
            return pane.kind == "editor"
        end
    end
    return true
end

local function find_visible_pane_for_path(p)
    for _, pane in ipairs(geul.pane.list()) do
        if pane.kind == "editor" and pane.buffer then
            local bp = geul.buf.path(pane.buffer)
            if bp and path.same(bp, p) then
                return pane.id
            end
        end
    end
    return nil
end

local function strip_final_newline(text)
    return (text:gsub("\r?\n$", ""))
end

-- Shows local file `p` (configuration lives on this computer, also in SSH
-- workspaces) beside the current file. If `p` is already visible in a pane,
-- focuses and refreshes it; with an untouched empty buffer, reuses that pane.
local function show_beside(p)
    local visible = find_visible_pane_for_path(p)
    if visible then
        geul.pane.focus(visible)
        return require("geul.hostfile").open(p)
    end
    local cur = geul.buf.current()
    local empty = focused_is_editor()
        and (geul.buf.path(cur) or "") == "" and not geul.buf.is_modified(cur)
        and geul.buf.line_count(cur) <= 1 and (geul.buf.get_lines(cur, 0, 1)[1] or "") == ""
    if not empty then
        geul.pane.split("vertical")
    end
    local buf = require("geul.hostfile").open(p)
    if not buf and not empty then
        geul.pane.close()
    end
    return buf
end

-- `Ctrl+,` / `:Config`: opens active config `init.lua` in a side split (auto-reloads on `:w`).
function M.open_config()
    local cfg_dir = geul.config_dir()
    if not cfg_dir or #cfg_dir == 0 then
        geul.notify("Config Mode: no config directory configured", "warn")
        return
    end
    -- Geul copies the configuration into the user's directory at startup; it
    -- runs the bundled one only when that failed (a read-only location such as
    -- `C:\Program Files\Geul\runtime` then cannot be edited either).
    local user_dir = geul.host and geul.host.user_config_dir and geul.host.user_config_dir()
    local runtime = geul.runtime_dir and geul.runtime_dir()
    if user_dir and runtime and path.same(cfg_dir, runtime) and not path.same(cfg_dir, user_dir)
        and not dir_is_writable(cfg_dir)
    then
        if show_beside(path.join(cfg_dir, "init.lua")) then
            geul.notify("Config Mode: Geul could not create " .. user_dir .. ", so this is the read-only bundled configuration", "warn")
        end
        return
    end
    local init_file = path.join(cfg_dir, "init.lua")
    local buf = show_beside(init_file)
    if buf then
        if geul.buf.is_modified(buf) then
            local disk = read_local_file_raw(init_file)
            if disk and strip_final_newline(disk) ~= strip_final_newline(geul.buf.text(buf)) then
                geul.notify("Config Mode: buffer has unsaved edits differing from disk (:e! to reload)", "warn")
                return
            end
        end
        geul.notify("Config Mode: save any .lua file here to hot-reload live", "info")
    end
end

-- `:ConfigFiles`: fuzzy picker over all `.lua` files inside the active config directory.
function M.pick_config_files()
    local cfg_dir = geul.config_dir()
    if not cfg_dir or #cfg_dir == 0 then
        geul.notify("Config Mode: no config directory configured", "warn")
        return
    end
    -- The configuration is on this computer (also in SSH workspaces): walk it
    -- with `geul.host`, not the workspace search.
    local files = {}
    local function walk(dir, prefix, depth)
        for _, e in ipairs(geul.host.readdir(dir) or {}) do
            local rel = prefix == "" and e.name or (prefix .. "/" .. e.name)
            if e.is_dir then
                if depth < 6 and not e.name:match("^%.") then
                    walk(path.join(dir, e.name), rel, depth + 1)
                end
            else
                files[#files + 1] = rel
            end
        end
    end
    walk(cfg_dir, "", 0)
    table.sort(files)
    local items = {}
    for _, rel in ipairs(files) do
        if rel:match("%.lua$") then
            table.insert(items, {
                label = rel,
                detail = "config",
                path = path.join(cfg_dir, rel),
            })
        end
    end
    if #items == 0 then
        M.open_config()
        return
    end
    geul.ui.picker({
        title = "Config Files (auto-reloads on save)",
        prompt = "Cfg> ",
        items = items,
        on_select = function(item)
            if item and item.path then
                require("geul.hostfile").open(item.path)
            end
        end,
    })
end

-- `Ctrl+Shift+O` / `:Workspaces`: recent workspaces + SSH `host:~` switcher.
-- `Ctrl+Shift+O` / `:Workspaces` / `:OpenFolder`: recent workspaces and SSH hosts,
-- plus fuzzy folder search as soon as a path is typed (`geul.dirfinder`).
function M.open_workspace_switcher()
    require("geul.dirfinder").open({
        title = "Open Folder / Switch Workspace",
        recent = M.load_recent_workspaces(),
        hosts = M.discover_ssh_hosts(),
    })
end

function M.setup()
    geul.off("geul.config_mode")
    M.record_current_workspace()

    -- Named commands dispatched by native `Ctrl+,` / `Cmd+,` and `Ctrl+Shift+O` / `Cmd+Shift+O`.
    geul.cmd.register("config.open", function()
        M.open_config()
    end, { desc = "Open Geul config in Config Mode" })

    geul.cmd.register("workspace.switcher", function()
        M.open_workspace_switcher()
    end, { desc = "Open recent workspaces & SSH host:dir switcher" })

    -- Ex commands
    geul.cmd.ex("Config", function()
        M.open_config()
    end, { desc = "Open init.lua in Config Mode (auto-reloads on save)" })

    geul.cmd.ex("ConfigFiles", function()
        M.pick_config_files()
    end, { desc = "Pick a Lua file in Geul config directory" })

    geul.cmd.ex("OpenFolder", function()
        M.open_workspace_switcher()
    end, { desc = "Fuzzy-find a folder (type ~/…, /…, host:dir) and open it as the workspace" })

    geul.cmd.ex("Workspaces", function()
        M.open_workspace_switcher()
    end, { desc = "Switch local or remote SSH workspace" })

    -- Prefix-free leader shortcuts (alongside Ctrl+, and Ctrl+Shift+O)
    geul.keymap.set("n", "<leader>oc", function() M.pick_config_files() end, { desc = "Open config files" })
    geul.keymap.set("n", "<leader>ow", function() M.open_workspace_switcher() end, { desc = "Switch workspace" })

    -- From an SSH workspace, configuration files are saved through `geul.hostfile`.
    require("geul.hostfile").on_write("geul.config_mode", function(_, p)
        local cfg_dir = geul.config_dir()
        if cfg_dir and p:match("%.lua$") and is_under_dir(p, cfg_dir) then
            geul.reload()
            geul.notify("Config hot-reloaded (" .. (p:match("([^/\\]+)$") or p) .. ")", "info")
        end
    end)

    -- Auto hot-reload whenever any `.lua` file inside `geul.config_dir()` is saved!
    geul.on("BufWritePost", function(ev)
        if not ev or not ev.buffer then
            return
        end
        local path = geul.buf.path(ev.buffer)
        local cfg_dir = geul.config_dir()
        if path and cfg_dir and path:match("%.lua$") and is_under_dir(path, cfg_dir) then
            geul.reload()
            geul.notify("Config hot-reloaded (" .. (path:match("([^/\\]+)$") or path) .. ")", "info")
        end
    end, { group = "geul.config_mode" })
end

return M
