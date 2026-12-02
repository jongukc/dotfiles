-- Gruvbox Material (https://github.com/sainnhe/gruvbox-material, MIT): the
-- dark and light variants at medium contrast with the "material" foreground.

local theme = require("geul.theme")
local blend = theme.blend

local M = {}

M.order = { "dark", "light" }

local palettes = {
    dark = {
        bg_dim = "#1b1b1b", bg0 = "#282828", bg1 = "#32302f", bg2 = "#32302f", bg3 = "#45403d",
        bg4 = "#45403d", bg5 = "#5a524c", bg_statusline = "#32302f", bg_current_word = "#3c3836",
        bg_diff_green = "#34381b", bg_diff_red = "#402120", bg_diff_blue = "#0e363e",
        bg_visual_yellow = "#4f422e",
        fg0 = "#d4be98", fg1 = "#ddc7a1", red = "#ea6962", orange = "#e78a4e", yellow = "#d8a657",
        green = "#a9b665", aqua = "#89b482", blue = "#7daea3", purple = "#d3869b",
        grey0 = "#7c6f64", grey1 = "#928374", grey2 = "#a89984",
    },
    light = {
        bg_dim = "#f2e5bc", bg0 = "#fbf1c7", bg1 = "#f4e8be", bg2 = "#f2e5bc", bg3 = "#eee0b7",
        bg4 = "#e5d5ad", bg5 = "#ddccab", bg_statusline = "#f2e5bc", bg_current_word = "#f2e5bc",
        fg0 = "#654735", fg1 = "#4f3829", red = "#c14a4a", orange = "#c35e0a", yellow = "#b47109",
        green = "#6c782e", aqua = "#4c7a5d", blue = "#45707a", purple = "#945e80",
        grey0 = "#a89984", grey1 = "#928374", grey2 = "#7c6f64",
    },
}

local function spec(p, light)
    return {
        light = light,
        palette = {
            bg0 = p.bg0, bg_soft = p.bg1, bg1 = p.bg_statusline, bg2 = p.bg_current_word,
            bg3 = light and p.bg4 or p.bg3, bg4 = p.bg5,
            fg0 = p.fg0, fg1 = p.fg0, fg2 = p.grey2, fg_mute = p.grey0, comment = p.grey1,
            red = p.red, orange = p.orange, yellow = p.yellow, green = p.green,
            teal = p.aqua, blue = p.blue, rose = p.purple, magenta = p.purple,
            cursor_line = p.bg1,
            search_bg = p.bg_visual_yellow or blend(p.yellow, p.bg0, 0.25), search_fg = p.fg1,
            diff_add_bg = p.bg_diff_green or blend(p.green, p.bg0, 0.15),
            diff_del_bg = p.bg_diff_red or blend(p.red, p.bg0, 0.15),
            diff_chg_bg = p.bg_diff_blue or blend(p.blue, p.bg0, 0.15),
        },
        syntax = {
            comment = { fg = p.grey1, italic = true },
            keyword = p.red,
            func = { fg = p.green, bold = true },
            func_builtin = p.green,
            string = p.aqua,
            number = p.purple,
            boolean = p.purple,
            constant = p.purple,
            constant_builtin = { fg = p.purple, italic = true },
            type = p.yellow,
            type_builtin = { fg = p.yellow, italic = true },
            variable = p.fg0,
            builtin = { fg = p.purple, italic = true },
            parameter = p.fg0,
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
            cursor = p.fg0,
            accent = p.blue,
            match = p.green,
            modes = {
                normal = p.grey2, insert = p.green, visual = p.red, replace = p.purple,
                command = p.yellow, terminal = p.aqua, pdf = p.orange,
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
