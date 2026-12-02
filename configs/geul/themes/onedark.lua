-- One Dark (Atom's theme, as in https://github.com/navarasu/onedark.nvim,
-- MIT): the "dark" style.

local M = {}

local c = {
    bg0 = "#282c34", bg1 = "#31353f", bg2 = "#393f4a", bg3 = "#3b3f4c", bg_d = "#21252b",
    bg_yellow = "#ebd09c", fg = "#abb2bf", purple = "#c678dd", green = "#98c379",
    orange = "#d19a66", blue = "#61afef", yellow = "#e5c07b", cyan = "#56b6c2", red = "#e86671",
    grey = "#5c6370", light_grey = "#848b98",
}

M.spec = {
    palette = {
        bg0 = c.bg0, bg_soft = c.bg_d, bg1 = c.bg1, bg2 = c.bg2, bg3 = c.bg3, bg4 = c.grey,
        fg0 = c.fg, fg1 = c.fg, fg2 = c.light_grey, fg_mute = c.grey, comment = c.grey,
        red = c.red, orange = c.orange, yellow = c.yellow, green = c.green,
        teal = c.cyan, blue = c.blue, rose = c.purple, magenta = c.purple,
        diff_add_bg = "#31392b", diff_del_bg = "#382b2c", diff_chg_bg = "#1c3448",
        search_bg = c.bg_yellow, search_fg = c.bg0, cursor_line = c.bg1,
    },
    syntax = {
        comment = { fg = c.grey, italic = true },
        keyword = c.purple,
        func = c.blue,
        func_builtin = c.cyan,
        string = c.green,
        number = c.orange,
        boolean = c.orange,
        constant = c.orange,
        constant_builtin = c.orange,
        type = c.yellow,
        type_builtin = c.orange,
        variable = c.fg,
        builtin = c.red,
        parameter = c.red,
        property = c.cyan,
        operator = c.fg,
        punctuation = c.light_grey,
        module = c.yellow,
        tag = c.purple,
        tag_attribute = c.yellow,
        label = c.red,
        attribute = c.cyan,
        macro = c.red,
        preproc = c.purple,
        exception = c.purple,
        escape = c.red,
        regexp = c.orange,
        special = c.red,
        heading = { fg = c.red, bold = true },
        headings = { c.red, c.orange, c.yellow, c.green, c.blue, c.purple },
        md_headings = { c.red, c.orange, c.yellow, c.green },
        math = c.cyan,
        link = c.blue,
        link_label = c.blue,
        bullet = c.red,
    },
    ui = {
        cursor = c.blue,
        accent = c.blue,
        match = c.cyan,
        modes = {
            normal = c.green, insert = c.blue, visual = c.purple, replace = c.red,
            command = c.yellow, terminal = c.cyan, pdf = c.orange,
        },
    },
}

function M.apply()
    require("geul.theme").apply(M.spec)
end

return M
