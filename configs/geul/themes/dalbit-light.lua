-- `dalbit-light` (달빛-light): warm accents on neutral-cool light surfaces,
-- from jongukc/dalbit (`palette.toml` [light.*]).

local M = {}

M.light = true

M.palette = {
    -- surfaces (neutral-cool gray, lightest canvas to darkest border)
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
    -- accents (high-contrast darkened warm accents)
    red = "#b02410",
    red_bright = "#c83820",
    orange = "#803a10",
    yellow = "#6e4c00",
    yellow_br = "#806010",
    green = "#2a5e08",
    green_dim = "#1c4406",
    teal = "#1a5044",
    teal_br = "#266660",
    blue = "#0e3a64",
    bright_blue = "#366c8a",
    rose = "#7a3030",
    magenta = "#9a5050",
    comment = "#5e5848",
    -- signals
    diff_add_bg = "#dcefcd",
    diff_del_bg = "#fadccd",
    diff_chg_bg = "#f4e8c2",
    search_bg = "#ffe580",
    search_fg = "#1a1c22",
    cursor_line = "#e6e8ec",
}

function M.apply()
    local p = M.palette
    require("geul.theme").apply({
        light = true,
        palette = p,
        ui = {
            cursor = p.green,
            selection = p.bg2,
            accent = p.blue,
            match = p.orange,
            modes = {
                normal = p.blue,
                insert = p.green,
                visual = p.rose,
                replace = p.red,
                command = p.yellow,
                terminal = p.teal,
                pdf = p.orange,
            },
        },
        terminal = {
            p.fg0, p.red, p.green, p.yellow, p.blue, p.rose, p.teal, p.fg2,
            p.fg_mute, p.red_bright, "#4a8020", "#9a7c20", p.bright_blue, p.magenta, "#2c6c64", p.fg0,
        },
    })
end

return M
