-- Completion as you type.
--
-- The popup opens by itself once a word starts (or after `.`, `->`, `::`)
-- with words from the buffer and, when a language server is attached, its
-- suggestions. The server is asked in the background (`geul.lsp.complete_async`),
-- so typing never waits for it: buffer words show at once and the server's
-- items join them when they arrive. Narrowing the list as the word grows is
-- done natively by the popup; the server is only asked again for a new word,
-- or when it said its list was incomplete.
--
-- After you accept an item (`Tab` / `Enter`) or dismiss the popup (`Ctrl+e`,
-- `Esc`), it stays closed until the next word.

local M = {}

M.config = {
    enabled = true,
    -- Word characters typed before the popup opens by itself.
    min_chars = 1,
    -- Words from the current buffer (3+ characters, near the cursor).
    buffer_words = true,
    -- Ask attached language servers.
    lsp = true,
    -- Open right after these, before a word starts (member access).
    triggers = { ".", "->", "::" },
    -- File types where the popup never opens by itself, e.g. `{ markdown = true }`.
    disabled_filetypes = {},
    -- What `Enter` does in a popup that opened by itself: "moved" accepts
    -- only an item you moved to (`Ctrl+n` / `Ctrl+p`) and otherwise makes a
    -- new line; "always" accepts the highlighted item. `Tab` always accepts.
    enter = "moved",
}

-- State survives `:reload` (a pending server answer still finds it).
geul._autocomplete = geul._autocomplete or {}
local S = geul._autocomplete

local WORD_SCAN_LINES = 500
local MAX_WORDS = 300

local function eligible(buf)
    if not M.config.enabled or geul.vim.mode() ~= "i" or buf ~= geul.buf.current() then
        return false
    end
    local kind = geul.buf.kind(buf)
    if kind ~= "normal" and kind ~= "scratch" then
        return false
    end
    if M.config.disabled_filetypes[geul.buf.filetype(buf) or ""] then
        return false
    end
    -- The popup completes at the primary cursor only.
    return #geul.cursor.all(buf) == 1
end

-- The word being typed: `prefix` (word characters before the cursor), its
-- start byte, and the trigger right before it (`.` in `foo.ba|`), if any.
local function context(buf)
    local cur = geul.cursor.get(buf)
    local text = geul.buf.get_lines(buf, cur.line, cur.line + 1)[1] or ""
    local col = cur.byte - geul.buf.line_start_byte(buf, cur.line)
    local before = text:sub(1, col)
    local prefix = before:match("[%w_]+$") or ""
    local head = before:sub(1, #before - #prefix)
    local trigger
    for _, t in ipairs(M.config.triggers) do
        if head:sub(-#t) == t then
            trigger = t
            break
        end
    end
    return {
        buf = buf,
        line = cur.line,
        col = cur.col,
        prefix = prefix,
        -- The rest of the word when the cursor is inside it.
        suffix = text:sub(col + 1):match("^[%w_]*") or "",
        start = cur.byte - #prefix,
        trigger = trigger,
    }
end

-- Words near the cursor, cached per insert session (refreshed as edits pile up).
local function buffer_words(ctx)
    local buf = ctx.buf
    local rev = geul.buf.revision(buf)
    local c = S.cache
    if not (c and c.buf == buf and rev - c.rev <= 30 and math.abs(ctx.line - c.line) <= 200) then
        local current = ctx.prefix .. ctx.suffix
        local words, seen = {}, { [current] = true }
        local first = math.max(0, ctx.line - WORD_SCAN_LINES)
        for _, text in ipairs(geul.buf.get_lines(buf, first, ctx.line + WORD_SCAN_LINES + 1)) do
            for word in text:gmatch("[%a_][%w_][%w_]+") do
                if not seen[word] then
                    seen[word] = true
                    words[#words + 1] = word
                    if #words >= MAX_WORDS then
                        break
                    end
                end
            end
            if #words >= MAX_WORDS then
                break
            end
        end
        c = { buf = buf, rev = rev, line = ctx.line, words = words }
        S.cache = c
    end
    return c.words
end

local function show(ctx)
    local items, seen = {}, {}
    for _, it in ipairs(S.lsp_items or {}) do
        if it.label and not seen[it.label] then
            seen[it.label] = true
            local stem = it.filter_text or it.label:match("^([%w_]+)")
            if stem then
                seen[stem] = true
            end
            items[#items + 1] = it
        end
    end
    if M.config.buffer_words and not ctx.trigger then
        local current = ctx.prefix .. ctx.suffix
        for _, w in ipairs(buffer_words(ctx)) do
            if not seen[w] and w ~= current then
                seen[w] = true
                items[#items + 1] = { label = w, kind = "text", detail = "buffer", insert_text = w }
            end
        end
    end
    if #items == 0 then
        geul.ui.close_completion()
        return 0
    end
    return geul.ui.completion({
        prefix = ctx.prefix,
        replace_start_byte = ctx.start,
        anchor_line = ctx.line,
        anchor_col = ctx.col,
        items = items,
        enter_accepts_first = M.config.enter == "always",
    })
end

local function word_key(ctx)
    return ctx.buf .. ":" .. ctx.start
end

-- The user accepted or dismissed the popup for this word.
local function closed_here(ctx)
    local closed = geul.ui.completion_closed()
    return closed ~= nil and closed.buffer == ctx.buf and closed.replace_start_byte == ctx.start
end

local function request_lsp(ctx)
    if not M.config.lsp or not geul.lsp or not geul.lsp.complete_async then
        return
    end
    S.gen = (S.gen or 0) + 1
    local gen, key = S.gen, S.word
    geul.lsp.complete_async(ctx.buf, function(items, meta)
        if gen ~= S.gen or S.word ~= key then
            return -- a newer word took over
        end
        S.lsp_items = items
        S.incomplete = meta and meta.incomplete or false
        if not eligible(ctx.buf) then
            return
        end
        local now = context(ctx.buf)
        if word_key(now) ~= key or closed_here(now) then
            return
        end
        show(now)
    end)
end

--- Called on every text change in Insert mode.
function M.on_text_changed(buf)
    if not eligible(buf) then
        return
    end
    local ctx = context(buf)
    if ctx.prefix == "" and not ctx.trigger then
        -- Between words: nothing to complete.
        S.word = nil
        if geul.ui.completion_info() then
            geul.ui.close_completion()
        end
        return
    end
    if #ctx.prefix < M.config.min_chars and not ctx.trigger then
        return
    end
    local key = word_key(ctx)
    if S.word ~= key then
        -- A new word: ask again.
        S.word = key
        S.lsp_items = nil
        S.incomplete = false
        request_lsp(ctx)
        show(ctx)
        return
    end
    -- The same word, one character more or less.
    if closed_here(ctx) then
        return
    end
    if S.incomplete then
        request_lsp(ctx)
    end
    if not geul.ui.completion_info() then
        show(ctx)
    end
end

function M.setup(opts)
    for k, v in pairs(opts or {}) do
        M.config[k] = v
    end
    geul.off("geul.autocomplete")
    if not (geul.ui.completion_info and geul.ui.completion_closed) then
        return -- a Geul binary older than this runtime
    end
    local group = { group = "geul.autocomplete" }
    geul.on("TextChanged", function(ev)
        if ev and ev.buffer then
            M.on_text_changed(ev.buffer)
        end
    end, group)
    geul.on("ModeChanged", function(ev)
        if ev and ev.to == "i" then
            S.cache = nil -- fresh buffer words for each insert
        elseif ev and ev.from == "i" then
            S.word = nil
            S.gen = (S.gen or 0) + 1 -- late server answers are dropped
        end
    end, group)
    geul.cmd.ex("AutocompleteToggle", function()
        M.config.enabled = not M.config.enabled
        geul.notify("autocomplete " .. (M.config.enabled and "on" or "off"))
    end, { desc = "Turn completion as you type off or on" })
end

return M
