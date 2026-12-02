-- Files on this computer, in any workspace. `geul.buf.open` goes through the
-- workspace, which in an SSH workspace is the server; configuration files live
-- here. There a `host` virtual buffer reads and writes the local file through
-- `geul.host` (`:w` included); in a local workspace this is `geul.buf.open`.
local path = require("geul.path")
local M = {}

local SCHEME = "host"

local function remote()
    return geul.backend ~= nil and geul.backend.is_remote()
end

local function filetype_of(p)
    local ext = p:match("%.([%w]+)$")
    local map = { lua = "lua", md = "markdown", toml = "toml", json = "json", txt = "text" }
    return ext and map[ext:lower()] or nil
end

local function ensure_editor_pane(existing_buf)
    local cur = geul.pane.current()
    local panes = geul.pane.list()
    local cur_is_editor = false
    local existing_pane, first_editor
    for _, pane in ipairs(panes) do
        if pane.id == cur and pane.kind == "editor" then
            cur_is_editor = true
        end
        if pane.kind == "editor" then
            first_editor = first_editor or pane.id
            if existing_buf and pane.buffer == existing_buf then
                existing_pane = pane.id
            end
        end
    end
    if not cur_is_editor then
        local target = existing_pane or first_editor
        if target then
            geul.pane.focus(target)
        else
            geul.pane.split("vertical")
        end
    end
end

--- Opens local file `p` in the focused pane; returns the buffer id.
--- Unmodified buffers already open for `p` are refreshed if the file changed on disk.
function M.open(p)
    if not remote() then
        return geul.buf.open(p)
    end
    for _, id in ipairs(geul.buf.list()) do
        if M.is_host_buffer(id) and path.same(geul.buf.path(id), p) then
            ensure_editor_pane(id)
            if not geul.buf.is_modified(id) then
                local text = geul.host.read(p)
                if text ~= nil and text ~= geul.buf.text(id) then
                    geul.buf.set_text(id, text)
                    geul.buf.mark_saved(id)
                end
            end
            geul.buf.set_active(id)
            return id
        end
    end
    ensure_editor_pane(nil)
    local text, err = geul.host.read(p)
    if not text and geul.host.exists(p) then
        geul.notify("read failed (" .. p .. "): " .. tostring(err), "error")
        return nil
    end
    local buf = geul.buf.create_virtual(SCHEME, p, text or "", { filetype = filetype_of(p) })
    geul.buf.mark_saved(buf)
    return buf
end

--- Whether `buf` is a local file opened by `M.open` in an SSH workspace.
function M.is_host_buffer(buf)
    return geul.buf.kind(buf) == "virtual:" .. SCHEME
end

local named_callbacks = {}

local function run_callback(cb, buf, p)
    local ok, err = pcall(cb, buf, p)
    if not ok then
        geul.notify("hostfile on_write: " .. tostring(err), "error")
    end
end

function M.setup()
    geul.off("geul.hostfile")
    geul.on("BufWriteCmd", function(ev)
        local buf = ev and ev.buffer
        if not buf or not M.is_host_buffer(buf) then
            return
        end
        local p = geul.buf.path(buf)
        local ok, err = geul.host.write(p, geul.buf.text(buf))
        if not ok then
            geul.notify("write failed (" .. p .. "): " .. tostring(err), "error")
            return
        end
        geul.buf.mark_saved(buf)
        geul.notify('"' .. p .. '" written (on this computer)')
        for _, cb in ipairs(M.on_write) do
            run_callback(cb, buf, p)
        end
        for _, cb in pairs(named_callbacks) do
            run_callback(cb, buf, p)
        end
    end, { group = "geul.hostfile" })
end

--- Callbacks `(buf, path)` run after a local file is written from an SSH
--- workspace. `on_write(name, fn)` replaces a registration with the same
--- name. `on_write(fn)` and the original callback list also work.
M.on_write = setmetatable({}, {
    __call = function(callbacks, name_or_fn, fn)
        if type(name_or_fn) == "string" then
            named_callbacks[name_or_fn] = fn
        else
            for _, cb in ipairs(callbacks) do
                if cb == name_or_fn then
                    return
                end
            end
            table.insert(callbacks, name_or_fn)
        end
    end,
})

return M
