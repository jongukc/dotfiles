-- Everforest (https://github.com/sainnhe/everforest, MIT): dark and light at
-- medium contrast.

local theme = require("geul.theme")

local M = {}

M.order = { "dark", "light" }

local palettes = {
    dark = {
        bg_dim = "#232a2e", bg0 = "#2d353b", bg1 = "#343f44", bg2 = "#3d484d", bg3 = "#475258",
        bg4 = "#4f585e", bg5 = "#56635f", bg_visual = "#543a48", bg_red = "#514045",
        bg_green = "#425047", bg_blue = "#3a515d", bg_yellow = "#4d4c43",
        fg = "#d3c6aa", red = "#e67e80", orange = "#e69875", yellow = "#dbbc7f", green = "#a7c080",
        aqua = "#83c092", blue = "#7fbbb3", purple = "#d699b6",
        grey0 = "#7a8478", grey1 = "#859289", grey2 = "#9da9a0",
    },
    light = {
        bg_dim = "#efebd4", bg0 = "#fdf6e3", bg1 = "#f4f0d9", bg2 = "#efebd4", bg3 = "#e6e2cc",
        bg4 = "#e0dcc7", bg5 = "#bdc3af", bg_visual = "#eaedc8", bg_red = "#fde3da",
        bg_green = "#f0f1d2", bg_blue = "#e9f0e9", bg_yellow = "#faedcd",
        fg = "#5c6a72", red = "#f85552", orange = "#f57d26", yellow = "#dfa000", green = "#8da101",
        aqua = "#35a77c", blue = "#3a94c5", purple = "#df69ba",
        grey0 = "#a6b0a0", grey1 = "#939f91", grey2 = "#829181",
    },
}

local function spec(p, light)
    return {
        light = light,
        palette = {
            bg0 = p.bg0, bg_soft = p.bg1, bg1 = p.bg2, bg2 = p.bg3, bg3 = p.bg4, bg4 = p.bg5,
            fg0 = p.fg, fg1 = p.fg, fg2 = p.grey2, fg_mute = p.grey0, comment = p.grey1,
            red = p.red, orange = p.orange, yellow = p.yellow, green = p.green,
            teal = p.aqua, blue = p.blue, rose = p.purple, magenta = p.purple,
            diff_add_bg = p.bg_green, diff_del_bg = p.bg_red, diff_chg_bg = p.bg_blue,
            search_bg = p.bg_yellow, search_fg = p.fg, cursor_line = p.bg1,
        },
        syntax = {
            comment = { fg = p.grey1, italic = true },
            keyword = p.red,
            func = p.green,
            func_builtin = p.green,
            string = p.aqua,
            number = p.purple,
            boolean = p.purple,
            constant = p.purple,
            constant_builtin = { fg = p.purple, italic = true },
            type = p.yellow,
            type_builtin = { fg = p.yellow, italic = true },
            variable = p.fg,
            builtin = { fg = p.purple, italic = true },
            parameter = p.fg,
            property = p.blue,
            operator = p.orange,
            punctuation = p.grey1,
            module = { fg = p.yellow, italic = true },
            tag = p.orange,
            tag_attribute = p.green,
            label = p.orange,
            attribute = p.purple,
            macro = p.aqua,
            preproc = p.purple,
            exception = p.red,
            escape = p.green,
            regexp = p.green,
            special = p.yellow,
            heading = { fg = p.orange, bold = true },
            headings = { p.red, p.orange, p.yellow, p.green, p.blue, p.purple },
            md_headings = { p.red, p.orange, p.yellow, p.green },
            math = p.aqua,
            link = p.blue,
            link_label = p.blue,
            bullet = p.red,
        },
        ui = {
            cursor = p.fg,
            selection = p.bg_visual,
            accent = p.green,
            match = p.green,
            modes = {
                normal = p.green, insert = p.fg, visual = p.red, replace = p.orange,
                command = p.aqua, terminal = p.purple, pdf = p.yellow,
            },
        },
    }
end

M.variants = {}
for name, p in pairs(palettes) do
    M.variants[name] = spec(p, name == "light")
end

function M.apply(variant)
    theme.apply(M.variants[variant or "dark"])
end

return M
