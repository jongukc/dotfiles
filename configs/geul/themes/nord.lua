-- Nord (https://www.nordtheme.com, MIT): Polar Night surfaces, Snow Storm
-- text, Frost accents, and Aurora signals, as in nord-vim.

local M = {}

local n = {
    nord0 = "#2e3440", nord1 = "#3b4252", nord2 = "#434c5e", nord3 = "#4c566a",
    nord3_bright = "#616e88",
    nord4 = "#d8dee9", nord5 = "#e5e9f0", nord6 = "#eceff4",
    nord7 = "#8fbcbb", nord8 = "#88c0d0", nord9 = "#81a1c1", nord10 = "#5e81ac",
    nord11 = "#bf616a", nord12 = "#d08770", nord13 = "#ebcb8b", nord14 = "#a3be8c", nord15 = "#b48ead",
}

M.spec = {
    palette = {
        bg0 = n.nord0, bg_soft = n.nord1, bg1 = n.nord1, bg2 = n.nord1, bg3 = n.nord2, bg4 = n.nord3,
        fg0 = n.nord4, fg1 = n.nord4, fg2 = n.nord3_bright, fg_mute = n.nord3, comment = n.nord3_bright,
        red = n.nord11, orange = n.nord12, yellow = n.nord13, green = n.nord14,
        teal = n.nord7, teal_br = n.nord8, blue = n.nord9, bright_blue = n.nord8,
        rose = n.nord15, magenta = n.nord15,
        cursor_line = n.nord1, search_bg = n.nord8, search_fg = n.nord1,
    },
    syntax = {
        comment = { fg = n.nord3_bright, italic = true },
        keyword = n.nord9,
        func = n.nord8,
        func_builtin = n.nord8,
        string = n.nord14,
        number = n.nord15,
        boolean = n.nord9,
        constant = n.nord4,
        constant_builtin = n.nord9,
        type = n.nord7,
        type_builtin = n.nord9,
        variable = n.nord4,
        builtin = n.nord9,
        parameter = { fg = n.nord4, italic = true },
        property = n.nord4,
        operator = n.nord9,
        punctuation = n.nord6,
        module = n.nord7,
        tag = n.nord9,
        tag_attribute = n.nord7,
        label = n.nord9,
        attribute = n.nord12,
        macro = n.nord9,
        preproc = n.nord9,
        exception = n.nord9,
        escape = n.nord13,
        regexp = n.nord13,
        special = n.nord13,
        heading = { fg = n.nord8, bold = true },
        headings = { n.nord8, n.nord9, n.nord7, n.nord14, n.nord13, n.nord15 },
        md_headings = { n.nord8, n.nord9, n.nord7, n.nord14 },
        math = n.nord15,
        link = n.nord8,
        link_label = n.nord8,
        bullet = n.nord9,
    },
    ui = {
        cursor = n.nord4,
        accent = n.nord8,
        match = n.nord13,
        modes = {
            normal = n.nord8, insert = n.nord14, visual = n.nord15, replace = n.nord11,
            command = n.nord13, terminal = n.nord7, pdf = n.nord12,
        },
    },
    terminal = {
        n.nord1, n.nord11, n.nord14, n.nord13, n.nord9, n.nord15, n.nord8, n.nord5,
        n.nord3, n.nord11, n.nord14, n.nord13, n.nord9, n.nord15, n.nord7, n.nord6,
    },
}

function M.apply()
    require("geul.theme").apply(M.spec)
end

return M
