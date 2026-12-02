-- `dalbit` (달빛 / moonlight) colorscheme for Geul, after jongukc/dalbit.nvim:
-- neutral gray surfaces, cool off-white text, and a handful of warm accents.
-- Lives strictly in Lua so palette edits apply without rebuilding Rust
-- (`:reload` or Ctrl+, to see changes). `geul.theme` turns the palette into
-- every highlight group, as it does for the other themes in this directory.

local M = {}

-- One source of truth for every group below (dalbit.nvim's dark palette slots).
M.palette = {
    -- surfaces (pure neutral gray)
    bg0 = "#151515",
    bg_soft = "#1c1c1c",
    bg1 = "#222222",
    bg2 = "#2c2c2c",
    bg3 = "#383838",
    bg4 = "#474747",
    -- foregrounds (cool off-white)
    fg0 = "#ced0d6",
    fg1 = "#b8bac0",
    fg2 = "#909298",
    fg_mute = "#66686e",
    -- accents
    red = "#e04a2a",
    red_bright = "#ff6a42",
    orange = "#bc6838",
    yellow = "#d9a82e",
    yellow_br = "#edc14a",
    green = "#74bc42",
    green_dim = "#569828",
    teal = "#4fa8a0",
    teal_br = "#70c8bc",
    blue = "#7eb0cc",
    bright_blue = "#8cc0de",
    rose = "#d07878",
    magenta = "#de8a88",
    comment = "#9e988c",
    -- signals
    diff_add_bg = "#1e2a1a",
    diff_del_bg = "#2a1817",
    diff_chg_bg = "#24221a",
    search_bg = "#403820",
    search_fg = "#ffe08a",
    cursor_line = "#1d1d1d",
    -- staged git signs: the add/change/delete accents faded toward bg0
    staged_add = "#4e7930",
    staged_change = "#8a6d24",
    staged_delete = "#8f3522",
}

function M.apply()
    local p = M.palette
    require("geul.theme").apply({
        palette = p,
        -- Matches dalbit's native terminal ANSI-16 palette (kitty / foot).
        terminal = {
            p.bg0, p.red, p.green_dim, p.yellow, p.blue, p.rose, p.teal, p.fg1,
            p.bg4, p.red_bright, p.green, p.yellow_br, p.bright_blue, p.magenta, p.teal_br, p.fg0,
        },
    })
end

return M
