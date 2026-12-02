-- File-type icons in the spirit of nvim-web-devicons, drawn from the bundled
-- Geul Symbols font (Nerd Fonts symbols, `runtime/fonts`). Each icon names an accent highlight group
-- (`IconBlue`, `IconOrange`, ...) defined by the theme, so a colorscheme recolors
-- every icon at once. When no icon font is available (`geul.opt.get("icons")` is
-- false) the module hands out plain-text markers instead.
--
--   local icons = require("geul.icons")
--   local glyph, group = icons.get("init.lua")       --> "", "IconBlue"
--   local glyph, group = icons.get("src", true)      --> "", "IconDir"

local M = {}

-- Exact file names win over extensions (matched case-insensitively).
M.filenames = {
    ["makefile"] = { "\u{e779}", "IconGray" },
    ["gnumakefile"] = { "\u{e779}", "IconGray" },
    ["cmakelists.txt"] = { "\u{e794}", "IconBlue" },
    ["dockerfile"] = { "\u{f308}", "IconBlue" },
    ["docker-compose.yml"] = { "\u{f308}", "IconBlue" },
    ["compose.yaml"] = { "\u{f308}", "IconBlue" },
    [".gitignore"] = { "\u{f02a2}", "IconOrange" },
    [".gitattributes"] = { "\u{f02a2}", "IconOrange" },
    [".gitmodules"] = { "\u{f02a2}", "IconOrange" },
    [".gitconfig"] = { "\u{f02a2}", "IconOrange" },
    [".git"] = { "\u{f02a2}", "IconOrange" },
    ["license"] = { "\u{e60a}", "IconYellow" },
    ["license.md"] = { "\u{e60a}", "IconYellow" },
    ["license.txt"] = { "\u{e60a}", "IconYellow" },
    ["readme"] = { "\u{f00bd}", "IconGray" },
    ["readme.md"] = { "\u{f00bd}", "IconGray" },
    ["cargo.toml"] = { "\u{e7a8}", "IconOrange" },
    ["cargo.lock"] = { "\u{e7a8}", "IconGray" },
    ["package.json"] = { "\u{e71e}", "IconRed" },
    ["package-lock.json"] = { "\u{e71e}", "IconGray" },
    ["init.lua"] = { "\u{e620}", "IconGreen" },
    [".bashrc"] = { "\u{e795}", "IconGreen" },
    [".zshrc"] = { "\u{e795}", "IconGreen" },
    [".profile"] = { "\u{e795}", "IconGreen" },
    [".env"] = { "\u{f462}", "IconYellow" },
    [".editorconfig"] = { "\u{e615}", "IconGray" },
    ["pyproject.toml"] = { "\u{e606}", "IconYellow" },
    ["go.mod"] = { "\u{e627}", "IconTeal" },
    ["go.sum"] = { "\u{e627}", "IconGray" },
    ["latexmkrc"] = { "\u{e69b}", "IconGreen" },
    [".latexmkrc"] = { "\u{e69b}", "IconGreen" },
}

M.extensions = {
    lua = { "\u{e620}", "IconBlue" },
    rs = { "\u{e7a8}", "IconOrange" },
    py = { "\u{e606}", "IconYellow" },
    pyi = { "\u{e606}", "IconYellow" },
    ipynb = { "\u{e80f}", "IconOrange" },
    js = { "\u{e60c}", "IconYellow" },
    mjs = { "\u{e60c}", "IconYellow" },
    cjs = { "\u{e60c}", "IconYellow" },
    ts = { "\u{e628}", "IconBlue" },
    mts = { "\u{e628}", "IconBlue" },
    jsx = { "\u{e7ba}", "IconTeal" },
    tsx = { "\u{e7ba}", "IconBlue" },
    json = { "\u{e80b}", "IconYellow" },
    jsonc = { "\u{e80b}", "IconYellow" },
    md = { "\u{e73e}", "IconGray" },
    markdown = { "\u{e73e}", "IconGray" },
    tex = { "\u{e69b}", "IconGreen" },
    sty = { "\u{e69b}", "IconGreen" },
    cls = { "\u{e69b}", "IconGreen" },
    bib = { "\u{f02d}", "IconYellow" },
    pdf = { "\u{e67d}", "IconRed" },
    c = { "\u{e61e}", "IconBlue" },
    h = { "\u{f0fd}", "IconMagenta" },
    cc = { "\u{e61d}", "IconBlue" },
    cpp = { "\u{e61d}", "IconBlue" },
    cxx = { "\u{e61d}", "IconBlue" },
    hpp = { "\u{f0fd}", "IconMagenta" },
    hh = { "\u{f0fd}", "IconMagenta" },
    go = { "\u{e627}", "IconTeal" },
    java = { "\u{e738}", "IconRed" },
    kt = { "\u{e634}", "IconOrange" },
    swift = { "\u{e755}", "IconOrange" },
    rb = { "\u{e791}", "IconRed" },
    php = { "\u{e73d}", "IconMagenta" },
    cs = { "\u{f031b}", "IconGreen" },
    zig = { "\u{e6a9}", "IconOrange" },
    hs = { "\u{e61f}", "IconMagenta" },
    ml = { "\u{e67a}", "IconOrange" },
    ex = { "\u{e62d}", "IconMagenta" },
    exs = { "\u{e62d}", "IconMagenta" },
    html = { "\u{e736}", "IconOrange" },
    htm = { "\u{e736}", "IconOrange" },
    css = { "\u{e749}", "IconBlue" },
    scss = { "\u{e603}", "IconRose" },
    vue = { "\u{e6a0}", "IconGreen" },
    svelte = { "\u{e697}", "IconOrange" },
    sh = { "\u{e795}", "IconGreen" },
    bash = { "\u{e795}", "IconGreen" },
    zsh = { "\u{e795}", "IconGreen" },
    fish = { "\u{e795}", "IconGreen" },
    ps1 = { "\u{e795}", "IconBlue" },
    bat = { "\u{e795}", "IconGreen" },
    vim = { "\u{e62b}", "IconGreen" },
    toml = { "\u{e6b2}", "IconOrange" },
    yaml = { "\u{e6a8}", "IconGray" },
    yml = { "\u{e6a8}", "IconGray" },
    xml = { "\u{f05c0}", "IconOrange" },
    ini = { "\u{e615}", "IconGray" },
    conf = { "\u{e615}", "IconGray" },
    cfg = { "\u{e615}", "IconGray" },
    lock = { "\u{f023}", "IconGray" },
    txt = { "\u{f0219}", "IconGreen" },
    log = { "\u{f0f6}", "IconGray" },
    csv = { "\u{f021b}", "IconGreen" },
    sql = { "\u{e706}", "IconRose" },
    db = { "\u{e706}", "IconRose" },
    diff = { "\u{f440}", "IconYellow" },
    patch = { "\u{f440}", "IconYellow" },
    png = { "\u{f021f}", "IconMagenta" },
    jpg = { "\u{f021f}", "IconMagenta" },
    jpeg = { "\u{f021f}", "IconMagenta" },
    gif = { "\u{f021f}", "IconMagenta" },
    webp = { "\u{f021f}", "IconMagenta" },
    ico = { "\u{f021f}", "IconYellow" },
    svg = { "\u{f0721}", "IconYellow" },
    mp4 = { "\u{f022b}", "IconOrange" },
    mp3 = { "\u{f0223}", "IconTeal" },
    wav = { "\u{f0223}", "IconTeal" },
    zip = { "\u{f410}", "IconYellow" },
    tar = { "\u{f410}", "IconYellow" },
    gz = { "\u{f410}", "IconYellow" },
    xz = { "\u{f410}", "IconYellow" },
    ["7z"] = { "\u{f410}", "IconYellow" },
    so = { "\u{f1b2}", "IconGray" },
    dll = { "\u{f1b2}", "IconGray" },
    exe = { "\u{f1b2}", "IconGray" },
    wasm = { "\u{e6a1}", "IconMagenta" },
    scm = { "\u{e6b1}", "IconGreen" },
    ttf = { "\u{f031}", "IconGray" },
    otf = { "\u{f031}", "IconGray" },
    woff2 = { "\u{f031}", "IconGray" },
}

M.default_file = { "\u{f0214}", "IconGray" }
M.directory = { "\u{e5ff}", "IconDir" }
M.directory_open = { "\u{e5fe}", "IconDir" }

-- Kinds of special buffers ("everything is a buffer" pickers, status line).
M.kinds = {
    terminal = { "\u{f489}", "IconGreen" },
    pdf = { "\u{e67d}", "IconRed" },
    git = { "\u{f02a2}", "IconOrange" },
    oil = { "\u{e5fe}", "IconDir" },
    help = { "\u{f02d}", "IconBlue" },
    scratch = { "\u{f0219}", "IconGray" },
    ssh = { "\u{f233}", "IconBlue" },
}

-- Plain-text stand-ins when no icon font is loaded.
local PLAIN_FILE = "·"
local PLAIN_DIR = "▸"
local PLAIN_KIND = {
    terminal = ">",
    pdf = "¶",
    git = "±",
    oil = "▸",
    help = "?",
    scratch = "·",
    ssh = "@",
}

--- `true` when Nerd Font glyphs can be drawn (option `icons`).
function M.enabled()
    local ok, v = pcall(geul.opt.get, "icons")
    return ok and v == true
end

local function basename(p)
    p = (p or ""):gsub("\\", "/"):gsub("/+$", "")
    return p:match("([^/]+)$") or p
end

--- Icon for a file or directory name (or path): `glyph, highlight_group`.
function M.get(name, is_dir)
    local base = basename(name)
    if is_dir then
        if not M.enabled() then
            return PLAIN_DIR, "IconDir"
        end
        local special = M.filenames[base:lower()]
        if special and base:sub(1, 1) == "." then
            return special[1], special[2]
        end
        return M.directory[1], M.directory[2]
    end
    if not M.enabled() then
        return PLAIN_FILE, "IconGray"
    end
    local lower = base:lower()
    local hit = M.filenames[lower]
    if not hit then
        local ext = lower:match("%.([%w_+-]+)$")
        hit = ext and M.extensions[ext]
    end
    hit = hit or M.default_file
    return hit[1], hit[2]
end

--- Icon for a special buffer kind (`terminal`, `pdf`, `git`, `oil`, `help`).
function M.kind(kind)
    if not M.enabled() then
        return PLAIN_KIND[kind] or PLAIN_FILE, (M.kinds[kind] or M.default_file)[2]
    end
    local hit = M.kinds[kind] or M.default_file
    return hit[1], hit[2]
end

--- `"<glyph> "` prefix for labels (empty string when the glyph is empty).
function M.prefix(name, is_dir)
    local g = M.get(name, is_dir)
    return (g and g ~= "") and (g .. " ") or ""
end

return M
