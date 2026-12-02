-- Tokyo Night (https://github.com/folke/tokyonight.nvim, Apache-2.0): night,
-- storm, moon, and day, with the plugin's syntax colors.

local theme = require("geul.theme")
local blend = theme.blend

local M = {}

M.order = { "night", "storm", "moon", "day" }

-- Night and storm share their accents; only the backgrounds differ.
local function night_like(bg, bg_dark)
    return {
        bg = bg, bg_dark = bg_dark, bg_highlight = "#292e42", bg_visual = "#283457",
        terminal_black = "#414868", fg = "#c0caf5", fg_dark = "#a9b1d6", fg_gutter = "#3b4261",
        dark3 = "#545c7e", comment = "#565f89", dark5 = "#737aa2", blue0 = "#3d59a1",
        blue = "#7aa2f7", cyan = "#7dcfff", blue1 = "#2ac3de", blue2 = "#0db9d7",
        blue5 = "#89ddff", blue6 = "#b4f9f8", magenta = "#bb9af7", magenta2 = "#ff007c",
        purple = "#9d7cd8", orange = "#ff9e64", yellow = "#e0af68", green = "#9ece6a",
        green1 = "#73daca", green2 = "#41a6b5", teal = "#1abc9c", red = "#f7768e", red1 = "#db4b4b",
    }
end

local styles = {
    night = night_like("#1a1b26", "#16161e"),
    storm = night_like("#24283b", "#1f2335"),
    moon = {
        bg = "#222436", bg_dark = "#1e2030", bg_highlight = "#2f334d", bg_visual = "#2d3f76",
        terminal_black = "#444a73", fg = "#c8d3f5", fg_dark = "#828bb8", fg_gutter = "#3b4261",
        dark3 = "#545c7e", comment = "#636da6", dark5 = "#737aa2", blue0 = "#3e68d7",
        blue = "#82aaff", cyan = "#86e1fc", blue1 = "#65bcff", blue2 = "#0db9d7",
        blue5 = "#89ddff", blue6 = "#b4f9f8", magenta = "#c099ff", magenta2 = "#ff007c",
        purple = "#fca7ea", orange = "#ff966c", yellow = "#ffc777", green = "#c3e88d",
        green1 = "#4fd6be", green2 = "#41a6b5", teal = "#4fd6be", red = "#ff757f", red1 = "#c53b53",
    },
    day = {
        bg = "#e1e2e7", bg_dark = "#d0d5e3", bg_highlight = "#c4c8da", bg_visual = "#b6bfe2",
        terminal_black = "#a1a6c5", fg = "#3760bf", fg_dark = "#6172b0", fg_gutter = "#a8aecb",
        dark3 = "#8990b3", comment = "#848cb5", dark5 = "#68709a", blue0 = "#7890dd",
        blue = "#2e7de9", cyan = "#007197", blue1 = "#188092", blue2 = "#07879d",
        blue5 = "#006a83", blue6 = "#2e5857", magenta = "#9854f1", magenta2 = "#d20065",
        purple = "#7847bd", orange = "#b15c00", yellow = "#8c6c3e", green = "#587539",
        green1 = "#387068", green2 = "#38919f", teal = "#118c74", red = "#f52a65", red1 = "#c64343",
    },
}

local function spec(p, light)
    return {
        light = light,
        palette = {
            bg0 = p.bg, bg_soft = p.bg_dark, bg1 = p.bg_dark,
            bg2 = p.bg_highlight, bg3 = p.bg_visual, bg4 = p.fg_gutter,
            fg0 = p.fg, fg1 = p.fg_dark, fg2 = p.dark5, fg_mute = p.dark3, comment = p.comment,
            red = p.red, red_bright = p.red1, orange = p.orange, yellow = p.yellow,
            yellow_br = p.yellow, green = p.green, teal = p.green1, teal_br = p.blue6,
            blue = p.blue, bright_blue = p.cyan, rose = p.purple, magenta = p.magenta,
            cursor_line = p.bg_highlight,
            search_bg = p.blue0, search_fg = light and p.bg or p.fg,
            diff_add_bg = blend(p.green2, p.bg, 0.25),
            diff_del_bg = blend(p.red1, p.bg, 0.25),
            diff_chg_bg = blend(p.blue7 or p.blue0, p.bg, 0.15),
        },
        syntax = {
            comment = { fg = p.comment, italic = true },
            keyword = { fg = p.purple, italic = true },
            func = p.blue,
            func_builtin = p.blue1,
            string = p.green,
            number = p.orange,
            boolean = p.orange,
            constant = p.orange,
            constant_builtin = p.blue1,
            type = p.blue1,
            type_builtin = blend(p.blue1, p.bg, 0.8),
            variable = p.fg,
            builtin = p.red,
            parameter = p.yellow,
            property = p.green1,
            operator = p.blue5,
            punctuation = p.fg_dark,
            module = p.cyan,
            tag = p.red,
            tag_attribute = p.green1,
            label = p.blue,
            attribute = p.cyan,
            macro = p.cyan,
            preproc = p.cyan,
            exception = p.purple,
            escape = p.magenta,
            regexp = p.blue6,
            special = p.blue1,
            heading = { fg = p.blue, bold = true },
            headings = { p.blue, p.yellow, p.green, p.teal, p.magenta, p.purple },
            md_headings = { p.blue, p.yellow, p.green, p.teal },
            math = p.blue1,
            link = p.teal,
            link_label = p.blue1,
            bullet = p.orange,
        },
        ui = {
            cursor = p.fg,
            accent = p.blue,
            match = p.orange,
            modes = {
                normal = p.blue, insert = p.green, visual = p.magenta, replace = p.red,
                command = p.yellow, terminal = p.green1, pdf = p.orange,
            },
        },
        terminal = not light and {
            p.terminal_black, p.red, p.green, p.yellow, p.blue, p.magenta, p.cyan, p.fg_dark,
            p.comment, p.red, p.green, p.yellow, p.blue, p.magenta, p.cyan, p.fg,
        } or nil,
    }
end

M.variants = {}
for name, p in pairs(styles) do
    M.variants[name] = spec(p, name == "day")
end

function M.apply(variant)
    theme.apply(M.variants[variant or "night"])
end

return M
