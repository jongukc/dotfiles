-- Builds a complete Geul theme from a palette, so a colorscheme is just its
-- colors (`runtime/themes/*.lua`). Every theme sets the same groups: the
-- editor chrome, Git, diagnostics, icons, Oil, Tree-sitter captures,
-- Markdown, and the terminal's 16 ANSI colors (`Terminal0`..`Terminal15`).
--
-- A theme is a table:
--
--   {
--     light = false,          -- a light background (affects defaults below)
--     palette = { ... },      -- the color slots listed in `SLOTS`
--     syntax = { ... },       -- optional: colors per syntax role (`ROLES`)
--     ui = { ... },           -- optional: cursor, mode pills, accents
--     terminal = { ... },     -- optional: 16 ANSI colors
--   }
--
-- `syntax` and `ui` values are a color string or a style table
-- (`{ fg = "#..", bold = true, italic = true }`).

local M = {}

--- Palette slots (dalbit's names): surfaces from darkest (`bg0`, the editor
--- background) to the lightest border (`bg4`), foregrounds from strongest
--- (`fg0`) to dimmest (`fg_mute`), accents, and signal backgrounds. For a
--- light theme "darkest" means the background end of the scale.
M.SLOTS = {
    "bg0", "bg_soft", "bg1", "bg2", "bg3", "bg4",
    "fg0", "fg1", "fg2", "fg_mute", "comment",
    "red", "red_bright", "orange", "yellow", "yellow_br", "green",
    "teal", "teal_br", "blue", "bright_blue", "rose", "magenta",
    "diff_add_bg", "diff_del_bg", "diff_chg_bg", "search_bg", "search_fg",
    "cursor_line", "staged_add", "staged_change", "staged_delete",
}

local function hex_to_rgb(hex)
    hex = hex:gsub("#", "")
    return tonumber(hex:sub(1, 2), 16), tonumber(hex:sub(3, 4), 16), tonumber(hex:sub(5, 6), 16)
end

--- `a` mixed into `b`: `t = 1` is `a`, `t = 0` is `b`.
function M.blend(a, b, t)
    local ar, ag, ab = hex_to_rgb(a)
    local br, bg, bb = hex_to_rgb(b)
    local function mix(x, y)
        return math.floor(x * t + y * (1 - t) + 0.5)
    end
    return string.format("#%02x%02x%02x", mix(ar, br), mix(ag, bg), mix(ab, bb))
end

--- Fills slots a palette leaves out from the ones it has.
function M.complete(p)
    local c = {}
    for k, v in pairs(p) do
        c[k] = v
    end
    c.bg_soft = c.bg_soft or c.bg1 or c.bg0
    c.bg1 = c.bg1 or c.bg_soft
    c.bg2 = c.bg2 or M.blend(c.fg0, c.bg0, 0.12)
    c.bg3 = c.bg3 or M.blend(c.fg0, c.bg0, 0.18)
    c.bg4 = c.bg4 or M.blend(c.fg0, c.bg0, 0.26)
    c.fg1 = c.fg1 or c.fg0
    c.fg2 = c.fg2 or M.blend(c.fg0, c.bg0, 0.7)
    c.fg_mute = c.fg_mute or M.blend(c.fg0, c.bg0, 0.45)
    c.comment = c.comment or c.fg_mute
    c.red_bright = c.red_bright or c.red
    c.orange = c.orange or c.red
    c.yellow_br = c.yellow_br or c.yellow
    c.teal = c.teal or c.blue
    c.teal_br = c.teal_br or c.teal
    c.bright_blue = c.bright_blue or c.blue
    c.rose = c.rose or c.magenta or c.red
    c.magenta = c.magenta or c.rose
    c.diff_add_bg = c.diff_add_bg or M.blend(c.green, c.bg0, 0.15)
    c.diff_del_bg = c.diff_del_bg or M.blend(c.red, c.bg0, 0.15)
    c.diff_chg_bg = c.diff_chg_bg or M.blend(c.yellow, c.bg0, 0.12)
    c.search_bg = c.search_bg or M.blend(c.yellow, c.bg0, 0.3)
    c.search_fg = c.search_fg or c.fg0
    c.cursor_line = c.cursor_line or M.blend(c.fg0, c.bg0, 0.05)
    c.staged_add = c.staged_add or M.blend(c.green, c.bg0, 0.6)
    c.staged_change = c.staged_change or M.blend(c.yellow, c.bg0, 0.6)
    c.staged_delete = c.staged_delete or M.blend(c.red, c.bg0, 0.6)
    return c
end

-- Syntax roles and their defaults (dalbit's choices).
local function default_syntax(c)
    return {
        comment = { fg = c.comment, italic = true },
        keyword = { fg = c.orange, bold = true },
        func = c.yellow_br,
        func_builtin = { fg = c.yellow_br, italic = true },
        string = c.green,
        number = c.teal,
        boolean = { fg = c.orange, bold = true },
        constant = c.rose,
        constant_builtin = { fg = c.rose, bold = true },
        type = c.yellow,
        type_builtin = c.yellow,
        variable = c.fg0,
        builtin = { fg = c.rose, italic = true },
        parameter = c.fg1,
        property = c.blue,
        operator = c.fg1,
        punctuation = c.fg2,
        module = c.fg1,
        tag = c.teal,
        tag_attribute = c.yellow,
        label = c.orange,
        attribute = c.rose,
        macro = c.rose,
        preproc = c.rose,
        exception = { fg = c.red, bold = true },
        escape = c.rose,
        regexp = c.teal_br,
        special = c.rose,
        heading = { fg = c.yellow_br, bold = true },
        headings = { c.yellow, c.yellow_br, c.yellow, c.green, c.blue, c.rose },
        md_headings = { c.yellow, c.yellow_br, c.teal_br, c.green },
        math = c.teal_br,
        link = c.blue,
        link_label = c.teal,
        bullet = c.orange,
    }
end

local function default_ui(c)
    return {
        cursor = c.green,
        selection = c.bg3, -- Visual selections and the selected picker row
        accent = c.blue, -- focused pane ring, directories
        match = c.yellow_br, -- picker match highlights
        modes = {
            normal = c.blue,
            insert = c.green,
            visual = c.rose,
            replace = c.red,
            command = c.yellow,
            terminal = c.teal,
            pdf = c.orange,
        },
    }
end

-- ANSI black..white, then bright. Light themes swap black and white so
-- "black" text stays dark.
local function default_terminal(c, light)
    if light then
        return {
            c.fg1, c.red, c.green, c.yellow, c.blue, c.magenta, c.teal, c.bg4,
            c.fg2, c.red_bright, c.green, c.yellow_br, c.bright_blue, c.magenta, c.teal_br, c.bg3,
        }
    end
    return {
        c.bg0, c.red, c.green_dim or c.green, c.yellow, c.blue, c.rose or c.magenta, c.teal, c.fg1,
        c.bg4, c.red_bright, c.green, c.yellow_br, c.bright_blue, c.magenta, c.teal_br, c.fg0,
    }
end

local function style(v)
    if type(v) == "table" then
        return v
    end
    return { fg = v }
end

local function merge(base, over)
    local out = {}
    for k, v in pairs(base) do
        out[k] = v
    end
    for k, v in pairs(over or {}) do
        out[k] = v
    end
    return out
end

-- `s` with attributes added (`with(s.module, { italic = true })`).
local function with(s, extra)
    return merge(style(s), extra)
end

--- Sets every highlight group from `theme` (see the top of this file).
function M.apply(theme)
    local c = M.complete(theme.palette)
    local s = merge(default_syntax(c), theme.syntax)
    local ui = merge(default_ui(c), theme.ui)
    ui.modes = merge(default_ui(c).modes, (theme.ui or {}).modes)
    local term = theme.terminal or default_terminal(c, theme.light)
    local hl = function(name, spec)
        geul.hl.set(name, spec)
    end
    geul.hl.clear()

    -- Editor chrome
    hl("Normal", { fg = c.fg0, bg = c.bg0 })
    hl("Cursor", { fg = c.bg0, bg = style(ui.cursor).fg })
    hl("Selection", { bg = style(ui.selection).fg })
    hl("StatusLine", { fg = c.fg1, bg = c.bg1 })
    hl("StatusLineSection", { fg = c.fg0, bg = c.bg3 })
    hl("TitleBar", { fg = c.fg2, bg = c.bg_soft })
    hl("Border", { fg = c.bg3 })
    hl("PaneBorderActive", { fg = style(ui.accent).fg }) -- ring around the focused pane in splits
    hl("LineNr", { fg = c.fg_mute })
    hl("CursorLine", { bg = c.cursor_line })
    hl("Search", { fg = c.search_fg, bg = c.search_bg })

    -- Mode pill of the status line: one accent per mode, background-colored text on top.
    local m = ui.modes
    hl("StatusModeNormal", { fg = c.bg0, bg = style(m.normal).fg, bold = true })
    hl("StatusModeInsert", { fg = c.bg0, bg = style(m.insert).fg, bold = true })
    hl("StatusModeVisual", { fg = c.bg0, bg = style(m.visual).fg, bold = true })
    hl("StatusModeReplace", { fg = c.bg0, bg = style(m.replace).fg, bold = true })
    hl("StatusModeCommand", { fg = c.bg0, bg = style(m.command).fg, bold = true })
    hl("StatusModeTerminal", { fg = c.bg0, bg = style(m.terminal).fg, bold = true })
    hl("StatusModePdf", { fg = c.bg0, bg = style(m.pdf).fg, bold = true })

    -- Pickers and floats (telescope-style)
    hl("PickerNormal", { fg = c.fg1, bg = c.bg_soft })
    hl("PickerBorder", { fg = c.bg4 })
    hl("PickerSelection", { bg = style(ui.selection).fg })
    hl("PickerMatch", { fg = style(ui.match).fg, bold = true })

    -- Neovim-compatible UI groups (used by `:set ui_style=tui`)
    hl("TabLine", { fg = c.fg2, bg = c.bg1 })
    hl("TabLineSel", { fg = c.fg0, bg = c.bg0, bold = true })
    hl("TabLineFill", { fg = c.fg_mute, bg = c.bg_soft })
    hl("Pmenu", { fg = c.fg1, bg = c.bg_soft })
    hl("PmenuSel", { fg = c.fg0, bg = style(ui.selection).fg, bold = true })
    hl("PmenuSbar", { bg = c.bg2 })
    hl("PmenuThumb", { bg = c.bg4 })
    hl("PmenuMatch", { fg = style(ui.match).fg, bold = true })
    hl("NormalFloat", { fg = c.fg1, bg = c.bg_soft })
    hl("FloatBorder", { fg = c.bg4, bg = c.bg_soft })
    hl("FloatTitle", { fg = style(ui.accent).fg, bg = c.bg_soft, bold = true })
    hl("WinSeparator", { fg = c.bg3, bg = c.bg0 })
    hl("StatusLineNC", { fg = c.fg_mute, bg = c.bg_soft })
    hl("MsgArea", { fg = c.fg0, bg = c.bg0 })
    hl("ModeMsg", { fg = c.fg1, bold = true })
    hl("ErrorMsg", { fg = c.red, bold = true })
    hl("WarningMsg", { fg = c.yellow, bold = true })

    -- Decorations, sticky scope & IME
    hl("IndentGuide", { fg = c.bg2 })
    hl("StickyContext", { fg = c.fg2, bg = c.bg_soft })
    hl("StickyScroll", { bg = c.bg_soft }) -- pinned scope headers (sticky scroll)
    hl("ColorColumn", { bg = c.bg_soft }) -- the `colorcolumn` ruler
    hl("StickyScrollBorder", { fg = c.bg3 }) -- rule under them
    hl("ImePreedit", { fg = c.fg0, bg = c.bg3, underline = true })
    hl("TodoHighlight", { fg = c.bg0, bg = c.yellow_br, bold = true })
    hl("FixmeHighlight", { fg = c.bg0, bg = c.red, bold = true })
    hl("NoteHighlight", { fg = c.bg0, bg = c.teal, bold = true })

    -- Diff text
    hl("DiffAdd", { fg = c.green, bg = c.diff_add_bg })
    hl("DiffChange", { fg = c.yellow, bg = c.diff_chg_bg })
    hl("DiffDelete", { fg = c.red, bg = c.diff_del_bg })
    hl("DiffText", { fg = c.yellow_br, bg = c.diff_chg_bg, bold = true })
    hl("DiffHunk", { fg = c.teal })
    hl("DiffHeader", { fg = c.fg2, bold = true })
    hl("DiffFiller", { fg = c.bg3 })

    -- Git signs (`git.lua`): unstaged in full color, staged faded; inline blame.
    hl("GitAdd", { fg = c.green, bold = true })
    hl("GitChange", { fg = c.yellow, bold = true })
    hl("GitDelete", { fg = c.red, bold = true })
    hl("GitStagedAdd", { fg = c.staged_add })
    hl("GitStagedChange", { fg = c.staged_change })
    hl("GitStagedDelete", { fg = c.staged_delete })
    hl("GitBlame", { fg = c.fg_mute, italic = true })
    -- Fugitive-style status/log/blame buffers
    hl("GitStatusHead", { fg = c.fg2 })
    hl("GitStatusBranch", { fg = c.yellow_br, bold = true })
    hl("GitStatusSection", { fg = c.orange, bold = true })
    hl("GitStatusCount", { fg = c.fg_mute })
    hl("GitStatusHelp", { fg = c.fg_mute, italic = true })
    hl("GitStatusAdded", { fg = c.green, bold = true })
    hl("GitStatusModified", { fg = c.yellow, bold = true })
    hl("GitStatusDeleted", { fg = c.red, bold = true })
    hl("GitStatusRenamed", { fg = c.blue, bold = true })
    hl("GitStatusUntracked", { fg = c.fg2, bold = true })
    hl("GitStatusConflict", { fg = c.red_bright, bold = true })
    hl("GitHash", { fg = c.rose })
    hl("GitRef", { fg = c.green, bold = true })
    hl("GitAuthor", { fg = c.blue })
    hl("GitDate", { fg = c.fg_mute })
    hl("GitGraph", { fg = c.fg_mute })
    hl("GitCommitSummary", { fg = c.fg0 })
    hl("GitCommitComment", { fg = c.comment, italic = true })

    -- Command output panel (`:messages`, `g<`, `geul.output`)
    hl("OutputTitle", { fg = style(ui.accent).fg, bold = true })
    hl("OutputWarn", { fg = c.yellow, bold = true })
    hl("OutputError", { fg = c.red, bold = true })

    -- Diagnostics & LSP
    hl("DiagnosticError", { fg = c.red, sp = c.red, undercurl = true })
    hl("DiagnosticWarn", { fg = c.yellow, sp = c.yellow, undercurl = true })
    hl("DiagnosticInfo", { fg = c.blue, sp = c.blue, undercurl = true })
    hl("DiagnosticHint", { fg = c.teal, sp = c.teal, undercurl = true })
    hl("DiagnosticUnderlineError", { sp = c.red, undercurl = true })
    hl("DiagnosticUnderlineWarn", { sp = c.yellow, undercurl = true })
    hl("DiagnosticUnderlineInfo", { sp = c.blue, undercurl = true })
    hl("DiagnosticUnderlineHint", { sp = c.teal, undercurl = true })
    hl("LspInlayHint", { fg = c.fg_mute, italic = true })
    hl("LspReferenceText", { bg = c.bg2 })

    -- File icons (`icons.lua`): every icon picks one of these accent groups.
    hl("IconRed", { fg = c.red })
    hl("IconOrange", { fg = c.orange })
    hl("IconYellow", { fg = c.yellow })
    hl("IconGreen", { fg = c.green })
    hl("IconTeal", { fg = c.teal })
    hl("IconBlue", { fg = c.blue })
    hl("IconRose", { fg = c.rose })
    hl("IconMagenta", { fg = c.magenta })
    hl("IconGray", { fg = c.fg2 })
    hl("IconDir", { fg = style(ui.accent).fg })

    -- Oil directory buffers: columns as dim decorations, permission bits colored.
    hl("OilDir", { fg = style(ui.accent).fg, bold = true })
    hl("OilFile", { fg = c.fg0 })
    hl("OilHidden", { fg = c.fg2 })
    hl("OilLink", { fg = c.teal })
    hl("OilMeta", { fg = c.fg_mute })
    hl("OilSize", { fg = c.fg2 })
    hl("OilMtime", { fg = c.fg_mute })
    hl("OilPermRead", { fg = c.yellow })
    hl("OilPermWrite", { fg = c.red })
    hl("OilPermExec", { fg = c.green })
    hl("OilPermNone", { fg = c.bg4 })
    hl("OilPermType", { fg = c.blue })

    -- Classic syntax groups (consumed by dynamic Tree-sitter `.scm` queries)
    hl("Comment", style(s.comment))
    hl("Keyword", style(s.keyword))
    hl("Function", style(s.func))
    hl("String", style(s.string))
    hl("Number", style(s.number))
    hl("Boolean", style(s.boolean))
    hl("Constant", style(s.constant))
    hl("Type", style(s.type))
    hl("Variable", style(s.variable))
    hl("Parameter", style(s.parameter))
    hl("Property", style(s.property))
    hl("Operator", style(s.operator))
    hl("Punctuation", style(s.punctuation))
    hl("Module", style(s.module))
    hl("Tag", style(s.tag))
    hl("MarkupHeading", style(s.heading))
    hl("MarkupMath", style(s.math))

    -- Tree-sitter standard `@capture` links (hierarchical fallback resolves `@keyword.return` -> `@keyword`, etc.)
    hl("@comment", { link = "Comment" })
    hl("@keyword", { link = "Keyword" })
    hl("@function", { link = "Function" })
    hl("@constructor", { link = "Type" })
    hl("@string", { link = "String" })
    hl("@character", { link = "String" })
    hl("@number", { link = "Number" })
    hl("@boolean", { link = "Boolean" })
    hl("@constant", { link = "Constant" })
    hl("@type", { link = "Type" })
    hl("@variable", { link = "Variable" })
    hl("@variable.parameter", { link = "Parameter" })
    hl("@variable.member", { link = "Property" })
    hl("@property", { link = "Property" })
    hl("@field", { link = "Property" })
    hl("@operator", { link = "Operator" })
    hl("@punctuation", { link = "Punctuation" })
    hl("@module", { link = "Module" })
    hl("@namespace", { link = "Module" })
    hl("@tag", { link = "Tag" })
    hl("@markup.heading", { link = "MarkupHeading" })
    hl("@markup.math", { link = "MarkupMath" })
    hl("@markup.link", with(s.link, { underline = true }))
    hl("@markup.raw", { link = "String" })
    hl("@label", style(s.label))
    hl("@attribute", style(s.attribute))

    -- Finer nvim-treesitter captures used by the shipped queries. Anything not
    -- listed falls back along the dot hierarchy (`@keyword.return` -> `@keyword`).
    hl("@none", { fg = c.fg0 })
    hl("@conceal", { fg = c.fg2 })
    hl("@variable.builtin", style(s.builtin))
    hl("@variable.parameter.builtin", style(s.builtin))
    hl("@constant.builtin", style(s.constant_builtin))
    hl("@constant.macro", style(s.macro))
    hl("@module.builtin", with(s.module, { italic = true }))
    hl("@type.builtin", style(s.type_builtin))
    hl("@type.definition", { link = "Type" })
    hl("@attribute.builtin", with(s.attribute, { italic = true }))
    hl("@function.builtin", style(s.func_builtin))
    hl("@function.macro", style(s.macro))
    hl("@keyword.directive", style(s.preproc))
    hl("@keyword.exception", style(s.exception))
    hl("@keyword.debug", { fg = c.red })
    hl("@string.escape", style(s.escape))
    hl("@string.regexp", style(s.regexp))
    hl("@string.special", style(s.special))
    hl("@string.special.url", with(s.link, { underline = true }))
    hl("@string.special.path", with(s.string, { underline = true }))
    hl("@string.documentation", style(s.comment))
    hl("@character.special", style(s.special))
    hl("@punctuation.special", style(s.special))
    hl("@comment.documentation", style(s.comment))
    hl("@comment.error", { fg = c.bg0, bg = c.red, bold = true })
    hl("@comment.warning", { fg = c.bg0, bg = c.yellow, bold = true })
    hl("@comment.todo", { fg = c.yellow_br, bg = c.bg2, bold = true })
    hl("@comment.note", { fg = c.bg0, bg = c.teal, bold = true })
    hl("@tag.attribute", style(s.tag_attribute))
    hl("@tag.delimiter", { link = "Punctuation" })
    hl("@tag.builtin", with(s.tag, { italic = true }))
    hl("@markup.strong", { link = "MarkdownBold" })
    hl("@markup.italic", { link = "MarkdownItalic" })
    hl("@markup.strikethrough", { fg = c.fg2, strikethrough = true })
    hl("@markup.underline", { underline = true })
    for i = 1, 6 do
        hl("@markup.heading." .. i, with(s.headings[i], { bold = true }))
    end
    hl("@markup.quote", { link = "MarkdownQuote" })
    hl("@markup.list", { link = "MarkdownBullet" })
    hl("@markup.list.checked", { fg = c.green, bold = true })
    hl("@markup.list.unchecked", { fg = c.fg2 })
    hl("@markup.link.url", with(s.link, { underline = true }))
    hl("@markup.link.label", style(s.link_label))
    hl("@markup.raw.block", { fg = c.fg2 })
    hl("@diff.plus", { fg = c.green })
    hl("@diff.minus", { fg = c.red })
    hl("@diff.delta", { fg = c.yellow })

    -- UndoTree & rich GUI Markdown (`markview.lua`)
    hl("UndoCurrent", { fg = c.yellow_br, bold = true })
    hl("UndoSaved", { fg = c.green, bold = true })
    local scales = { 1.45, 1.28, 1.15, 1.06 }
    for i = 1, 4 do
        hl("MarkdownH" .. i, with(s.md_headings[i], { bold = true, font_scale = scales[i] }))
    end
    hl("MarkdownCodeBlock", { fg = c.fg1, bg = c.bg_soft })
    hl("MarkdownInlineCode", { fg = style(s.string).fg, bg = c.bg1 })
    hl("MarkdownBold", { fg = c.fg0, bold = true })
    hl("MarkdownItalic", { fg = c.fg0, italic = true })
    hl("MarkdownBullet", with(s.bullet, { bold = true }))
    hl("MarkdownQuote", { fg = c.fg2, italic = true })
    hl("MarkdownRule", { fg = c.bg4 })
    hl("MarkdownMath", with(s.math, { italic = true }))

    -- The terminal's ANSI colors (black, red, green, yellow, blue, magenta,
    -- cyan, white, then the bright ones).
    for i = 1, 16 do
        if term[i] then
            hl("Terminal" .. (i - 1), { fg = term[i] })
        end
    end
end

return M
