-- Rosé Pine (https://rosepinetheme.com, MIT): main, moon, and dawn, with the
-- syntax colors of rose-pine/neovim.

local theme = require("geul.theme")
local blend = theme.blend

local M = {}

M.order = { "main", "moon", "dawn" }

local palettes = {
    main = {
        base = "#191724", surface = "#1f1d2e", overlay = "#26233a", muted = "#6e6a86",
        subtle = "#908caa", text = "#e0def4", love = "#eb6f92", gold = "#f6c177",
        rose = "#ebbcba", pine = "#31748f", foam = "#9ccfd8", iris = "#c4a7e7",
        highlight_low = "#21202e", highlight_med = "#403d52", highlight_high = "#524f67",
    },
    moon = {
        base = "#232136", surface = "#2a273f", overlay = "#393552", muted = "#6e6a86",
        subtle = "#908caa", text = "#e0def4", love = "#eb6f92", gold = "#f6c177",
        rose = "#ea9a97", pine = "#3e8fb0", foam = "#9ccfd8", iris = "#c4a7e7",
        highlight_low = "#2a283e", highlight_med = "#44415a", highlight_high = "#56526e",
    },
    dawn = {
        base = "#faf4ed", surface = "#fffaf3", overlay = "#f2e9e1", muted = "#9893a5",
        subtle = "#797593", text = "#575279", love = "#b4637a", gold = "#ea9d34",
        rose = "#d7827e", pine = "#286983", foam = "#56949f", iris = "#907aa9",
        highlight_low = "#f4ede8", highlight_med = "#dfdad9", highlight_high = "#cecacd",
    },
}

local function spec(p, light)
    return {
        light = light,
        palette = {
            bg0 = p.base, bg_soft = p.surface, bg1 = p.surface, bg2 = p.overlay,
            bg3 = p.highlight_med, bg4 = p.highlight_high,
            fg0 = p.text, fg1 = blend(p.text, p.subtle, 0.6), fg2 = p.subtle, fg_mute = p.muted,
            comment = p.muted,
            red = p.love, orange = p.rose, yellow = p.gold, green = p.foam,
            teal = p.pine, teal_br = p.foam, blue = p.pine, bright_blue = p.foam,
            rose = p.rose, magenta = p.iris,
            cursor_line = p.highlight_low,
            search_bg = blend(p.foam, p.base, 0.25), search_fg = p.text,
            diff_add_bg = blend(p.foam, p.base, 0.15),
            diff_del_bg = blend(p.love, p.base, 0.15),
            diff_chg_bg = blend(p.rose, p.base, 0.12),
        },
        syntax = {
            comment = { fg = p.muted, italic = true },
            keyword = p.pine,
            func = p.rose,
            func_builtin = p.love,
            string = p.gold,
            number = p.gold,
            boolean = p.rose,
            constant = p.gold,
            constant_builtin = { fg = p.love, bold = true },
            type = p.foam,
            type_builtin = p.foam,
            variable = p.text,
            builtin = { fg = p.love, italic = true },
            parameter = { fg = p.iris, italic = true },
            property = { fg = p.foam, italic = true },
            operator = p.subtle,
            punctuation = p.subtle,
            module = p.iris,
            tag = p.foam,
            tag_attribute = p.iris,
            label = p.foam,
            attribute = p.iris,
            macro = p.iris,
            preproc = p.iris,
            exception = p.pine,
            escape = p.pine,
            regexp = p.iris,
            special = p.gold,
            heading = { fg = p.iris, bold = true },
            headings = { p.iris, p.foam, p.rose, p.gold, p.pine, p.foam },
            md_headings = { p.iris, p.foam, p.rose, p.gold },
            math = p.gold,
            link = p.iris,
            link_label = p.foam,
            bullet = p.rose,
        },
        ui = {
            cursor = p.text,
            accent = p.iris,
            match = p.rose,
            modes = {
                normal = p.rose, insert = p.foam, visual = p.iris, replace = p.pine,
                command = p.love, terminal = p.pine, pdf = p.gold,
            },
        },
        terminal = not light and {
            p.overlay, p.love, p.pine, p.gold, p.foam, p.iris, p.rose, p.text,
            p.muted, p.love, p.pine, p.gold, p.foam, p.iris, p.rose, p.text,
        } or nil,
    }
end

M.variants = {}
for name, p in pairs(palettes) do
    M.variants[name] = spec(p, name == "dawn")
end

function M.apply(variant)
    theme.apply(M.variants[variant or "main"])
end

return M
