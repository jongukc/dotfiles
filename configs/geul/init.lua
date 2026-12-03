-- Geul configuration.
-- Nothing in this directory is compiled into Rust; edit any file here and
-- reload live (`:reload` / Ctrl+,) to change themes, syntax, or behavior.

-- Theme: the one last chosen with the theme picker (`Space s t`, `:Themes`)
-- or `:colorscheme {name}`, else `default`. Themes live in `themes/`.
require("geul.colorscheme").setup({ default = "dalbit" })

-- Starter core options (`:help config` lists them all).
geul.opt.set(
    "font_family",
    "MonaspiceNe Nerd Font, MonaspiceNe Nerd Font Mono, MonaspiceNe NF, MonaspiceNe NFM, Monaspace Neon, JetBrainsMono Nerd Font Mono"
)
geul.opt.set("font_features", "calt,liga,ss01,ss02,ss03,ss04,ss05,ss06,ss07,ss08,ss09,ss10")
geul.opt.set("font_size", 16)
geul.opt.set("timeoutlen", 300)
geul.opt.set("number", true)
geul.opt.set("relativenumber", true)
geul.opt.set("tabstop", 4)
geul.opt.set("shiftwidth", 4)
geul.opt.set("expandtab", true)
geul.opt.set("wrap", false)
geul.opt.set("linebreak", true)
geul.opt.set("breakindent", true)
geul.opt.set("scrolloff", 4)
geul.opt.set("sidescrolloff", 8) -- columns kept visible beside the cursor on long lines
geul.opt.set("clipboard", "unnamedplus") -- sync unnamed yanks/deletes/puts with the system clipboard ("" disables)
geul.opt.set("esc_nohlsearch", true) -- Esc in Normal mode clears search highlighting
geul.opt.set("textwidth", 80) -- `gq` formats to this width
geul.opt.set("colorcolumn", "+1") -- a ruler just past textwidth ("" hides it)
geul.opt.set("ui_style", "tui") -- "tui" (Neovim-like grid) or "gui"
geul.opt.set("titlebar_left", "workspace,branch,file") -- add "buffers" for buffer tabs
geul.opt.set("titlebar_center", "windows")
geul.opt.set("titlebar_right", "")

-- General keymaps (all policy lives in Lua, inspectable via `<leader>sk`).
local map = geul.keymap.set

-- Save / quit / reload
map("n", "<leader>w", "buffer.save", { desc = "Save buffer" })
map("n", "<leader>rr", "config.reload", { desc = "Reload Lua config" })

-- Buffers: <Tab> cycles, <leader>x closes, <leader>b starts an empty one.
map("n", "<Tab>", "buffer.next", { desc = "Next buffer" })
map("n", "<S-Tab>", "buffer.prev", { desc = "Previous buffer" })
map("n", "<leader>x", "buffer.delete", { desc = "Close buffer" })
map("n", "<leader>b", "buffer.new", { desc = "New buffer" })

-- Splits
map("n", "<leader>\\", "pane.split_vertical", { desc = "Split vertically" })
map("n", "<leader>v", "pane.split_vertical", { desc = "Split vertically" })
map("n", "<leader>-", "pane.split_horizontal", { desc = "Split horizontally" })
map("n", "<leader>se", "pane.equalize", { desc = "Equalize splits" })
map("n", "<leader>xs", "pane.close", { desc = "Close split" })

-- `<leader>t` alone (after `timeoutlen`) opens a terminal in this pane, like
-- Neovim's `:terminal`; Ctrl+W Ctrl+N or Ctrl+\ Ctrl+N then gives Normal mode
-- over its output and `i` returns to the shell. Ctrl+` toggles a bottom panel.
map("n", "<leader>t", "term.here", { desc = "Terminal in this pane" })
-- Windows (tmux-style, each with its own panes; numbered in the title bar).
-- `Alt+1`..`Alt+9` go to a window directly.
map("n", "<leader>to", "window.new", { desc = "New window" })
map("n", "<leader>tx", "window.close", { desc = "Close window" })
map("n", "<leader>tn", "window.next", { desc = "Next window" })
map("n", "<leader>tp", "window.prev", { desc = "Previous window" })

-- Toggle line wrapping in the focused pane.
map("n", "<leader>lw", function()
    local pane = geul.pane.current()
    local on = geul.wopt.get(pane, "wrap")
    geul.wopt.set(pane, "wrap", not on)
    geul.notify("wrap " .. (on and "off" or "on"))
end, { desc = "Toggle wrap" })

-- Editing: `x` does not clobber the unnamed register, pasting over a selection
-- keeps the yanked text, and indenting keeps the selection. (A count or a
-- pending operator sends the key straight to Vim, so `3x`, `rx`, `fn` work.)
map("n", "x", function()
    geul.vim.feedkeys('"_x')
end, { desc = "Delete character (no yank)" })

-- 0-based line containing byte `b`.
local function line_of_byte(buf, b)
    local lo, hi = 0, geul.buf.line_count(buf) - 1
    while lo < hi do
        local mid = (lo + hi + 1) // 2
        if geul.buf.line_start_byte(buf, mid) <= b then
            lo = mid
        else
            hi = mid - 1
        end
    end
    return lo
end

-- `"_dP`, but with `p` when the selection reaches the end of its line (or the
-- buffer), where `P` would paste one character/line too early.
map({ "v", "V" }, "p", function()
    local cur = geul.cursor.get()
    local buf = geul.buf.current()
    local last = math.max(cur.byte, cur.anchor or cur.byte)
    local line = line_of_byte(buf, last)
    local put = "P"
    if geul.vim.mode() == "V" then
        if line >= geul.buf.line_count(buf) - 1 then
            put = "p"
        end
    else
        local text = geul.buf.get_lines(buf, line, line + 1)[1] or ""
        local last_char = (utf8.offset(text, -1) or 1) - 1
        if text == "" or last - geul.buf.line_start_byte(buf, line) >= last_char then
            put = "p"
        end
    end
    geul.vim.feedkeys('"_d' .. put)
end, { desc = "Paste over selection (keep register)" })

-- `>`/`<` in Visual mode re-select the lines afterwards (`>gv`).
local function shift_keep(key)
    return function()
        local cur = geul.cursor.get()
        if not cur then
            return
        end
        local buf = geul.buf.current()
        local anchor_line = line_of_byte(buf, cur.anchor or cur.byte)
        -- `1>` keeps the key away from this mapping (a count goes to Vim).
        geul.vim.feedkeys(string.format("1%s%dGV%dG", key, anchor_line + 1, cur.line + 1))
    end
end
map({ "v", "V" }, ">", shift_keep(">"), { desc = "Indent and keep selection" })
map({ "v", "V" }, "<lt>", shift_keep("<lt>"), { desc = "Dedent and keep selection" })

-- Scrolling and search keep the cursor line centered.
map("n", "<C-d>", function()
    geul.cmd.exec("view.scroll_half_down")
    geul.vim.feedkeys("zz")
end, { desc = "Half page down (centered)" })
map("n", "<C-u>", function()
    geul.cmd.exec("view.scroll_half_up")
    geul.vim.feedkeys("zz")
end, { desc = "Half page up (centered)" })
map("n", "n", function()
    geul.vim.feedkeys("1nzz")
end, { desc = "Next match (centered)" })
map("n", "N", function()
    geul.vim.feedkeys("1Nzz")
end, { desc = "Previous match (centered)" })

-- Vim editing policy (comments, autopairs, sleuth, multi-cursor, which-key).
require("geul.vim").setup()
require("geul.gotofile").setup()
require("geul.hostfile").setup()
require("geul.textformat").setup()

-- Tree-sitter syntax, decorations, and the Korean 2-beolsik IME.
require("geul.syntax").setup()
require("geul.ui").setup()
require("geul.korean_ime").setup()

-- Special buffers and navigation (Oil, pickers, Git, UndoTree, Markview).
require("geul.oil").setup()
require("geul.picker").setup()
require("geul.git").setup()
require("geul.undotree").setup()
require("geul.markview").setup()

-- LaTeX workflow on top of the native PDF viewer and terminal.
require("geul.latex").setup()

-- Language servers, diagnostics, completion, snippets, and format-on-save.
require("geul.lsp").setup()
-- The completion popup opens by itself as you type (`:AutocompleteToggle`).
require("geul.autocomplete").setup()

-- Config Mode (`Ctrl+,`, hot-reload on save) and the workspace/SSH switcher (`Ctrl+Shift+O`).
require("geul.config_mode").setup()
