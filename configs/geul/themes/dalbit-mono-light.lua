-- `dalbit-mono-light` (달빛-mono-light): grayscale syntax on neutral-cool light
-- surfaces, with differentiation from lightness + bold/italic and muted warm
-- red reserved for errors. From jongukc/dalbit (`palette.toml` [mono_light.*]).

local M = {}

M.light = true

M.palette = {
    -- surfaces (unchanged from dalbit-light)
    bg0 = "#f1f3f5",
    bg_soft = "#e9ebef",
    bg1 = "#dfe1e6",
    bg2 = "#d0d2d8",
    bg3 = "#b8bac0",
    bg4 = "#888a90",
    -- foregrounds (dark cool grays)
    fg0 = "#1a1c22",
    fg1 = "#2e3038",
    fg2 = "#5a5c64",
    fg_mute = "#80828a",
    -- accents collapsed onto the dark fg ladder (muted red reserved for errors)
    red = "#a8401e",
    red_bright = "#c45028",
    orange = "#1a1c22",
    yellow = "#2e3038",
    yellow_br = "#1a1c22",
    green = "#44464c",
    green_dim = "#5a5c64",
    teal = "#2e3038",
    teal_br = "#1a1c22",
    blue = "#2e3038",
    bright_blue = "#1a1c22",
    rose = "#44464c",
    magenta = "#44464c",
    comment = "#5e606a",
    -- signals (faint semantic tints on cool light surfaces)
    diff_add_bg = "#e8efe0",
    diff_del_bg = "#f4e6dc",
    diff_chg_bg = "#efe8d2",
    search_bg = "#d0d2d8",
    search_fg = "#1a1c22",
    cursor_line = "#e6e8ec",
}

function M.apply()
    local p = M.palette
    require("geul.theme").apply({
        light = true,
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
            selection = p.bg2,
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
        -- Weakly chromatic dark ANSI-16 so terminal tools keep semantic cues while reading monochrome.
        terminal = {
            "#1a1c22", "#a85040", "#5a6a48", "#80683a", "#5a6878", "#7a5a5a", "#4a6864", "#5a5c64",
            "#80828a", "#c46050", "#6e7e5c", "#a08858", "#6e7e90", "#8e7070", "#5e7c78", "#1a1c22",
        },
    })
end

return M
