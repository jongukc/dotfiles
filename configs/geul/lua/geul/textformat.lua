-- `gq{motion}`, `gqq`, Visual `gq`: format lines to `textwidth`, like Vim's
-- `gq`. Paragraphs (separated by blank lines) are refilled; each keeps its
-- first line's indentation and comment leader (`--`, `//`, `#`, ...), and the
-- wrapped lines continue them. In LaTeX the AST-aware formatter of
-- `geul.syntax` refills each paragraph, leaving math, tables, and verbatim
-- alone. With `textwidth` 0 the width is 79, as in Vim.

local M = {}

local function escape(s)
    return (s:gsub("([%^%$%(%)%%%.%[%]%*%+%-%?])", "%%%1"))
end

--- The width `gq` formats to in `buf`.
function M.width(buf)
    local tw = geul.bopt.get(buf, "textwidth") or geul.opt.get("textwidth") or 0
    if type(tw) ~= "number" or tw <= 0 then
        return 79
    end
    return tw
end

local function count_columns(text)
    local width = 0
    for _, cp in utf8.codes(text) do
        local wide = (cp >= 0x1100 and cp <= 0x115F) -- Hangul Jamo
            or (cp >= 0x2329 and cp <= 0x232A)
            or (cp >= 0x2E80 and cp <= 0xA4CF and cp ~= 0x303F) -- CJK, kana, Yi
            or (cp >= 0xA960 and cp <= 0xA97C)
            or (cp >= 0xAC00 and cp <= 0xD7A3) -- Hangul syllables
            or (cp >= 0xF900 and cp <= 0xFAFF)
            or (cp >= 0xFE10 and cp <= 0xFE19)
            or (cp >= 0xFE30 and cp <= 0xFE6F)
            or (cp >= 0xFF01 and cp <= 0xFF60)
            or (cp >= 0xFFE0 and cp <= 0xFFE6)
            or (cp >= 0x1B000 and cp <= 0x1B2FF)
            or (cp >= 0x20000 and cp <= 0x3FFFD)
        width = width + (wide and 2 or 1)
    end
    return width
end

function M.display_width(text)
    local ok, width = pcall(count_columns, text)
    return ok and width or #text
end

-- `(leader, text)` of a line: indentation plus the comment leader and the
-- space after it, and the rest.
local function split_leader(line, comment)
    local indent, rest = line:match("^(%s*)(.*)$")
    if comment and comment ~= "" then
        local lead, text = rest:match("^(" .. escape(comment) .. "+%s?)(.*)$")
        if lead then
            return indent .. lead, text
        end
    end
    return indent, rest
end

--- Refills `lines` (a list of strings) to `width`; returns the new list.
function M.fill(lines, width, comment)
    local out = {}
    local para_leader, words = nil, {}
    local function flush()
        if not para_leader then
            return
        end
        local cur = para_leader
        local leader_width = M.display_width(para_leader)
        local cur_width = leader_width
        local has_word = false
        for _, w in ipairs(words) do
            local word_width = M.display_width(w)
            if has_word and cur_width + 1 + word_width > width then
                out[#out + 1] = cur
                cur = para_leader .. w
                cur_width = leader_width + word_width
            elseif has_word then
                cur = cur .. " " .. w
                cur_width = cur_width + 1 + word_width
            else
                cur = cur .. w
                cur_width = cur_width + word_width
            end
            has_word = true
        end
        if has_word then
            out[#out + 1] = cur
        end
        para_leader, words = nil, {}
    end
    for _, line in ipairs(lines) do
        local leader, text = split_leader(line, comment)
        if not text:match("%S") then
            -- A blank line (or a bare comment leader) ends the paragraph.
            flush()
            out[#out + 1] = line
        else
            if para_leader and leader:gsub("%s+$", "") ~= para_leader:gsub("%s+$", "") then
                flush()
            end
            if not para_leader then
                para_leader = leader
            end
            for w in text:gmatch("%S+") do
                words[#words + 1] = w
            end
        end
    end
    flush()
    return out
end

local function is_latex(buf)
    local ft = geul.buf.filetype(buf)
    if ft == "latex" or ft == "tex" then
        return true
    end
    return (geul.buf.path(buf) or ""):lower():match("%.tex$") ~= nil
end

--- Formats lines `s`..`e` (0-based, inclusive) of `buf`.
function M.format_lines(buf, s, e)
    buf = (buf == nil or buf == 0) and geul.buf.current() or buf
    local width = M.width(buf)
    if is_latex(buf) then
        -- Bottom-up (earlier line numbers stay valid), one block of prose at a
        -- time: the formatter reports where the block it handled starts.
        local syntax = require("geul.syntax")
        local before = geul.buf.line_count(buf)
        local line = e
        while line >= s do
            geul.cursor.set(line, 0, buf)
            local start = syntax.tex_format_paragraph(buf, width, true, s, line)
            line = math.min(start or line, line) - 1
        end
        local last = math.max(s, e + geul.buf.line_count(buf) - before)
        geul.cursor.set(last, 0, buf)
        return
    end
    local lines = geul.buf.get_lines(buf, s, e + 1)
    local comment = require("geul.vim").comment_prefix(buf, true)
    local out = M.fill(lines, width, comment)
    geul.buf.set_lines(buf, s, e + 1, out)
    -- As in Vim, the cursor ends on the last formatted line.
    local last = s + math.max(#out, 1) - 1
    local text = geul.buf.get_lines(buf, last, last + 1)[1] or ""
    geul.cursor.set(last, #(text:match("^%s*")), buf)
end

-- The range JSON `register_operator` passes.
local function parse_range(json)
    if type(json) ~= "string" then
        return nil
    end
    local buf = tonumber(json:match('"buf"%s*:%s*(%d+)')) or 0
    local s = tonumber(json:match('"start_line"%s*:%s*(%d+)'))
    local e = tonumber(json:match('"end_line"%s*:%s*(%d+)'))
    if s and e then
        return buf, s, e
    end
end

function M.setup()
    geul.vim.register_operator("gq", function(json)
        local buf, s, e = parse_range(json)
        if buf then
            M.format_lines(buf, s, e)
        end
    end, { desc = "Format lines to textwidth" })
end

return M
