-- Pure-Lua UI decorations: indent guides, inline `#RRGGBB` colorizer swatches,
-- and `TODO`/`FIXME`/`NOTE` highlights (`PLAN.md` Section 4 #8 & M3).

local M = {}

local NS = "ui_decorations"
local buf_state = {}
local defined_swatches = {}

local TODO_GROUPS = {
    TODO = "TodoHighlight",
    FIXME = "FixmeHighlight",
    BUG = "FixmeHighlight",
    HACK = "TodoHighlight",
    NOTE = "NoteHighlight",
}

local function shiftwidth(buf_id)
    local sw = geul.bopt.get(buf_id, "shiftwidth") or geul.opt.get("shiftwidth") or 4
    return sw >= 2 and sw or 4
end

local function swatch_group(hex)
    local group = defined_swatches[hex]
    if not group then
        group = "ColorSwatch_" .. hex
        geul.hl.set(group, { fg = "#" .. hex })
        defined_swatches[hex] = group
    end
    return group
end

local function decorate_lines(buf_id, start_line, end_line, sw)
    local lines = geul.buf.get_lines(buf_id, start_line, end_line)
    for idx, line in ipairs(lines) do
        local line0 = start_line + idx - 1
        local base

        -- 1. Indent guides (`▏`) on leading spaces at shiftwidth intervals
        local lead = line:match("^( +)%S")
        if lead and #lead >= sw then
            base = geul.buf.line_start_byte(buf_id, line0)
            for col = 0, #lead - 1, sw do
                geul.extmark.add_conceal(NS, base + col, base + col + 1, "▏", "IndentGuide", buf_id)
            end
        end

        -- 2. Inline hex color swatches (`■ ` before `#RRGGBB` literals)
        for pos, hex in line:gmatch("()#(%x%x%x%x%x%x)%f[^%x]") do
            if pos == 1 or not line:sub(pos - 1, pos - 1):match("%w") then
                base = base or geul.buf.line_start_byte(buf_id, line0)
                local group = swatch_group(hex:lower())
                geul.extmark.add_virtual_text(NS, base + pos - 1, "■ ", group, false, buf_id)
            end
        end

        -- 3. TODO / FIXME / NOTE highlights
        for first, word, after in line:gmatch("()%f[%w_](%u+)%f[^%w_]()") do
            local group = TODO_GROUPS[word]
            if group then
                base = base or geul.buf.line_start_byte(buf_id, line0)
                geul.extmark.add_span(NS, base + first - 1, base + after - 1, group, 150, buf_id)
            end
        end
    end
end

local function refresh_window(buf_id, total, sw, cur_line)
    local start_line, end_line = 0, total
    if total > 500 then
        start_line = math.max(0, cur_line - 400)
        end_line = math.min(total, cur_line + 401)
    end
    geul.extmark.clear(NS, buf_id)
    decorate_lines(buf_id, start_line, end_line, sw)
    buf_state[buf_id] = { line_count = total, sw = sw, win_start = start_line, win_end = end_line }
end

function M.refresh(buf_id)
    buf_id = buf_id and buf_id ~= 0 and buf_id or geul.buf.current()
    -- Git status/log/diff buffers draw their own decorations.
    local ok, kind = pcall(geul.buf.kind, buf_id)
    if ok and kind == "virtual:git" then
        geul.extmark.clear(NS, buf_id)
        buf_state[buf_id] = false
        return
    end

    local total = geul.buf.line_count(buf_id)
    local cur = total > 500 and geul.cursor.get(buf_id)
    refresh_window(buf_id, total, shiftwidth(buf_id), cur and cur.line or 0)
end

local function text_changed(buf_id)
    local st = buf_state[buf_id]
    if st == false then
        return
    end
    if not st then
        M.refresh(buf_id)
        return
    end

    local total = geul.buf.line_count(buf_id)
    local sw = shiftwidth(buf_id)
    local delta = total - st.line_count
    if sw ~= st.sw or math.abs(delta) > 2 then
        M.refresh(buf_id)
        return
    end

    local cur = geul.cursor.get(buf_id)
    if not cur then
        return
    end
    local start_line = math.max(0, cur.line - 1)
    local end_line = math.min(total, cur.line + 2)
    local first = geul.buf.line_start_byte(buf_id, start_line)
    local last = geul.buf.line_start_byte(buf_id, end_line)
    -- Virtual text is cleared through the inclusive end byte.
    if end_line < total then
        last = last - 1
    end
    geul.extmark.clear_range(NS, first, last, buf_id)
    decorate_lines(buf_id, start_line, end_line, sw)

    -- Extmarks past the edit have already shifted with the text.
    if end_line < st.win_start then
        st.win_start = math.max(0, st.win_start + delta)
        st.win_end = st.win_end + delta
    elseif start_line <= st.win_end then
        st.win_start = math.min(st.win_start, start_line)
        st.win_end = math.max(st.win_end + delta, end_line)
    end
    st.win_end = math.min(st.win_end, total)
    st.line_count = total
end

function M.setup()
    geul.off("geul.ui")
    geul.on("BufRead", function(ev)
        if ev and ev.buffer then
            M.refresh(ev.buffer)
        end
    end, { group = "geul.ui" })

    geul.on("TextChanged", function(ev)
        if ev and ev.buffer then
            text_changed(ev.buffer)
        end
    end, { group = "geul.ui" })

    geul.on("CursorMoved", function(ev)
        local id = ev and ev.buffer
        if not id then
            return
        end
        local st = buf_state[id]
        if st == nil then
            M.refresh(id)
        elseif st and (st.win_start > 0 or st.win_end < st.line_count) then
            local cur = geul.cursor.get(id)
            if cur and (cur.line < st.win_start or cur.line >= st.win_end) then
                refresh_window(id, st.line_count, st.sw, cur.line)
            end
        end
    end, { group = "geul.ui" })

    geul.on("BufDelete", function(ev)
        if ev and ev.buffer then
            buf_state[ev.buffer] = nil
        end
    end, { group = "geul.ui" })

    -- A new theme clears the groups used by extmarks in every buffer.
    geul.on("ColorScheme", function()
        local known = defined_swatches
        defined_swatches = {}
        for hex in pairs(known) do
            swatch_group(hex)
        end
        M.refresh()
    end, { group = "geul.ui" })

    for _, id in ipairs(geul.buf.list()) do
        M.refresh(id)
    end
end

return M
