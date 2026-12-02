-- Dracula (https://draculatheme.com, MIT).

local M = {}

local c = {
    bg = "#282a36", bg_dark = "#21222c", menu = "#343746", selection = "#44475a",
    nontext = "#565761", fg = "#f8f8f2", comment = "#6272a4", cyan = "#8be9fd",
    green = "#50fa7b", orange = "#ffb86c", pink = "#ff79c6", purple = "#bd93f9",
    red = "#ff5555", yellow = "#f1fa8c",
}

M.spec = {
    palette = {
        bg0 = c.bg, bg_soft = c.bg_dark, bg1 = c.bg_dark, bg2 = c.menu, bg3 = c.selection,
        bg4 = c.nontext,
        fg0 = c.fg, fg1 = c.fg, fg2 = "#bfbfbf", fg_mute = c.comment, comment = c.comment,
        red = c.red, red_bright = "#ff6e6e", orange = c.orange, yellow = c.yellow,
        green = c.green, teal = c.cyan, teal_br = "#a4ffff", blue = c.purple,
        bright_blue = c.cyan, rose = c.pink, magenta = c.pink,
        cursor_line = "#363848",
    },
    syntax = {
        comment = { fg = c.comment, italic = true },
        keyword = c.pink,
        func = c.green,
        func_builtin = c.cyan,
        string = c.yellow,
        number = c.purple,
        boolean = c.purple,
        constant = c.purple,
        constant_builtin = c.purple,
        type = { fg = c.cyan, italic = true },
        type_builtin = { fg = c.cyan, italic = true },
        variable = c.fg,
        builtin = { fg = c.purple, italic = true },
        parameter = { fg = c.orange, italic = true },
        property = c.purple,
        operator = c.pink,
        punctuation = c.fg,
        module = c.orange,
        tag = c.pink,
        tag_attribute = c.green,
        label = c.cyan,
        attribute = c.green,
        macro = c.pink,
        preproc = c.pink,
        exception = c.purple,
        escape = c.pink,
        regexp = c.red,
        special = c.pink,
        heading = { fg = c.purple, bold = true },
        headings = { c.purple, c.pink, c.cyan, c.green, c.orange, c.yellow },
        md_headings = { c.purple, c.pink, c.cyan, c.green },
        math = c.yellow,
        link = c.cyan,
        link_label = c.purple,
        bullet = c.cyan,
    },
    ui = {
        cursor = c.fg,
        accent = c.purple,
        match = c.orange,
        modes = {
            normal = c.purple, insert = c.green, visual = c.yellow, replace = c.red,
            command = c.orange, terminal = c.cyan, pdf = c.pink,
        },
    },
    terminal = {
        c.bg_dark, c.red, c.green, c.yellow, c.purple, c.pink, c.cyan, c.fg,
        c.comment, "#ff6e6e", "#69ff94", "#ffffa5", "#d6acff", "#ff92df", "#a4ffff", "#ffffff",
    },
}

function M.apply()
    require("geul.theme").apply(M.spec)
end

return M
