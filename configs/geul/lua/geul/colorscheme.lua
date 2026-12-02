-- Colorschemes: `:colorscheme {name}`, the theme picker (`Space s t`,
-- `:Themes`), and the remembered choice.
--
-- Themes are Lua modules in `themes/` of the configuration directory and of
-- the bundled runtime. A module with `apply()` is one theme named after its
-- file; one with `variants` (and an `order`) is a family whose themes are
-- named `<file>-<variant>` (`catppuccin-mocha`). Most themes describe only
-- their colors and let `geul.theme` set the highlight groups.
--
-- The theme picker is a buffer with one theme per line: moving the cursor
-- previews the theme under it, Enter keeps it, `q` or Esc returns to the
-- theme you had.

local path = require("geul.path")

local M = {}

--- The name of the applied theme.
M.current = nil
--- The theme used when none was chosen yet (`setup({ default = ... })`).
M.default = "dalbit"

local index -- name -> { module, variant, light }
local names -- theme names in display order

local function theme_dirs()
    local dirs, seen = {}, {}
    for _, d in ipairs({ geul.config_dir and geul.config_dir(), geul.runtime_dir and geul.runtime_dir() }) do
        if d and d ~= "" then
            local t = path.join(d, "themes")
            if not seen[t] then
                seen[t] = true
                dirs[#dirs + 1] = t
            end
        end
    end
    return dirs
end

local function build_index()
    index, names = {}, {}
    local modules, seen = {}, {}
    for _, dir in ipairs(theme_dirs()) do
        for _, e in ipairs(geul.host.readdir(dir) or {}) do
            local mod = not e.is_dir and e.name:match("^(.+)%.lua$")
            if mod and not seen[mod] then
                seen[mod] = true
                modules[#modules + 1] = mod
            end
        end
    end
    table.sort(modules)
    for _, mod in ipairs(modules) do
        local ok, m = pcall(require, "themes." .. mod)
        if ok and type(m) == "table" then
            if type(m.variants) == "table" then
                local order = m.order
                if not order then
                    order = {}
                    for v in pairs(m.variants) do
                        order[#order + 1] = v
                    end
                    table.sort(order)
                end
                for _, v in ipairs(order) do
                    local name = mod .. "-" .. v
                    index[name] = { module = mod, variant = v, light = (m.variants[v] or {}).light == true }
                    names[#names + 1] = name
                end
            elseif type(m.apply) == "function" then
                index[mod] = { module = mod, light = m.light == true or (m.spec or {}).light == true }
                names[#names + 1] = mod
            end
        elseif not ok then
            geul.notify("theme " .. mod .. ": " .. tostring(m), "error")
        end
    end
end

--- Theme names, families together in their own order.
function M.list()
    if not index then
        build_index()
    end
    return names
end

--- `{ module, variant, light }` for a theme name, or nil.
function M.info(name)
    if not index then
        build_index()
    end
    return index[name]
end

--- Forget the theme list (after adding a theme file).
function M.rescan()
    index, names = nil, nil
end

--- Applies a theme by name; returns whether it exists and applied cleanly.
function M.apply(name)
    local e = M.info(name)
    if not e then
        return false, "unknown theme: " .. tostring(name)
    end
    local ok, err = pcall(function()
        require("themes." .. e.module).apply(e.variant)
    end)
    if not ok then
        geul.notify("theme " .. name .. ": " .. tostring(err), "error")
        return false, err
    end
    M.current = name
    geul.emit("ColorScheme", { name = name })
    return true
end

local function state_file()
    local dir = geul.state_dir and geul.state_dir()
    return dir and dir ~= "" and path.join(dir, "colorscheme") or nil
end

--- The theme remembered from the last choice, if any.
function M.saved()
    local f = state_file()
    local text = f and geul.host.read(f)
    return text and text:match("^%s*(.-)%s*$") or nil
end

--- Remembers `name` for the next start.
function M.save(name)
    local f = state_file()
    if f then
        geul.host.write(f, name .. "\n")
    end
end

---------------------------------------------------------------------------
-- The theme picker buffer
---------------------------------------------------------------------------

local NS = "themepicker"
local picker -- { buf, original, chosen }

local function name_at_cursor(buf)
    local cur = geul.cursor.get(buf)
    if not cur then
        return nil
    end
    local line = geul.buf.get_lines(buf, cur.line, cur.line + 1)[1]
    return line and line:match("^%s*(.-)%s*$") or nil
end

local function close_picker(keep)
    local st = picker
    if not st then
        return
    end
    picker = nil
    if not keep and st.original and M.current ~= st.original then
        M.apply(st.original)
    end
    if geul.buf.current() == st.buf and geul.pane.count() > 1 then
        geul.pane.close()
    end
    geul.buf.delete(st.buf)
end

--- Opens the theme picker beside the current pane.
function M.pick()
    if picker then
        close_picker(false)
    end
    M.rescan()
    local list = M.list()
    if #list == 0 then
        geul.notify("no themes found in themes/", "warn")
        return
    end
    local original = M.current
    geul.pane.split("vertical")
    local buf = geul.buf.create_virtual("themes", "themes://", list, { filetype = "themepicker" })
    geul.buf.mark_saved(buf)
    geul.pane.resize("vertical", 0.22)
    picker = { buf = buf, original = original }

    -- Light themes and the theme you started from, marked at the line ends.
    geul.extmark.clear(NS, buf)
    for i, name in ipairs(list) do
        local note = {}
        if name == original then
            note[#note + 1] = "current"
        end
        if index[name] and index[name].light then
            note[#note + 1] = "light"
        end
        if #note > 0 then
            local byte = geul.buf.line_start_byte(buf, i - 1) + #name
            geul.extmark.add_virtual_text(NS, byte, "  " .. table.concat(note, " · "), "Comment", true, buf)
        end
    end

    local start = 0
    for i, name in ipairs(list) do
        if name == original then
            start = i - 1
        end
    end
    geul.cursor.set(start, 0, buf)

    local function choose()
        local name = name_at_cursor(buf)
        if name and M.info(name) then
            if M.current ~= name then
                M.apply(name)
            end
            M.save(name)
            close_picker(true)
            geul.notify("theme: " .. name)
        end
    end
    local function cancel()
        close_picker(false)
    end
    geul.keymap.set("n", "<CR>", choose, { buffer = buf, desc = "Themes: use this theme" })
    geul.keymap.set("n", "q", cancel, { buffer = buf, desc = "Themes: back to the previous theme" })
    geul.keymap.set("n", "<Esc>", cancel, { buffer = buf, desc = "Themes: back to the previous theme" })
    geul.notify("Themes: move to preview · Enter keeps the theme · q goes back")
end

function M.setup(opts)
    opts = opts or {}
    M.default = opts.default or M.default
    M.rescan()
    -- `:reload` runs setup again: drop the handlers of the previous run.
    geul.off("geul.colorscheme")
    local saved = opts.remember ~= false and M.saved() or nil
    if not (saved and M.apply(saved)) then
        if not M.apply(M.default) then
            local first = M.list()[1]
            if first then
                M.apply(first)
            end
        end
    end

    -- Live preview: the theme under the cursor of the picker buffer.
    geul.on("CursorMoved", function(ev)
        if picker and ev and ev.buffer == picker.buf then
            local name = name_at_cursor(picker.buf)
            if name and name ~= M.current and M.info(name) then
                M.apply(name)
            end
        end
    end, { group = "geul.colorscheme" })
    -- `:bd` on the picker counts as going back.
    geul.on("BufDelete", function(ev)
        if picker and ev and ev.buffer == picker.buf then
            local st = picker
            picker = nil
            if st.original and M.current ~= st.original then
                M.apply(st.original)
            end
        end
    end, { group = "geul.colorscheme" })

    local function colorscheme_cmd(args)
        local name = (args or ""):match("^%s*(.-)%s*$")
        if name == "" then
            geul.notify("theme: " .. tostring(M.current))
            return
        end
        M.rescan()
        local ok, err = M.apply(name)
        if ok then
            M.save(name)
        else
            geul.notify(tostring(err) .. " (:Themes lists them)", "error")
        end
    end
    geul.cmd.ex("colorscheme", colorscheme_cmd, { desc = "Use a theme (and remember it)" })
    geul.cmd.ex("colo", colorscheme_cmd, { desc = "Use a theme (and remember it)" })
    geul.cmd.ex("Themes", function()
        M.pick()
    end, { desc = "Theme picker with live preview" })
    geul.cmd.register("theme.pick", function()
        M.pick()
    end, { desc = "Theme picker with live preview" })
    geul.keymap.set("n", "<leader>st", "theme.pick", { desc = "Search themes (live preview)" })
end

return M
