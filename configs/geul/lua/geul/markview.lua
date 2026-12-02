-- Pure-Lua rich GUI Markdown renderer (`markview.nvim` parity, `PLAN.md` Section 4 #8 & M4).
-- Uses scaled heading typography (`font_scale` in `HighlightStyle`), conceals
-- Markdown syntax on non-cursor lines for seamless inline editing, and provides
-- `<leader>m` (toggle) and `<leader>ms` (split preview).

local M = {}
local syntax = require("geul.syntax")

M.enabled = true

local HEADING_GROUPS = {
    [1] = "MarkdownH1",
    [2] = "MarkdownH2",
    [3] = "MarkdownH3",
    [4] = "MarkdownH4",
    [5] = "MarkdownH4",
    [6] = "MarkdownH4",
}

local NS = "markview"
local CODE_NS = "markview_code"
local MAX_LINES = 3000
local buf_state = {}
local markdown_buffers = {}

local function is_markdown(buf_id)
    local cached = markdown_buffers[buf_id]
    if cached == nil then
        local ft = geul.buf.filetype(buf_id)
        local path = (geul.buf.path(buf_id) or ""):lower()
        cached = ft == "markdown" or ft == "md"
            or path:match("%.md$") ~= nil or path:match("%.markdown$") ~= nil
        markdown_buffers[buf_id] = cached
    end
    return cached
end

local function fence_parts(line)
    local prefix, char = line:match("^([ \t>]*)([`~])")
    if prefix then
        local marker = line:match("^(" .. char .. "+)", #prefix + 1)
        if #marker >= 3 then
            return prefix, char, #marker
        end
    end
end

local function quote_depth(prefix)
    local _, depth = prefix:gsub(">", "")
    return depth
end

local function quote_content_start(line, depth)
    local pos = 1
    for _ = 1, depth do
        pos = line:match("^[ \t]*>[ \t]?()", pos)
        if not pos then
            return nil
        end
    end
    return pos
end

local function indent_width(indent)
    local width = 0
    for i = 1, #indent do
        width = width + (indent:byte(i) == 9 and 4 - width % 4 or 1)
    end
    return width
end

local function strip_indent(line, pos, width)
    local col = 0
    while col < width do
        local byte = line:byte(pos)
        if byte == 32 then
            col = col + 1
        elseif byte == 9 then
            col = col + 4 - col % 4
        else
            break
        end
        pos = pos + 1
    end
    return pos - 1
end

local function parse_open_fence(line)
    local prefix, char, len = fence_parts(line)
    if not prefix then
        return nil
    end
    local info = line:match("^%s*(.-)%s*$", #prefix + len + 1)
    if char == "`" and info:find("`", 1, true) then
        return nil
    end
    local depth = quote_depth(prefix)
    return {
        prefix = prefix,
        char = char,
        len = len,
        info = info,
        lang_token = info:match("^([^%s,{]+)"),
        quote_depth = depth,
        indent = indent_width(prefix:sub(quote_content_start(prefix, depth))),
    }
end

local function parse_close_fence(line, open)
    local prefix, char, len = fence_parts(line)
    if prefix and char == open.char and len >= open.len
        and not line:find("%S", #prefix + len + 1)
        and quote_depth(prefix) == open.quote_depth
    then
        return prefix
    end
end

local function code_prefix_len(line, block)
    local pos = quote_content_start(line, block.quote_depth)
    return pos and strip_indent(line, pos, block.indent) or 0
end

local function highlight_code_block(buf_id, block, lines_cache)
    if not block.lang_token then
        return
    end
    local lang = syntax.resolve_lang(block.lang_token)
    if not lang:match("^[a-z0-9_%-]+$") or syntax.failed[lang] or not syntax.ensure_registered(lang) then
        return
    end
    local start_line = block.open_line + 1
    local end_line = block.body_end
    if start_line == end_line then
        return
    end
    local lines, offset = lines_cache, 0
    if not lines then
        lines, offset = geul.buf.get_lines(buf_id, start_line, end_line), start_line
    end
    local dedented, line_map, code_start = {}, {}, 0
    for line0 = start_line, end_line - 1 do
        local line = lines[line0 - offset + 1]
        local strip_len = code_prefix_len(line, block)
        local code_end = code_start + #line - strip_len
        dedented[#dedented + 1] = line:sub(strip_len + 1)
        line_map[#line_map + 1] = {
            line0 = line0,
            buf_base = geul.buf.line_start_byte(buf_id, line0),
            strip_len = strip_len,
            code_start = code_start,
            code_end = code_end,
        }
        code_start = code_end + 1
    end
    local caps = geul.ts.highlight_text(lang, table.concat(dedented, "\n"))
    for _, cap in ipairs(caps or {}) do
        if cap.start_byte < cap.end_byte then
            -- Captures can overlap or span lines. Find the first line after the
            -- capture's start, then map each intersecting fragment to the buffer.
            local lo, hi = 1, #line_map + 1
            while lo < hi do
                local mid = math.floor((lo + hi) / 2)
                if line_map[mid].code_end <= cap.start_byte then
                    lo = mid + 1
                else
                    hi = mid
                end
            end
            local prio = 116 + math.min(math.max((cap.priority or 100) - 80, 0), 33)
            for i = lo, #line_map do
                local row = line_map[i]
                if row.code_start >= cap.end_byte then
                    break
                end
                local s = math.max(cap.start_byte, row.code_start)
                local e = math.min(cap.end_byte, row.code_end)
                if s < e then
                    local delta = row.buf_base + row.strip_len - row.code_start
                    geul.extmark.add_span(CODE_NS, delta + s, delta + e, cap.group, prio, buf_id)
                end
            end
        end
    end
end

local function render_emphasis(buf_id, line, base, is_cursor)
    for first, after in line:gmatch("()%*%*[^%*]+%*%*()") do
        local s, e = base + first - 1, base + after - 1
        geul.extmark.add_span(NS, s, e, "MarkdownBold", 145, buf_id)
        if not is_cursor then
            geul.extmark.add_conceal(NS, s, s + 2, "", "MarkdownBold", buf_id)
            geul.extmark.add_conceal(NS, e - 2, e, "", "MarkdownBold", buf_id)
        end
    end
    for first, after in line:gmatch("()%$[^%$]+%$()") do
        geul.extmark.add_span(NS, base + first - 1, base + after - 1, "MarkdownMath", 142, buf_id)
    end
end

local function render_inline(buf_id, line, base, is_cursor)
    local code_spans
    for first, after in line:gmatch("()`[^`]+`()") do
        code_spans = code_spans or {}
        code_spans[#code_spans + 1] = { first, after - 1 }
        local s, e = base + first - 1, base + after - 1
        geul.extmark.add_span(NS, s, e, "MarkdownInlineCode", 140, buf_id)
        if not is_cursor then
            geul.extmark.add_conceal(NS, s, s + 1, "", "MarkdownInlineCode", buf_id)
            geul.extmark.add_conceal(NS, e - 1, e, "", "MarkdownInlineCode", buf_id)
        end
    end
    if not code_spans then
        render_emphasis(buf_id, line, base, is_cursor)
        return
    end

    -- Match emphasis only in the gaps between inline code spans.
    local pos = 1
    for _, span in ipairs(code_spans) do
        if pos < span[1] then
            render_emphasis(buf_id, line:sub(pos, span[1] - 1), base + pos - 1, is_cursor)
        end
        pos = span[2] + 1
    end
    if pos <= #line then
        render_emphasis(buf_id, line:sub(pos), base + pos - 1, is_cursor)
    end
end

local function render_quote_prefix(buf_id, line, base, depth)
    local pos = 1
    for _ = 1, depth do
        local s, e = line:find("^[ \t]*>[ \t]?", pos)
        if not s then
            break
        end
        local gt = line:find(">", s, true)
        geul.extmark.add_conceal(NS, base + gt - 1, base + e, "▎ ", "MarkdownBullet", buf_id)
        pos = e + 1
    end
end

local function render_line(buf_id, line0, line, is_cursor, st, base)
    local block = st.blocks[st.line_to_block[line0]]
    local indented = st.indented_code_lines[line0]
    if line == "" or (not block and not indented and not line:find("[#>%-%*`$]")) then
        return
    end
    base = base or geul.buf.line_start_byte(buf_id, line0)

    if block and (line0 == block.open_line or line0 == block.close_line) then
        if not is_cursor then
            if block.quote_depth > 0 then
                render_quote_prefix(buf_id, line, base, block.quote_depth)
            end
            local label
            local prefix
            if line0 == block.close_line then
                label = "╰" .. string.rep("─", 36)
                prefix = block.close_prefix
            else
                label = (block.info ~= "" and ("╭─ " .. block.info .. " ") or "╭─ code ") .. string.rep("─", 28)
                prefix = block.prefix
            end
            geul.extmark.add_conceal(NS, base + #prefix, base + #line, label, "MarkdownRule", buf_id)
        end
    elseif block or indented then
        if block and block.quote_depth > 0 and not is_cursor then
            render_quote_prefix(buf_id, line, base, block.quote_depth)
        end
        local strip_len = block and code_prefix_len(line, block) or strip_indent(line, 1, 4)
        geul.extmark.add_span(NS, base + (strip_len < #line and strip_len or 0),
            base + #line, "MarkdownCodeBlock", 115, buf_id)
    else
        local hashes = line:match("^(#+)%s+")
        if hashes and #hashes <= 6 then
            local group = HEADING_GROUPS[#hashes]
            geul.extmark.add_span(NS, base, base + #line, group, 160, buf_id)
            if not is_cursor then
                geul.extmark.add_conceal(NS, base, base + #hashes + 1, "", group, buf_id)
            end
        elseif line:match("^%s*%-%-%-+%s*$") or line:match("^%s*%*%*%*+%s*$") then
            if not is_cursor then
                geul.extmark.add_conceal(NS, base, base + #line, string.rep("─", 48), "MarkdownRule", buf_id)
            end
        elseif line:sub(1, 1) == ">" then
            geul.extmark.add_span(NS, base, base + #line, "MarkdownQuote", 120, buf_id)
            if not is_cursor then
                local marker_end = line:match("^>%s*()") - 1
                geul.extmark.add_conceal(NS, base, base + marker_end, "▎ ", "MarkdownBullet", buf_id)
            end
        else
            if not is_cursor then
                local indent, check = line:match("^(%s*)%- %[([ xX])%] ")
                if indent and check then
                    local icon = check == " " and "☐ " or "☑ "
                    geul.extmark.add_conceal(NS, base + #indent, base + #indent + 6, icon, "MarkdownBullet", buf_id)
                else
                    indent = line:match("^(%s*)[%-%*] ")
                    if indent then
                        geul.extmark.add_conceal(NS, base + #indent, base + #indent + 2, "• ", "MarkdownBullet", buf_id)
                    end
                end
            end
            render_inline(buf_id, line, base, is_cursor)
        end
    end
end

local function may_have_indented_code(line)
    return line:find("^    ") ~= nil
        or line:find("^ *\t") ~= nil
        or line:find("^[ \t>]*>[ \t]?    ") ~= nil
        or line:find("^[ \t>]*> *\t") ~= nil
end

local function scan_fences(st, lines)
    local block
    for idx, line in ipairs(lines) do
        local line0 = idx - 1
        if block then
            st.line_to_block[line0] = #st.blocks
            local prefix = parse_close_fence(line, block)
            if prefix then
                block.close_line = line0
                block.close_prefix = prefix
                block.body_end = line0
                block = nil
            end
        else
            block = parse_open_fence(line)
            if block then
                block.open_line = line0
                block.body_end = #lines
                st.blocks[#st.blocks + 1] = block
                st.line_to_block[line0] = #st.blocks
            elseif not st.maybe_indented and may_have_indented_code(line) then
                st.maybe_indented = true
            end
        end
    end
end

local function line_at_byte(buf_id, limit, byte)
    local lo, hi = 0, limit
    while lo + 1 < hi do
        local mid = math.floor((lo + hi) / 2)
        if geul.buf.line_start_byte(buf_id, mid) <= byte then
            lo = mid
        else
            hi = mid
        end
    end
    return lo
end

local function indented_code_lines(buf_id, st, lines_cache)
    local indented = {}
    if geul.ts.buffer_language(buf_id) ~= "markdown" then
        return indented
    end
    local limit_byte = geul.buf.line_start_byte(buf_id, st.limit)
    local ok, captures = pcall(geul.ts.query, buf_id, "(indented_code_block) @code", 0, limit_byte)
    if not ok then
        return indented
    end
    for _, cap in ipairs(captures) do
        if cap.start_byte < limit_byte and cap.start_byte < cap.end_byte then
            local first = line_at_byte(buf_id, st.limit, cap.start_byte)
            local last = line_at_byte(buf_id, st.limit, math.min(cap.end_byte, limit_byte) - 1)
            local lines = lines_cache or geul.buf.get_lines(buf_id, first, last + 1)
            local offset = lines_cache and 0 or first
            for line0 = first, last do
                if not st.line_to_block[line0] and lines[line0 - offset + 1]:find("%S") then
                    indented[line0] = true
                end
            end
        end
    end
    return indented
end

local function clear_buffer(buf_id)
    geul.extmark.clear(NS, buf_id)
    geul.extmark.clear(CODE_NS, buf_id)
    buf_state[buf_id] = nil
end

local function refresh_buffer(buf_id)
    if not M.enabled or not is_markdown(buf_id) then
        if buf_state[buf_id] then
            clear_buffer(buf_id)
        end
        return
    end

    clear_buffer(buf_id)
    local cur = geul.cursor.get(buf_id)
    local total = geul.buf.line_count(buf_id)
    local st = {
        cur_line = cur and cur.line or -1,
        line_count = total,
        limit = math.min(total, MAX_LINES),
        revision = geul.buf.revision(buf_id),
        md_attached = geul.ts.buffer_language(buf_id) == "markdown",
        blocks = {},
        line_to_block = {},
    }
    local lines = geul.buf.get_lines(buf_id, 0, st.limit)
    scan_fences(st, lines)
    st.indented_code_lines = st.maybe_indented and indented_code_lines(buf_id, st, lines) or {}
    st.maybe_indented = st.maybe_indented or next(st.indented_code_lines) ~= nil
    for idx, line in ipairs(lines) do
        render_line(buf_id, idx - 1, line, idx - 1 == st.cur_line, st)
    end
    for _, block in ipairs(st.blocks) do
        highlight_code_block(buf_id, block, lines)
    end
    buf_state[buf_id] = st
end

function M.refresh(buf_id)
    buf_id = buf_id and buf_id ~= 0 and buf_id or geul.buf.current()
    markdown_buffers[buf_id] = nil
    refresh_buffer(buf_id)
end

local function refresh_if_stale(buf_id)
    markdown_buffers[buf_id] = nil
    if not M.enabled or not is_markdown(buf_id) then
        if buf_state[buf_id] then
            clear_buffer(buf_id)
        end
        return
    end
    local st = buf_state[buf_id]
    local md_attached = geul.ts.buffer_language(buf_id) == "markdown"
    if st and st.revision == geul.buf.revision(buf_id) and st.md_attached == md_attached then
        return
    end
    refresh_buffer(buf_id)
end

local function update_line(buf_id, st, line0, is_cursor, line)
    if line0 < 0 or line0 >= st.limit then
        return
    end
    line = line or geul.buf.get_lines(buf_id, line0, line0 + 1)[1]
    if line then
        local base = geul.buf.line_start_byte(buf_id, line0)
        geul.extmark.clear_range(NS, base, base + #line, buf_id)
        render_line(buf_id, line0, line, is_cursor, st, base)
    end
end

local function update_indented_code(buf_id, st, cur_line, edited_line)
    local old = st.indented_code_lines
    local new = indented_code_lines(buf_id, st)
    st.indented_code_lines = new
    st.maybe_indented = st.maybe_indented or next(new) ~= nil
    for line0 in pairs(old) do
        if line0 ~= edited_line and not new[line0] then
            update_line(buf_id, st, line0, line0 == cur_line)
        end
    end
    for line0 in pairs(new) do
        if line0 ~= edited_line and not old[line0] then
            update_line(buf_id, st, line0, line0 == cur_line)
        end
    end
end

function M.markdown_attached(buf_id)
    local st = buf_state[buf_id]
    if st then
        st.md_attached = true
        if st.maybe_indented then
            update_indented_code(buf_id, st, st.cur_line)
        end
    end
end

local function update_cursor_line(buf_id, st, line0, is_cursor)
    local block = st.blocks[st.line_to_block[line0]]
    if (not block or line0 == block.open_line or line0 == block.close_line or block.quote_depth > 0)
        and not st.indented_code_lines[line0]
    then
        update_line(buf_id, st, line0, is_cursor)
    end
end

local function cursor_moved(buf_id)
    if not M.enabled or not is_markdown(buf_id) then
        return
    end
    local st = buf_state[buf_id]
    if not st then
        return
    end
    local cur = geul.cursor.get(buf_id)
    if not cur or st.cur_line == cur.line then
        return
    end
    update_cursor_line(buf_id, st, st.cur_line, false)
    update_cursor_line(buf_id, st, cur.line, true)
    st.cur_line = cur.line
end

local function text_changed(buf_id)
    if not M.enabled or not is_markdown(buf_id) then
        return
    end
    local st = buf_state[buf_id]
    if not st or geul.buf.line_count(buf_id) ~= st.line_count then
        refresh_buffer(buf_id)
        return
    end
    local cur = geul.cursor.get(buf_id)
    if not cur or cur.line >= st.limit then
        return
    end
    local line0 = cur.line
    local line = geul.buf.get_lines(buf_id, line0, line0 + 1)[1]
    local block = st.blocks[st.line_to_block[line0]]
    if (block and (line0 == block.open_line or line0 == block.close_line or parse_close_fence(line, block)))
        or (not block and parse_open_fence(line))
    then
        refresh_buffer(buf_id)
        return
    end
    if not block then
        st.maybe_indented = st.maybe_indented or may_have_indented_code(line)
        if st.maybe_indented then
            update_indented_code(buf_id, st, line0, line0)
        end
    end
    st.revision = geul.buf.revision(buf_id)
    update_line(buf_id, st, line0, true, line)
    if block then
        local start_byte = geul.buf.line_start_byte(buf_id, block.open_line + 1)
        local end_byte = geul.buf.line_start_byte(buf_id, block.body_end)
        geul.extmark.clear_range(CODE_NS, start_byte, end_byte, buf_id)
        highlight_code_block(buf_id, block)
    end
end

function M.toggle()
    M.enabled = not M.enabled
    for _, id in ipairs(geul.buf.list()) do
        M.refresh(id)
    end
    geul.notify("Markview: " .. (M.enabled and "enabled" or "disabled"))
end

function M.split_preview()
    M.enabled = true
    geul.pane.split("vertical")
    M.refresh(0)
end

function M.setup()
    geul.off("geul.markview")
    for _, ev_name in ipairs({ "BufNew", "BufRead", "FileType" }) do
        geul.on(ev_name, function(ev)
            if ev and ev.buffer then
                refresh_if_stale(ev.buffer)
            end
        end, { group = "geul.markview" })
    end
    geul.on("CursorMoved", function(ev)
        if ev and ev.buffer then
            cursor_moved(ev.buffer)
        end
    end, { group = "geul.markview" })
    geul.on("TextChanged", function(ev)
        if ev and ev.buffer then
            text_changed(ev.buffer)
        end
    end, { group = "geul.markview" })
    geul.on("BufWritePost", function(ev)
        if ev and ev.buffer then
            local id = ev.buffer
            local was_markdown = markdown_buffers[id]
            markdown_buffers[id] = nil
            if is_markdown(id) ~= was_markdown then
                refresh_buffer(id)
            end
        end
    end, { group = "geul.markview" })
    geul.on("BufDelete", function(ev)
        if ev and ev.buffer then
            clear_buffer(ev.buffer)
            markdown_buffers[ev.buffer] = nil
        end
    end, { group = "geul.markview" })

    geul.cmd.ex("MarkviewToggle", function() M.toggle() end, { desc = "Toggle GUI Markdown rendering" })
    geul.cmd.ex("MarkviewSplit", function() M.split_preview() end, { desc = "Split Markdown preview" })

    geul.keymap.set("n", "<leader>mm", function() M.toggle() end, { desc = "Toggle Markview" })
    geul.keymap.set("n", "<leader>ms", function() M.split_preview() end, { desc = "Markview split preview" })

    for _, id in ipairs(geul.buf.list()) do
        M.refresh(id)
    end
end

return M
