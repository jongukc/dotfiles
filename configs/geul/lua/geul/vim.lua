-- Pure-Lua Vim editing policy (`PLAN.md` Section 4 #3).
-- Skipped under `geul --clean`; edit and `:reload` without rebuilding Rust.

local M = {}

local COMMENT_BY_EXT = {
    rs = "//",
    rust = "//",
    c = "//",
    h = "//",
    cc = "//",
    cpp = "//",
    hpp = "//",
    js = "//",
    jsx = "//",
    javascript = "//",
    javascriptreact = "//",
    ts = "//",
    tsx = "//",
    typescript = "//",
    typescriptreact = "//",
    go = "//",
    java = "//",
    zig = "//",
    swift = "//",
    lua = "--",
    sql = "--",
    hs = "--",
    haskell = "--",
    py = "#",
    python = "#",
    sh = "#",
    bash = "#",
    zsh = "#",
    toml = "#",
    yaml = "#",
    yml = "#",
    tf = "#",
    rb = "#",
    tex = "%",
    latex = "%",
    sty = "%",
    cls = "%",
    bib = "%",
    vim = '"',
    css = "/*",
    html = "<!--",
    htm = "<!--",
}

local COMMENT_END = { ["/*"] = "*/", ["<!--"] = "-->" }

local function comment_prefix(buf_id, line_only)
    local ft = geul.buf.filetype(buf_id)
    local prefix = COMMENT_BY_EXT[ft]
    if not prefix and (not line_only or not ft or ft == "") then
        local ext = (geul.buf.path(buf_id) or ""):match("%.([^./\\]+)$")
        prefix = ext and COMMENT_BY_EXT[ext:lower()]
    end
    if line_only then
        if prefix and not COMMENT_END[prefix] then
            return prefix
        end
        return nil
    end
    return prefix or "#"
end

--- The line-comment leader for a buffer (`--`, `//`, `#`, `%`, ...).
M.comment_prefix = comment_prefix

local function escape_lua_pattern(s)
    return (s:gsub("([%^%$%(%)%%%.%[%]%*%+%-%?])", "%%%1"))
end

-- Minimal parser for the JSON object emitted by `geul.vim.register_operator`.
local function parse_op_range(json_str)
    if type(json_str) ~= "string" then
        return nil
    end
    local buf = tonumber(json_str:match('"buf"%s*:%s*(%d+)')) or 0
    local start_line = tonumber(json_str:match('"start_line"%s*:%s*(%d+)'))
    local end_line = tonumber(json_str:match('"end_line"%s*:%s*(%d+)'))
    if not start_line or not end_line then
        return nil
    end
    return { buf = buf, start_line = start_line, end_line = end_line }
end

function M.toggle_comment_lines(buf_id, start_line, end_line)
    local prefix = comment_prefix(buf_id)
    local suffix = COMMENT_END[prefix]
    local lines = geul.buf.get_lines(buf_id, start_line, end_line + 1)
    if #lines == 0 then
        return
    end

    local pat = "^(%s*)" .. escape_lua_pattern(prefix) .. " ?"
    if suffix then
        pat = pat .. "(.-) ?" .. escape_lua_pattern(suffix) .. "(%s*)$"
    end
    local all_commented = true
    local has_non_blank = false
    local min_indent = nil

    for _, line in ipairs(lines) do
        if line:match("%S") then
            has_non_blank = true
            local indent = #(line:match("^(%s*)") or "")
            if not min_indent or indent < min_indent then
                min_indent = indent
            end
            if not line:match(pat) then
                all_commented = false
            end
        end
    end

    if not has_non_blank then
        return
    end

    local updated = {}
    if all_commented then
        for i, line in ipairs(lines) do
            if line:match("%S") then
                updated[i] = (line:gsub(pat, suffix and "%1%2%3" or "%1", 1))
            else
                updated[i] = line
            end
        end
    else
        min_indent = min_indent or 0
        for i, line in ipairs(lines) do
            if line:match("%S") then
                updated[i] = line:sub(1, min_indent) .. prefix .. " " .. line:sub(min_indent + 1)
                if suffix then
                    updated[i] = updated[i] .. " " .. suffix
                end
            else
                updated[i] = line
            end
        end
    end

    geul.buf.set_lines(buf_id, start_line, end_line + 1, updated)
end

-- Sleuth-style buffer indentation detection (tabs vs 2/4 spaces).
function M.detect_indent(buf_id)
    local total = geul.buf.line_count(buf_id)
    local sample = math.min(total, 100)
    local lines = geul.buf.get_lines(buf_id, 0, sample)
    local tab_lines = 0
    local space_counts = {}

    for _, line in ipairs(lines) do
        if line:match("^\t+%S") then
            tab_lines = tab_lines + 1
        else
            local spaces = line:match("^( +)%S")
            if spaces then
                local n = #spaces
                if n == 2 or n == 4 or n == 8 then
                    space_counts[n] = (space_counts[n] or 0) + 1
                end
            end
        end
    end

    if tab_lines > 0 and tab_lines >= ((space_counts[2] or 0) + (space_counts[4] or 0)) then
        geul.bopt.set(buf_id, "expandtab", false)
        return
    end

    if (space_counts[2] or 0) > (space_counts[4] or 0) then
        geul.bopt.set(buf_id, "expandtab", true)
        geul.bopt.set(buf_id, "tabstop", 2)
        geul.bopt.set(buf_id, "shiftwidth", 2)
    elseif (space_counts[4] or 0) > 0 then
        geul.bopt.set(buf_id, "expandtab", true)
        geul.bopt.set(buf_id, "tabstop", 4)
        geul.bopt.set(buf_id, "shiftwidth", 4)
    end
end

function M.which_key(prefix)
    local entries = geul.keymap.tree("n", prefix or "<leader>")
    if #entries == 0 then
        geul.notify("no keymaps under " .. (prefix or "<leader>"))
        return
    end
    local parts = {}
    for _, item in ipairs(entries) do
        local label = (item.desc ~= "" and item.desc) or item.command
        parts[#parts + 1] = item.lhs .. " → " .. label
    end
    geul.notify(table.concat(parts, "  |  "))
end

-- Insert-mode typing aids per file type, as buffer options (the Vim engine
-- does the typing; `:help editing`). `autopairs` lists `open:close` pairs;
-- `indentopen` the characters after which `Enter` indents one level more.
-- Keyword languages describe whole lines with regular expressions (Rust
-- regex syntax, as VS Code's indentation rules): `indentpattern` (the next
-- line goes deeper), `dedentpattern` (this line closes a block: `end`,
-- `else`), and `dedentnextpattern` (the next line goes back: `return`).
M.AUTOPAIRS = "(:),[:],{:},\":\",':',`:`"
local LISP_PAIRS = "(:),[:],{:},\":\""
local SHELL = {
    -- `then`, `do`, `else`, `case x in` at the end of a line (not in a comment).
    indentpattern = [[^\s*([^#\s].*\b)?(then|do|else|in)\s*$]],
    dedentpattern = [[^\s*(fi|done|esac|else|elif)\b]],
}
M.filetype_aids = {
    python = {
        indentopen = "{[(:",
        dedentpattern = [[^\s*(else|elif|except|finally)\b]],
        dedentnextpattern = [[^\s*(return|pass|break|continue|raise)\b]],
    },
    yaml = { indentopen = "{[(:" },
    lua = {
        -- `function f()`, `if x then`, `for ... do`, `repeat`, `else` (a line
        -- that ends the block too, such as `if x then y() end`, does not).
        indentpattern = [[^\s*((local\s+)?function\b.*\)|(do|repeat|else)|[^-\s].*(\bfunction\s*\(.*\)|\b(then|do|repeat|else)))\s*$]],
        dedentpattern = [[^\s*(end|else|elseif|until)\b]],
    },
    sh = SHELL,
    bash = SHELL,
    zsh = SHELL,
    ruby = {
        indentpattern = [[^\s*((class|module|def|if|unless|case|while|until|for|begin|else|elsif|when|rescue|ensure)\b.*|.*\bdo(\s*\|[^|]*\|)?)\s*$]],
        dedentpattern = [[^\s*(end|else|elsif|when|rescue|ensure)\b]],
    },
    julia = {
        indentpattern = [[^\s*((function|if|elseif|else|for|while|let|begin|try|catch|finally|struct|mutable\s+struct|module|macro|quote)\b.*|.*\bdo(\s+[\w, ]+)?)\s*$]],
        dedentpattern = [[^\s*(end|else|elseif|catch|finally)\b]],
    },
    elixir = {
        indentpattern = [[(\bdo|->)\s*$]],
        dedentpattern = [[^\s*(end|else|catch|rescue|after)\b]],
    },
    -- `'` starts lifetimes and quotes code, not strings.
    rust = { autopairs = "(:),[:],{:},\":\",`:`" },
    lisp = { autopairs = LISP_PAIRS },
    commonlisp = { autopairs = LISP_PAIRS },
    scheme = { autopairs = LISP_PAIRS },
    racket = { autopairs = LISP_PAIRS },
    clojure = { autopairs = LISP_PAIRS },
    fennel = { autopairs = LISP_PAIRS },
}

function M.apply_filetype_aids(buf_id, filetype)
    local aids = M.filetype_aids[filetype or ""]
    if not aids then
        return
    end
    for name, value in pairs(aids) do
        if name ~= "autopairs" or geul.opt.get("autopairs") ~= "" then
            geul.bopt.set(buf_id, name, value)
        end
    end
end

function M.setup(opts)
    opts = opts or {}
    geul.off("geul.vim.sleuth")

    -- Default search & undofile ergonomics
    geul.opt.set("ignorecase", true)
    geul.opt.set("smartcase", true)
    geul.opt.set("undofile", true)

    -- Register `gc` comment operator (powers `gcc`, `gcj`, `gcip`, visual `gc`, `.`)
    geul.vim.register_operator("gc", function(args_json)
        local r = parse_op_range(args_json)
        if not r then
            return
        end
        M.toggle_comment_lines(r.buf, r.start_line, r.end_line)
    end, { desc = "Toggle comment" })

    -- Ctrl-/ toggles comment on current line
    geul.keymap.set("n", "<C-/>", function()
        local c = geul.cursor.get()
        M.toggle_comment_lines(0, c.line, c.line)
    end, { desc = "Toggle line comment" })

    -- Save & quit ergonomics
    geul.keymap.set({ "n", "i" }, "<C-s>", "buffer.save", { desc = "Save buffer" })
    geul.keymap.set("n", "<C-q>", "app.quit_force", { desc = "Quit without saving (:q!)" })
    geul.keymap.set("n", "<leader>hl", "search.clear", { desc = "Clear search highlight" })

    -- Multi-cursor bindings (`PLAN.md` Section 4 #3)
    geul.keymap.set({ "n", "v" }, "<leader>n", "cursor.add_next_match", { desc = "Add cursor at next match" })
    geul.keymap.set({ "n", "v" }, "<leader>p", "cursor.add_prev_match", { desc = "Add cursor at prev match" })
    geul.keymap.set("n", "<leader><Up>", "cursor.add_above", { desc = "Add cursor above" })
    geul.keymap.set("n", "<leader><Down>", "cursor.add_below", { desc = "Add cursor below" })
    geul.keymap.set("n", "<leader>c", "cursor.clear", { desc = "Collapse cursors" })

    -- Insert-mode typing aids, done by the Vim engine so `.`, undo, and
    -- several cursors see them: keep the indentation (`autoindent`), indent
    -- after `{` and outdent `}` (`smartindent`), and close brackets and quotes
    -- (`autopairs`; opt out with `opts.autopairs = false`).
    geul.opt.set("autoindent", true)
    geul.opt.set("smartindent", true)
    geul.opt.set("autopairs", opts.autopairs == false and "" or M.AUTOPAIRS)
    geul.off("geul.vim.aids")
    geul.on("FileType", function(ev)
        if ev and ev.buffer then
            M.apply_filetype_aids(ev.buffer, ev.filetype)
        end
    end, { group = "geul.vim.aids" })
    for _, id in ipairs(geul.buf.list()) do
        M.apply_filetype_aids(id, geul.buf.filetype(id))
    end

    -- Auto-indent detection (`vim-sleuth` parity)
    geul.on("BufRead", function(ev)
        if ev and ev.buffer then
            M.detect_indent(ev.buffer)
        end
    end, { group = "geul.vim.sleuth" })

    -- Live keymap guide (`which-key` introspection backed by core `KeymapTrie`)
    geul.cmd.ex("WhichKey", function(args)
        local p = (args and args ~= "") and args or "<leader>"
        M.which_key(p)
    end, { desc = "Show keymaps under prefix" })
    geul.keymap.set("n", "<leader>?", function()
        M.which_key("<leader>")
    end, { desc = "Show leader keymaps" })
end

return M
