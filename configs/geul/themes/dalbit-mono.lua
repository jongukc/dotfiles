-- `dalbit-mono` (달빛-mono): grayscale syntax on neutral dark surfaces, with
-- differentiation from lightness + bold/italic and muted red reserved for
-- errors. From jongukc/dalbit (`palette.toml` [mono.*]).

local M = {}

M.palette = {
    -- surfaces (unchanged from dalbit)
    bg0 = "#151515",
    bg_soft = "#1c1c1c",
    bg1 = "#222222",
    bg2 = "#2c2c2c",
    bg3 = "#383838",
    bg4 = "#474747",
    -- foregrounds (cool off-white ladder)
    fg0 = "#ced0d6",
    fg1 = "#b8bac0",
    fg2 = "#909298",
    fg_mute = "#66686e",
    -- accents collapsed onto the gray ladder (muted red reserved for errors)
    red = "#c47868",
    red_bright = "#d68878",
    orange = "#ced0d6",
    yellow = "#b8bac0",
    yellow_br = "#ced0d6",
    green = "#a8aab0",
    green_dim = "#909298",
    teal = "#b8bac0",
    teal_br = "#ced0d6",
    blue = "#b8bac0",
    bright_blue = "#ced0d6",
    rose = "#a8aab0",
    magenta = "#a8aab0",
    comment = "#9295a0",
    -- signals (faint semantic tints)
    diff_add_bg = "#1a201a",
    diff_del_bg = "#201818",
    diff_chg_bg = "#1e1d18",
    search_bg = "#3a3838",
    search_fg = "#ffffff",
    cursor_line = "#1d1d1d",
}

function M.apply()
    local p = M.palette
    require("geul.theme").apply({
        palette = p,
        syntax = {
            comment = { fg = p.comment, italic = true },
            keyword = { fg = p.fg0, bold = true },
            func = p.fg0,
            func_builtin = { fg = p.fg0, italic = true },
            string = { fg = p.green, italic = true },
            number = p.fg1,
            boolean = { fg = p.fg0, bold = true },
            constant = { fg = p.rose, italic = true },
            constant_builtin = { fg = p.rose, bold = true, italic = true },
            type = { fg = p.fg1, bold = true },
            type_builtin = { fg = p.fg1, bold = true },
            variable = p.fg0,
            builtin = { fg = p.rose, italic = true },
            parameter = p.fg1,
            property = p.fg1,
            operator = p.fg1,
            punctuation = p.fg2,
            module = p.fg1,
            tag = p.fg1,
            tag_attribute = { fg = p.fg1, italic = true },
            label = { fg = p.fg0, bold = true },
            attribute = { fg = p.rose, italic = true },
            macro = { fg = p.rose, italic = true },
            preproc = { fg = p.rose, italic = true },
            exception = { fg = p.red, bold = true },
            escape = { fg = p.rose, italic = true },
            regexp = { fg = p.green, italic = true },
            special = { fg = p.rose, italic = true },
            heading = { fg = p.fg0, bold = true },
            headings = { p.fg0, p.fg0, p.fg1, p.fg1, p.fg2, p.fg2 },
            md_headings = { p.fg0, p.fg0, p.fg1, p.fg1 },
            math = { fg = p.fg1, italic = true },
            link = p.fg0,
            link_label = p.fg1,
            bullet = p.fg1,
        },
        ui = {
            cursor = p.fg0,
            selection = p.bg3,
            accent = p.fg0,
            match = p.fg0,
            modes = {
                normal = p.fg0,
                insert = p.fg1,
                visual = p.fg2,
                replace = p.red,
                command = p.fg1,
                terminal = p.fg2,
                pdf = p.fg2,
            },
        },
        -- Weakly chromatic ANSI-16 so terminal tools keep semantic cues while reading monochrome.
        terminal = {
            "#151515", "#b87060", "#909a88", "#a8a088", "#98a0a8", "#a89090", "#909c9c", "#b8bac0",
            "#474747", "#d08878", "#a0aa98", "#b8b098", "#a8b0b8", "#b8a0a0", "#a0acac", "#ced0d6",
        },
    })
end

return M
