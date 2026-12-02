-- Pure-Lua built-in Korean 2-beolsik (두벌식) Hangul IME + Hanja conversion
-- (`PLAN.md` Section 4 #11 & M3).
-- Works identically on Linux/Wayland, macOS, Windows, and remote SSH.
-- `<F12>` toggles English (`A `) <-> Korean (`한`); `<F9>` converts Hanja.

local M = {}

M.enabled = false

-- Choseong (19): ㄱ ㄲ ㄴ ㄷ ㄸ ㄹ ㅁ ㅂ ㅃ ㅅ ㅆ ㅇ ㅈ ㅉ ㅊ ㅋ ㅌ ㅍ ㅎ (indices 0..18)
local CHO_KEY = {
    r = 0, R = 1, s = 2, e = 3, E = 4, f = 5, a = 6, q = 7, Q = 8,
    t = 9, T = 10, d = 11, w = 12, W = 13, c = 14, z = 15, x = 16, v = 17, g = 18,
    S = 2, F = 5, A = 6, D = 11, C = 14, Z = 15, X = 16, V = 17, G = 18,
}

-- Jungseong (21): ㅏ ㅐ ㅑ ㅒ ㅓ ㅔ ㅕ ㅖ ㅗ ㅘ ㅙ ㅚ ㅛ ㅜ ㅝ ㅞ ㅟ ㅠ ㅡ ㅢ ㅣ (indices 0..20)
local JUNG_KEY = {
    k = 0, o = 1, i = 2, O = 3, j = 4, p = 5, u = 6, P = 7,
    h = 8, y = 12, n = 13, b = 17, m = 18, l = 20,
    K = 0, I = 2, J = 4, U = 6, H = 8, Y = 12, N = 13, B = 17, M = 18, L = 20,
}

-- Compound jungseong: (first_jung, second_jung) -> combined_jung
local COMBINE_JUNG = {
    [8]  = { [0] = 9, [1] = 10, [20] = 11 },   -- ㅗ + ㅏ/ㅐ/ㅣ -> ㅘ/ㅙ/ㅚ
    [13] = { [4] = 14, [5] = 15, [20] = 16 },  -- ㅜ + ㅓ/ㅔ/ㅣ -> ㅝ/ㅞ/ㅟ
    [18] = { [20] = 19 },                       -- ㅡ + ㅣ -> ㅢ
}

local SPLIT_JUNG = {
    [9] = 8, [10] = 8, [11] = 8,
    [14] = 13, [15] = 13, [16] = 13,
    [19] = 18,
}

-- Map choseong index -> jongseong index (1..27); nil if consonant cannot be jongseong (ㄸ/ㅃ/ㅉ)
local CHO_TO_JONG = {
    [0] = 1, [1] = 2, [2] = 4, [3] = 7, [5] = 8, [6] = 16, [7] = 17,
    [9] = 19, [10] = 20, [11] = 21, [12] = 22, [14] = 23, [15] = 24,
    [16] = 25, [17] = 26, [18] = 27,
}

-- Map simple jongseong index -> choseong index (for splitting when vowel follows)
local JONG_TO_CHO = {}
for cho, jong in pairs(CHO_TO_JONG) do
    JONG_TO_CHO[jong] = cho
end

-- Compound jongseong: (first_jong, second_cho) -> combined_jong
local COMBINE_JONG = {
    [1]  = { [9] = 3 },                                        -- ㄱ + ㅅ -> ㄳ
    [4]  = { [12] = 5, [18] = 6 },                             -- ㄴ + ㅈ/ㅎ -> ㄵ/ㄶ
    [8]  = { [0] = 9, [6] = 10, [7] = 11, [9] = 12, [16] = 13, [17] = 14, [18] = 15 },
    [17] = { [9] = 18 },                                       -- ㅂ + ㅅ -> ㅄ
}

-- Split compound jongseong -> { remaining_jong, next_cho }
local SPLIT_JONG = {
    [3]  = { 1, 9 },
    [5]  = { 4, 12 },
    [6]  = { 4, 18 },
    [9]  = { 8, 0 },
    [10] = { 8, 6 },
    [11] = { 8, 7 },
    [12] = { 8, 9 },
    [13] = { 8, 16 },
    [14] = { 8, 17 },
    [15] = { 8, 18 },
    [18] = { 17, 9 },
}

-- Compatibility Jamo codepoints for standalone choseong / jungseong
local CHO_COMPAT = {
    [0] = 0x3131, [1] = 0x3132, [2] = 0x3134, [3] = 0x3137, [4] = 0x3138,
    [5] = 0x3139, [6] = 0x3141, [7] = 0x3142, [8] = 0x3143, [9] = 0x3145,
    [10] = 0x3146, [11] = 0x3147, [12] = 0x3148, [13] = 0x3149, [14] = 0x314A,
    [15] = 0x314B, [16] = 0x314C, [17] = 0x314D, [18] = 0x314E,
}

-- Extensible Hanja dictionary (single syllables and common words, `<F9>`)
M.hanja_table = {
    ["글"] = "文",
    ["한"] = "韓",
    ["국"] = "國",
    ["달"] = "月",
    ["빛"] = "光",
    ["한글"] = "韓글",
    ["한국"] = "韓國",
    ["문서"] = "文書",
    ["연구"] = "硏究",
    ["논문"] = "論文",
    ["개발"] = "開發",
    ["시간"] = "時間",
    ["세계"] = "世界",
    ["언어"] = "言語",
    ["편집"] = "編輯",
    ["달빛"] = "月光",
}

-- Current syllable composition state
local state = {
    cho = nil,
    jung = nil,
    jong = 0,
}

local function compose_current()
    if state.cho ~= nil and state.jung ~= nil then
        local cp = 0xAC00 + (state.cho * 21 + state.jung) * 28 + state.jong
        return utf8.char(cp)
    elseif state.cho ~= nil then
        return utf8.char(CHO_COMPAT[state.cho])
    elseif state.jung ~= nil then
        return utf8.char(0x314F + state.jung)
    end
    return nil
end

local function reset_state()
    state.cho = nil
    state.jung = nil
    state.jong = 0
end

local function flush_preedit()
    local s = compose_current()
    reset_state()
    return s
end

local function feed_jamo(ch)
    local cho = CHO_KEY[ch]
    local jung = JUNG_KEY[ch]
    if cho == nil and jung == nil then
        return nil, nil, false
    end

    local commit = nil

    if cho ~= nil then
        if state.cho == nil and state.jung == nil then
            state.cho = cho
        elseif state.cho ~= nil and state.jung == nil then
            -- Commit standalone consonant, start new consonant
            commit = compose_current()
            reset_state()
            state.cho = cho
        elseif state.cho == nil and state.jung ~= nil then
            commit = compose_current()
            reset_state()
            state.cho = cho
        elseif state.jong == 0 then
            local jong = CHO_TO_JONG[cho]
            if jong then
                state.jong = jong
            else
                commit = compose_current()
                reset_state()
                state.cho = cho
            end
        else
            local combined = COMBINE_JONG[state.jong] and COMBINE_JONG[state.jong][cho]
            if combined then
                state.jong = combined
            else
                commit = compose_current()
                reset_state()
                state.cho = cho
            end
        end
    else
        -- Vowel input (`jung`)
        if state.cho == nil and state.jung == nil then
            state.jung = jung
        elseif state.cho ~= nil and state.jung == nil then
            state.jung = jung
        elseif state.cho == nil and state.jung ~= nil then
            local combined = COMBINE_JUNG[state.jung] and COMBINE_JUNG[state.jung][jung]
            if combined then
                state.jung = combined
            else
                commit = compose_current()
                reset_state()
                state.jung = jung
            end
        elseif state.jong == 0 then
            local combined = COMBINE_JUNG[state.jung] and COMBINE_JUNG[state.jung][jung]
            if combined then
                state.jung = combined
            else
                commit = compose_current()
                reset_state()
                state.jung = jung
            end
        else
            -- Split jongseong into next syllable's choseong!
            local split = SPLIT_JONG[state.jong]
            local next_cho
            if split then
                state.jong = split[1]
                next_cho = split[2]
            else
                next_cho = JONG_TO_CHO[state.jong]
                state.jong = 0
            end
            commit = compose_current()
            reset_state()
            state.cho = next_cho
            state.jung = jung
        end
    end

    return commit, compose_current(), true
end

local function handle_backspace()
    if state.cho == nil and state.jung == nil then
        return false
    end
    if state.jong ~= 0 then
        local split = SPLIT_JONG[state.jong]
        state.jong = split and split[1] or 0
    elseif state.jung ~= nil then
        local prev_j = SPLIT_JUNG[state.jung]
        state.jung = prev_j -- nil if simple vowel
    else
        state.cho = nil
    end
    return true
end

function M.toggle()
    local flushed = flush_preedit()
    M.enabled = not M.enabled
    geul.ime.set_preedit(nil)
    geul.ime.set_label(M.enabled and "한" or "A ")
    return flushed
end

local function replace_with_hanja(cur, line, first, last, hanja, under_cursor)
    local prefix = line:sub(1, first - 1)
    local new_line = prefix .. hanja .. line:sub(last + 1)
    local col = (utf8.len(prefix) or #prefix) + (utf8.len(hanja) or #hanja)
    geul.buf.set_lines(0, cur.line, cur.line + 1, { new_line })
    geul.cursor.set(cur.line, under_cursor and math.max(0, col - 1) or col)
    return { handled = true }
end

function M.convert_hanja()
    local mode = geul.vim.mode()
    if mode ~= "i" and mode ~= "n" then
        return nil
    end

    local cur = geul.cursor.get()
    local cur_pre = compose_current()
    if not cur then
        return { handled = true, preedit = cur_pre }
    end
    local line = geul.buf.get_lines(0, cur.line, cur.line + 1)[1] or ""
    local local_byte = cur.byte - geul.buf.line_start_byte(0, cur.line)

    if cur_pre then
        local prefix = line:sub(1, local_byte)
        local first = utf8.offset(prefix, -1)
        local pair = first and M.hanja_table[prefix:sub(first) .. cur_pre]
        if pair then
            reset_state()
            return replace_with_hanja(cur, line, first, local_byte, pair)
        end
        local hanja = M.hanja_table[cur_pre]
        if hanja then
            reset_state()
            return { handled = true, commit = hanja }
        end
        return { handled = true, preedit = cur_pre }
    end

    local function convert_suffix(last, under_cursor)
        local prefix = line:sub(1, last)
        for nchars = 2, 1, -1 do
            local first = utf8.offset(prefix, -nchars)
            local hanja = first and M.hanja_table[prefix:sub(first)]
            if hanja then
                return replace_with_hanja(cur, line, first, last, hanja, under_cursor)
            end
        end
    end

    if mode == "n" and local_byte < #line then
        local next_byte = utf8.offset(line, 2, local_byte + 1) or (#line + 1)
        local converted = convert_suffix(next_byte - 1, true)
        if converted then
            return converted
        end
    end
    return convert_suffix(local_byte) or { handled = true }
end

local function is_composing_mode(mode)
    return mode == "i" or mode == "R" or mode == "c" or mode == "/"
end

local function clear_preedit()
    reset_state()
    geul.ime.set_preedit(nil)
end

function M.on_key(ev)
    -- `<F12>` toggles 한/영 in any mode
    if ev.key == "F12" and not ev.ctrl and not ev.alt then
        local flushed = M.toggle()
        return { handled = true, commit = flushed, preedit = nil }
    end

    -- `<F9>` converts Hanja in Insert/Normal mode
    if ev.key == "F9" and not ev.ctrl and not ev.alt then
        return M.convert_hanja()
    end

    if not M.enabled then
        return nil
    end

    -- Only compose Hangul in Insert, Replace, Command, or Search mode
    if not is_composing_mode(ev.mode) then
        return nil
    end

    -- Ctrl/Alt shortcuts flush preedit and pass through
    if ev.ctrl or ev.alt then
        local flushed = flush_preedit()
        if flushed then
            return { handled = true, commit = flushed, preedit = nil, passthrough = true }
        end
        return nil
    end

    if ev.key == "Backspace" then
        if handle_backspace() then
            return { handled = true, preedit = compose_current() }
        end
        return nil
    end

    if ev.char and #ev.char == 1 and (CHO_KEY[ev.char] ~= nil or JUNG_KEY[ev.char] ~= nil) then
        local commit, preedit, ok = feed_jamo(ev.char)
        if ok then
            return { handled = true, commit = commit, preedit = preedit }
        end
    end

    -- Non-jamo key (Space, Enter, Esc, punctuation, digits): flush preedit & pass through!
    local flushed = flush_preedit()
    if flushed then
        return { handled = true, commit = flushed, preedit = nil, passthrough = true }
    end
    return nil
end

function M.setup(opts)
    geul.off("geul.korean_ime")
    opts = opts or {}
    M.enabled = opts.enabled or false
    clear_preedit()
    geul.ime.set_label(M.enabled and "한" or "A ")
    geul.ime.register(M.on_key)
    geul.on("ModeChanged", function(ev)
        if ev and is_composing_mode(ev.from) then
            clear_preedit()
        end
    end, { group = "geul.korean_ime" })
    geul.on("PaneFocusChanged", clear_preedit, { group = "geul.korean_ime" })
    geul.cmd.register("ime.toggle", function()
        local flushed = M.toggle()
        local mode = geul.vim.mode()
        if flushed and flushed ~= "" and (mode == "i" or mode == "R") then
            geul.buf.insert_at_cursor(flushed)
        end
    end, { desc = "Toggle Korean 2-beolsik IME" })
end

return M
