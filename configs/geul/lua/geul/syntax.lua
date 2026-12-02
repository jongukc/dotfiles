-- Pure-Lua dynamic Tree-sitter syntax loader, grammar discovery/installation
-- (`:TSInstall`, `:TSInfo`), sticky scope context, and AST-aware LaTeX prose
-- wrapper (`PLAN.md` Section 4 #2 & M3).
-- Zero grammars or `.scm` queries are compiled into Rust: parser libraries are
-- discovered on disk (geul's own dirs, the bundled runtime, or a read-only
-- Neovim / nvim-treesitter install) and registered through `geul.ts`.

local path = require("geul.path")
local display_width = require("geul.textformat").display_width

local M = {}

M.sticky_enabled = true

local EXT_TO_LANG = {
    rs = "rust",
    lua = "lua",
    c = "c",
    h = "c",
    cc = "cpp",
    cpp = "cpp",
    cxx = "cpp",
    hpp = "cpp",
    hh = "cpp",
    hxx = "cpp",
    py = "python",
    pyi = "python",
    js = "javascript",
    mjs = "javascript",
    cjs = "javascript",
    jsx = "javascript",
    ts = "typescript",
    mts = "typescript",
    cts = "typescript",
    tsx = "tsx",
    go = "go",
    java = "java",
    kt = "kotlin",
    kts = "kotlin",
    cs = "c_sharp",
    rb = "ruby",
    php = "php",
    swift = "swift",
    zig = "zig",
    nix = "nix",
    hs = "haskell",
    ml = "ocaml",
    scala = "scala",
    dart = "dart",
    ex = "elixir",
    exs = "elixir",
    erl = "erlang",
    r = "r",
    jl = "julia",
    sh = "bash",
    bash = "bash",
    zsh = "bash",
    ps1 = "powershell",
    psm1 = "powershell",
    json = "json",
    jsonc = "json",
    json5 = "json5",
    yaml = "yaml",
    yml = "yaml",
    toml = "toml",
    ini = "ini",
    xml = "xml",
    svg = "xml",
    html = "html",
    htm = "html",
    css = "css",
    scss = "scss",
    vue = "vue",
    svelte = "svelte",
    md = "markdown",
    markdown = "markdown",
    tex = "latex",
    sty = "latex",
    cls = "latex",
    bib = "bibtex",
    cmake = "cmake",
    mk = "make",
    scm = "query",
    vim = "vim",
    sql = "sql",
    proto = "proto",
    diff = "diff",
    patch = "diff",
    tf = "terraform",
    hcl = "hcl",
    glsl = "glsl",
    wgsl = "wgsl",
    palmer = "palmer",
    pasm = "pasm",
}

local BASENAME_TO_LANG = {
    Makefile = "make",
    makefile = "make",
    GNUmakefile = "make",
    Dockerfile = "dockerfile",
    ["CMakeLists.txt"] = "cmake",
    [".gitignore"] = "gitignore",
    COMMIT_EDITMSG = "gitcommit",
    ["Cargo.lock"] = "toml",
    [".bashrc"] = "bash",
    [".zshrc"] = "bash",
}

-- Filetype names that differ from the Tree-sitter language name.
local FT_TO_LANG = {
    sh = "bash",
    zsh = "bash",
    tex = "latex",
    plaintex = "latex",
    md = "markdown",
    js = "javascript",
    javascriptreact = "javascript",
    typescriptreact = "tsx",
    ts = "typescript",
    py = "python",
    rs = "rust",
    yml = "yaml",
    cs = "c_sharp",
    jsonc = "json",
}

local FENCE_ALIASES = {
    python3 = "python",
    shell = "bash",
    console = "bash",
    ["c++"] = "cpp",
    makefile = "make",
    viml = "vim",
    csharp = "c_sharp",
    golang = "go",
}

function M.resolve_lang(name)
    local low = name:lower()
    return FENCE_ALIASES[low] or FT_TO_LANG[low] or EXT_TO_LANG[low] or low
end

local SCOPE_NODE_KINDS = {
    function_declaration = true,
    function_definition = true,
    function_item = true,
    method_definition = true,
    impl_item = true,
    struct_item = true,
    enum_item = true,
    trait_item = true,
    class_definition = true,
    class_declaration = true,
    module_declaration = true,
    section = true,
    subsection = true,
    subsubsection = true,
    generic_environment = true,
}

-- Sticky scroll: scopes whose header line stays pinned at the top of a pane
-- while you scroll through them (drawn natively; see `sticky_header_lines`).
-- Environments are left out: `\begin{document}` would always stick.
M.sticky_kinds = {}
for kind in pairs(SCOPE_NODE_KINDS) do
    if kind ~= "generic_environment" then
        M.sticky_kinds[#M.sticky_kinds + 1] = kind
    end
end
for _, kind in ipairs({
    "part", "chapter", -- LaTeX
    "mod_item", -- Rust
    "namespace_definition", "class_specifier", "struct_specifier", -- C/C++
    "method_declaration", "interface_declaration", -- Go/Java
}) do
    M.sticky_kinds[#M.sticky_kinds + 1] = kind
end
table.sort(M.sticky_kinds)
M.sticky_max_lines = 5

--- Applies the sticky scroll settings (`M.sticky_enabled`, `M.sticky_kinds`,
--- `M.sticky_max_lines`) to the native renderer.
function M.apply_sticky()
    geul.opt.set("sticky_scroll", M.sticky_enabled and true or false)
    geul.opt.set("sticky_scroll_kinds", table.concat(M.sticky_kinds, ","))
    geul.opt.set("sticky_scroll_max", M.sticky_max_lines)
end

local TEX_SKIP_ENVS = {
    equation = true,
    ["equation*"] = true,
    align = true,
    ["align*"] = true,
    gather = true,
    ["gather*"] = true,
    tabular = true,
    table = true,
    ["table*"] = true,
    figure = true,
    ["figure*"] = true,
    verbatim = true,
    lstlisting = true,
    minted = true,
    tikzpicture = true,
    algorithm = true,
    algorithmic = true,
}

local function file_exists(p)
    if geul.host then
        return geul.host.is_file(p)
    end
    local f = io.open(p, "rb")
    if f then
        f:close()
        return true
    end
    return false
end

local function dir_exists(p)
    if geul.host then
        return geul.host.is_dir(p)
    end
    return false
end

local function getenv(name)
    local v = (geul.host and geul.host.getenv(name)) or os.getenv(name)
    if v == "" then
        return nil
    end
    return v
end

--- Shared-library extensions to try, most specific first. nvim-treesitter names
--- its parsers `<lang>.so` on every OS, so `.so` is always a fallback.
function M.lib_exts()
    local os_name = geul.platform and geul.platform().os or ""
    if os_name == "windows" then
        return { "dll", "so" }
    elseif os_name == "macos" then
        return { "dylib", "so" }
    end
    return { "so" }
end

--- The primary extension `:TSInstall` produces on this platform.
function M.lib_ext()
    return M.lib_exts()[1]
end

-- Search locations are `{ label, parsers = dir, queries = dir, writable = bool }`
-- pairs: a parser found in a location uses that location's queries first, since
-- queries are written against a specific grammar revision.
local search_cache = nil

local function add_location(list, seen, label, parsers, queries)
    if not parsers or parsers == "" then
        return
    end
    parsers = path.normalize(parsers)
    queries = queries and path.normalize(queries) or nil
    local key = path.is_windows() and parsers:lower() or parsers
    if seen[key] then
        return
    end
    seen[key] = true
    list[#list + 1] = { label = label, parsers = parsers, queries = queries }
end

local function nvim_data_dirs()
    local dirs = {}
    local appname = getenv("NVIM_APPNAME") or "nvim"
    local xdg = getenv("XDG_DATA_HOME")
    if xdg then
        dirs[#dirs + 1] = path.join(xdg, appname)
    end
    if path.is_windows() then
        local lad = getenv("LOCALAPPDATA")
        if lad then
            dirs[#dirs + 1] = path.join(lad, appname .. "-data")
        end
    end
    local home = geul.home_dir and geul.home_dir() or getenv("HOME")
    if home then
        dirs[#dirs + 1] = path.join(home, ".local/share", appname)
    end
    return dirs
end

-- Neovim install prefixes whose `lib/nvim/parser` holds Neovim's own bundled parsers.
local function nvim_prefixes()
    local prefixes = {}
    local exe = geul.host and geul.host.which("nvim")
    if exe then
        local real = geul.host.realpath(exe) or exe
        prefixes[#prefixes + 1] = path.dirname(path.dirname(real))
    end
    if path.is_windows() then
        for _, var in ipairs({ "ProgramFiles", "ProgramW6432", "ProgramFiles(x86)" }) do
            local pf = getenv(var)
            if pf then
                prefixes[#prefixes + 1] = path.join(pf, "Neovim")
            end
        end
        local lad = getenv("LOCALAPPDATA")
        if lad then
            prefixes[#prefixes + 1] = path.join(lad, "Programs/Neovim")
        end
        local home = geul.home_dir and geul.home_dir()
        if home then
            prefixes[#prefixes + 1] = path.join(home, "scoop/apps/neovim/current")
        end
    else
        for _, p in ipairs({ "/usr/local", "/usr", "/opt/homebrew", "/opt/nvim-linux-x86_64", "/opt/nvim-linux-arm64", "/opt/nvim" }) do
            prefixes[#prefixes + 1] = p
        end
    end
    return prefixes
end

--- Ordered grammar search locations (cached; pass `true` to rescan).
function M.search_locations(refresh)
    if search_cache and not refresh then
        return search_cache
    end
    local list, seen = {}, {}
    local cfg = geul.config_dir and geul.config_dir()
    local data = geul.data_dir and geul.data_dir()
    local rt = geul.runtime_dir and geul.runtime_dir()
    if cfg then
        add_location(list, seen, "config", path.join(cfg, "parsers"), path.join(cfg, "queries"))
    end
    if data then
        add_location(list, seen, "data", path.join(data, "parsers"), path.join(data, "queries"))
    end
    if rt then
        add_location(list, seen, "bundled", path.join(rt, "parsers"), path.join(rt, "queries"))
    end
    for _, extra in ipairs(M.extra_locations or {}) do
        add_location(list, seen, extra.label or "custom", extra.parsers, extra.queries)
    end

    -- Read-only reuse of grammars a Neovim / nvim-treesitter install already built.
    for _, d in ipairs(nvim_data_dirs()) do
        if dir_exists(d) then
            add_location(list, seen, "nvim", path.join(d, "site/parser"), path.join(d, "site/queries"))
            local plugin_dirs = { path.join(d, "lazy/nvim-treesitter") }
            local pack = path.join(d, "site/pack")
            local packs = geul.host and dir_exists(pack) and geul.host.readdir(pack) or {}
            for _, p in ipairs(packs) do
                for _, kind in ipairs({ "start", "opt" }) do
                    plugin_dirs[#plugin_dirs + 1] = path.join(pack, p.name, kind, "nvim-treesitter")
                end
            end
            for _, pd in ipairs(plugin_dirs) do
                if dir_exists(pd) then
                    local q = path.join(pd, "queries")
                    if not dir_exists(q) then
                        q = path.join(pd, "runtime/queries")
                    end
                    add_location(list, seen, "nvim-treesitter", path.join(pd, "parser"), q)
                    -- nvim-treesitter `main` installs parsers in `site/parser` but ships
                    -- queries inside the plugin: offer them as a query fallback.
                    list[#list + 1] = { label = "nvim-treesitter queries", parsers = nil, queries = q }
                end
            end
        end
    end
    for _, prefix in ipairs(nvim_prefixes()) do
        local pdir = path.join(prefix, "lib/nvim/parser")
        if dir_exists(pdir) then
            add_location(list, seen, "neovim", pdir, path.join(prefix, "share/nvim/runtime/queries"))
        end
    end
    search_cache = list
    return list
end

--- Backwards-compatible `(parser_dirs, query_dirs)` lists.
function M.default_search_paths()
    local parsers, queries = {}, {}
    for _, loc in ipairs(M.search_locations()) do
        if loc.parsers then
            parsers[#parsers + 1] = loc.parsers
        end
        if loc.queries then
            queries[#queries + 1] = loc.queries
        end
    end
    return parsers, queries
end

function M.language_for_filetype(ft)
    if not ft or ft == "" then
        return nil
    end
    return FT_TO_LANG[ft] or ft
end

function M.detect_language(buf_id)
    local ft = geul.buf.filetype(buf_id)
    if ft and ft ~= "" then
        return M.language_for_filetype(ft)
    end
    local p = geul.buf.path(buf_id)
    if not p or p == "" then
        return nil
    end
    local base = p:match("([^/\\]+)$") or p
    if BASENAME_TO_LANG[base] then
        return BASENAME_TO_LANG[base]
    end
    local ext = base:match("%.([^.]+)$")
    if ext then
        return EXT_TO_LANG[ext:lower()]
    end
    return nil
end

local QUERY_KINDS = { "indents", "locals", "injections", "textobjects" }

local function find_queries(lang, query_dirs)
    for _, qdir in ipairs(query_dirs) do
        local hl = path.join(qdir, lang, "highlights.scm")
        if file_exists(hl) then
            local qmap = { highlights = hl }
            for _, kind in ipairs(QUERY_KINDS) do
                local p = path.join(qdir, lang, kind .. ".scm")
                if file_exists(p) then
                    qmap[kind] = p
                end
            end
            return qmap, qdir
        end
    end
    return {}, nil
end

local function find_lib(lang, dir)
    for _, ext in ipairs(M.lib_exts()) do
        for _, name in ipairs({ lang .. "." .. ext, "libtree-sitter-" .. lang .. "." .. ext, "tree-sitter-" .. lang .. "." .. ext }) do
            local cand = path.join(dir, name)
            if file_exists(cand) then
                return cand
            end
        end
    end
    return nil
end

--- Locates `lang`'s parser library and query files. Returns `lib_path, queries,
--- info` where `info = { location = label, query_dir = dir }`, or `nil`.
function M.find_grammar_files(lang, opts)
    local locations
    if opts and (opts.parser_dirs or opts.query_dirs) then
        locations = {}
        for _, d in ipairs(opts.parser_dirs or {}) do
            locations[#locations + 1] = { label = "custom", parsers = d }
        end
        for _, d in ipairs(opts.query_dirs or {}) do
            locations[#locations + 1] = { label = "custom", queries = d }
        end
        if not opts.parser_dirs then
            for _, loc in ipairs(M.search_locations()) do
                if loc.parsers then
                    locations[#locations + 1] = { label = loc.label, parsers = loc.parsers }
                end
            end
        end
    else
        locations = M.search_locations()
    end

    local lib_path, home = nil, nil
    for _, loc in ipairs(locations) do
        if loc.parsers then
            lib_path = find_lib(lang, loc.parsers)
            if lib_path then
                home = loc
                break
            end
        end
    end
    if not lib_path then
        return nil, nil, nil
    end
    local query_dirs = {}
    if home.queries then
        query_dirs[1] = home.queries
    end
    for _, loc in ipairs(locations) do
        if loc.queries and loc ~= home then
            query_dirs[#query_dirs + 1] = loc.queries
        end
    end
    local qmap, qdir = find_queries(lang, query_dirs)
    return lib_path, qmap, { location = home.label, query_dir = qdir }
end

-- Per-language registration state: `registered[lang] = { lib, queries, location }`,
-- `missing[lang] = true` (negative cache until the search is refreshed), and
-- `failed[lang] = error string`.
M.registered = {}
local missing = {}
M.failed = {}
local find_opts

function M.ensure_registered(lang, opts)
    if M.registered[lang] then
        return true
    end
    if missing[lang] then
        return false
    end
    local lib_path, qmap, info = M.find_grammar_files(lang, opts or find_opts)
    if not lib_path then
        missing[lang] = true
        return false
    end
    local native_q = {}
    for k, v in pairs(qmap or {}) do
        native_q[k] = path.native(v)
    end
    geul.ts.register(lang, path.native(lib_path), {
        symbol = "tree_sitter_" .. lang:gsub("-", "_"),
        queries = native_q,
    })
    M.registered[lang] = {
        lib = lib_path,
        queries = qmap or {},
        location = info and info.location,
        query_dir = info and info.query_dir,
    }
    missing[lang] = nil
    return true
end

--- Forgets cached discovery results so the next attach rescans the disk
--- (after `:TSInstall`, or when grammars were added by hand).
function M.refresh_search(lang)
    search_cache = nil
    if lang then
        missing[lang] = nil
        M.failed[lang] = nil
    else
        missing = {}
        M.failed = {}
    end
end

function M.attach_and_highlight(buf_id, opts)
    local lang = M.detect_language(buf_id)
    if not lang then
        return false
    end
    local cur_ft = geul.buf.filetype(buf_id)
    if not cur_ft or #cur_ft == 0 then
        geul.buf.set_filetype(buf_id, lang)
    end
    if M.failed[lang] or not M.ensure_registered(lang, opts) then
        return false
    end
    if geul.ts.buffer_language(buf_id) ~= lang then
        local ok, err = geul.ts.attach(buf_id, lang)
        if not ok then
            M.failed[lang] = tostring(err)
            geul.notify("Tree-sitter " .. lang .. ": " .. tostring(err), "error")
            return false
        end
        local markview = package.loaded["geul.markview"]
        if lang == "markdown" and markview and markview.markdown_attached then
            markview.markdown_attached(buf_id)
        end
    end
    geul.ts.highlight(buf_id)
    M.update_sticky_context(buf_id)
    return true
end

--- Re-discovers `lang` (e.g. after `:TSInstall`) and re-attaches every open
--- buffer using it. Buffers are detached first so no parser outlives its library.
function M.reload_language(lang, opts)
    local bufs = {}
    local all = geul.buf.list()
    for _, id in ipairs(all) do
        if geul.ts.buffer_language(id) == lang or M.detect_language(id) == lang then
            bufs[#bufs + 1] = id
            if geul.ts.buffer_language(id) then
                geul.ts.detach(id)
            end
        end
    end
    M.registered[lang] = nil
    M.refresh_search(lang)
    local attached = 0
    for _, id in ipairs(bufs) do
        if M.attach_and_highlight(id, opts) then
            attached = attached + 1
        end
    end
    local markview = package.loaded["geul.markview"]
    if markview and markview.refresh then
        M.ensure_registered(lang, opts)
        for _, id in ipairs(all) do
            pcall(markview.refresh, id)
        end
    end
    return attached
end

-- Sticky scroll is drawn natively now; this only removes the context line
-- older versions inserted above the cursor.
function M.update_sticky_context(buf_id)
    geul.extmark.clear("sticky_context", buf_id)
end

function M.jump_to_context()
    local cur = geul.cursor.get()
    local ancestors = geul.ts.ancestors(0, cur.byte)
    local target = nil
    for _, node in ipairs(ancestors) do
        if SCOPE_NODE_KINDS[node.kind] and node.start_line < cur.line then
            target = node
        end
    end
    if target then
        geul.cursor.set(target.start_line, 0)
    end
end

-- AST-aware LaTeX prose wrapper (`TexFormatExpr` parity): wraps prose at
-- `textwidth` (default 80) while skipping math, table, and verbatim environments.
-- Lines starting with these commands are structure, not prose: never joined.
local TEX_STRUCTURE = {}
for name in ([[documentclass usepackage RequirePackage newcommand renewcommand
    providecommand def let input include includeonly label caption maketitle title
    author date bibliography bibliographystyle printbibliography part chapter
    section subsection subsubsection paragraph subparagraph item centering
    includegraphics hline toprule midrule bottomrule vspace hspace newpage
    clearpage noindent tableofcontents appendix begin end]]):gmatch("%a+") do
    TEX_STRUCTURE[name] = true
end

-- The first percent sign preceded by an even number of backslashes.
local function comment_start(line)
    local escapes = 0
    for i = 1, #line do
        local char = line:sub(i, i)
        if char == "\\" then
            escapes = escapes + 1
        else
            if char == "%" and escapes % 2 == 0 then
                return i
            end
            escapes = 0
        end
    end
end

--- Formats the paragraph of prose around the cursor to `textwidth`. Returns
--- the 0-based line the formatted block starts on (`nil` when nothing was
--- formatted). `quiet` skips the "skipped math" notices (for `gq` ranges).
--- Optional `min_line` and `max_line` are 0-based and inclusive.
function M.tex_format_paragraph(buf_id, textwidth, quiet, min_line, max_line)
    buf_id = buf_id or 0
    local notify = quiet and function() end or geul.notify
    textwidth = textwidth or geul.opt.get("textwidth") or 80
    local cur = geul.cursor.get(buf_id)
    if not cur or (min_line and cur.line < min_line) or (max_line and cur.line > max_line) then
        return
    end

    -- Check AST ancestors when latex parser is attached
    if geul.ts.buffer_language(buf_id) == "latex" then
        local ancestors = geul.ts.ancestors(buf_id, cur.byte)
        for _, node in ipairs(ancestors) do
            if node.kind == "math_environment"
                or node.kind == "displayed_equation"
                or node.kind == "inline_formula"
                or node.kind == "verbatim_environment"
            then
                notify("TexFormat: skipped math/verbatim AST node")
                return
            end
            if node.kind == "generic_environment" then
                local env_name = node.first_line:match("\\begin%{([^%}]+)%}")
                if env_name and TEX_SKIP_ENVS[env_name] then
                    notify("TexFormat: skipped \\begin{" .. env_name .. "}")
                    return
                end
            end
        end
    end

    local total = geul.buf.line_count(buf_id)
    local all = geul.buf.get_lines(buf_id, 0, total)
    local l0 = cur.line + 1 -- 1-based into `all`
    if not all[l0] or not all[l0]:match("%S") then
        return
    end

    -- Fallback textual environment guard when no Tree-sitter `latex` grammar is loaded.
    local env_stack = {}
    for i = 1, l0 - 1 do
        local line = all[i]
        local comment = comment_start(line)
        if comment then
            line = line:sub(1, comment - 1)
        end
        for cmd, name in line:gmatch("\\([be]%a*)%{([^}]+)%}") do
            if cmd == "begin" then
                env_stack[#env_stack + 1] = name
            elseif cmd == "end" and env_stack[#env_stack] == name then
                env_stack[#env_stack] = nil
            end
        end
    end
    for _, env_name in ipairs(env_stack) do
        if TEX_SKIP_ENVS[env_name] then
            notify("TexFormat: skipped \\begin{" .. env_name .. "}")
            return
        end
    end

    local function is_wrappable(line)
        if not line or not line:match("%S") then
            return false
        end
        local trimmed = line:match("^%s*(.-)%s*$")
        if trimmed:sub(1, 1) == "%" then
            return false
        end
        if trimmed:match("^\\begin%{") or trimmed:match("^\\end%{") then
            return false
        end
        local cmd = trimmed:match("^\\(%a+)")
        if cmd and TEX_STRUCTURE[cmd] then
            return false
        end
        return true
    end

    if not is_wrappable(all[l0]) then
        return
    end

    local s = l0
    local first = math.max(1, (min_line or 0) + 1)
    while s > first and is_wrappable(all[s - 1]) do
        s = s - 1
    end
    local e = l0
    local last = math.min(#all, (max_line or (total - 1)) + 1)
    while e < last and is_wrappable(all[e + 1]) do
        e = e + 1
    end

    local wrapped = {}
    local indent, indent_width, cur_line, cur_width
    for i = s, e do
        local line = all[i]
        local comment = comment_start(line)
        local prose = comment and line:sub(1, comment - 1) or line
        local tail, tail_start, tail_width
        if comment then
            tail_start = prose:find("%s*$")
            tail = line:sub(tail_start)
            tail_width = display_width(tail)
        end
        if not cur_line then
            indent = prose:match("^%s*")
            indent_width = display_width(indent)
        end
        for word, after_word in prose:gmatch("(%S+)()") do
            local word_width = display_width(word)
            local needed = word_width
            if after_word == tail_start and indent_width + word_width + tail_width <= textwidth then
                needed = needed + tail_width
            end
            if cur_line and cur_width + 1 + needed <= textwidth then
                cur_line = cur_line .. " " .. word
                cur_width = cur_width + 1 + word_width
            else
                if cur_line then
                    wrapped[#wrapped + 1] = cur_line
                end
                cur_line = indent .. word
                cur_width = indent_width + word_width
            end
        end
        -- Keep the comment on the last line of this segment. Joining the
        -- following line here would make TeX treat its prose as a comment.
        if tail then
            wrapped[#wrapped + 1] = cur_line .. tail
            cur_line = nil
        end
    end
    if cur_line then
        wrapped[#wrapped + 1] = cur_line
    end

    geul.buf.set_lines(buf_id, s - 1, e, wrapped)
    return s - 1
end


local function split_args(args)
    local out = {}
    for w in (args or ""):gmatch("%S+") do
        out[#out + 1] = w
    end
    return out
end

--- `:TSInfo` buffer: platform, search locations, build tools, per-language status.
function M.info_lines()
    local install = require("geul.ts_install")
    local lines = {}
    local function add(s)
        lines[#lines + 1] = s
    end
    local plat = geul.platform()
    add(string.format("Tree-sitter  ·  %s/%s  ·  parser extension .%s", plat.os, plat.arch, M.lib_ext()))
    add("Commands: :TSInstall <lang..>  :TSUpdate [lang..]  :TSUninstall <lang..>  :TSInfo  :TSLog")
    add(string.rep("─", 78))
    add("Search locations (first match wins; queries prefer the parser's location):")
    for _, loc in ipairs(M.search_locations(true)) do
        if loc.parsers then
            local mark = dir_exists(loc.parsers) and "✓" or "·"
            add(string.format("  %s %-16s %s", mark, loc.label, loc.parsers))
        end
        if loc.queries then
            local mark = dir_exists(loc.queries) and "✓" or "·"
            add(string.format("  %s %-16s %s", mark, "  queries", loc.queries))
        end
    end
    add("")
    add("Install target: " .. (install.parser_dir() or "?"))
    add("Build tools (tried in order):")
    for _, t in ipairs(install.describe_tools()) do
        add("  " .. t)
    end
    add("")
    add("Languages:")
    local langs, seen = {}, {}
    local function want(l)
        if l and not seen[l] then
            seen[l] = true
            langs[#langs + 1] = l
        end
    end
    for _, id in ipairs(geul.buf.list()) do
        want(M.detect_language(id))
    end
    for l in pairs(M.registered) do
        want(l)
    end
    for _, loc in ipairs(M.search_locations()) do
        if loc.parsers and geul.host and dir_exists(loc.parsers) then
            for _, e in ipairs(geul.host.readdir(loc.parsers) or {}) do
                for _, ext in ipairs(M.lib_exts()) do
                    local l = e.name:match("^(.-)%." .. ext .. "$")
                    if l and not e.is_dir then
                        want((l:gsub("^libtree%-sitter%-", ""):gsub("^tree%-sitter%-", "")))
                    end
                end
            end
        end
    end
    table.sort(langs)
    for _, l in ipairs(langs) do
        local lib, qmap, info = M.find_grammar_files(l)
        local attached = 0
        for _, id in ipairs(geul.buf.list()) do
            if geul.ts.buffer_language(id) == l then
                attached = attached + 1
            end
        end
        local status
        if M.failed[l] then
            status = "error: " .. M.failed[l]
        elseif lib then
            local kinds = {}
            for _, k in ipairs({ "highlights", "injections", "locals", "indents", "textobjects" }) do
                if qmap and qmap[k] then
                    kinds[#kinds + 1] = k:sub(1, 2)
                end
            end
            status = string.format(
                "%-15s queries[%s]%s  %s",
                info.location,
                table.concat(kinds, ","),
                attached > 0 and string.format("  %d buf", attached) or "",
                lib
            )
        elseif install.known(l) then
            status = "not installed  (:TSInstall " .. l .. ")"
        else
            status = "not installed  (no known grammar source)"
        end
        add(string.format("  %-16s %s", l, status))
    end
    local pending = install.pending()
    if #pending > 0 then
        add("")
        add("Installing: " .. table.concat(pending, ", "))
    end
    return lines
end

geul._ts_reports = geul._ts_reports or {}
local reports = geul._ts_reports

local function bind_report(buf_id, report)
    geul.keymap.set("n", "q", function()
        geul.buf.set_active(report.previous)
        reports[buf_id] = nil
        geul.buf.delete(buf_id)
    end, { buffer = buf_id, desc = report.kind == "info" and "Close TSInfo" or "Close TSLog" })
    if report.kind == "info" then
        geul.keymap.set("n", "r", function()
            geul.buf.set_text(buf_id, table.concat(M.info_lines(), "\n"))
            geul.buf.mark_saved(buf_id)
        end, { buffer = buf_id, desc = "Refresh TSInfo" })
    end
end

function M._show_report(kind, lines)
    local previous = geul.buf.current()
    local report = reports[previous]
    local content = table.concat(lines, "\n")
    if report and report.kind == kind then
        geul.buf.set_text(previous, content)
        geul.buf.mark_saved(previous)
        return previous
    end
    local buf_id = geul.buf.create_virtual("ts", "ts://" .. kind, content, { filetype = "ts" .. kind })
    report = { kind = kind, previous = previous }
    reports[buf_id] = report
    geul.buf.mark_saved(buf_id)
    bind_report(buf_id, report)
    return buf_id
end

function M.show_info()
    return M._show_report("info", M.info_lines())
end

function M.setup(opts)
    opts = opts or {}
    geul.off("geul.syntax")
    M.registered = {}
    M.failed = {}
    M.refresh_search()
    M.extra_locations = opts.locations
    -- Picker previews are colored natively; they need the same language map.
    if geul.ui and geul.ui.set_preview_languages then
        local map = {}
        for ext, lang in pairs(EXT_TO_LANG) do
            map[ext] = lang
        end
        for base, lang in pairs(BASENAME_TO_LANG) do
            map[base:lower()] = lang
        end
        geul.ui.set_preview_languages(map)
    end
    -- `parsers = { lang = { url, revision, location, generate } }` adds grammar
    -- sources; `install = { prefer_git = true }` fetches with git instead of curl.
    if opts.parsers or opts.install then
        local ti = require("geul.ts_install")
        ti.add_parsers(opts.parsers)
        ti.prefer_git = opts.install and opts.install.prefer_git or false
    end
    -- Explicit `parser_dirs`/`query_dirs` replace discovery; otherwise use locations.
    find_opts = (opts.parser_dirs or opts.query_dirs) and opts or nil

    local function refresh_buf(buf_id)
        M.attach_and_highlight(buf_id, find_opts)
    end

    geul.on("BufRead", function(ev)
        if ev and ev.buffer then
            refresh_buf(ev.buffer)
        end
    end, { group = "geul.syntax" })

    geul.on("BufNew", function(ev)
        if ev and ev.buffer then
            refresh_buf(ev.buffer)
        end
    end, { group = "geul.syntax" })

    geul.on("BufDelete", function(ev)
        reports[ev.buffer] = nil
    end, { group = "geul.syntax" })

    geul.on("FileType", function(ev)
        if ev and ev.buffer then
            refresh_buf(ev.buffer)
        end
    end, { group = "geul.syntax" })

    geul.on("TextChanged", function(ev)
        if ev and ev.buffer then
            if geul.ts.buffer_language(ev.buffer) then
                geul.ts.highlight(ev.buffer)
            else
                refresh_buf(ev.buffer)
            end
        end
    end, { group = "geul.syntax" })

    -- `:TSInstall` finished: re-discover and re-attach the language everywhere.
    geul.on("TSInstalled", function(ev)
        if ev and ev.lang then
            M.reload_language(ev.lang, find_opts)
        end
    end, { group = "geul.syntax" })

    M.apply_sticky()
    geul.keymap.set("n", "<leader>Tc", function()
        M.sticky_enabled = not M.sticky_enabled
        M.apply_sticky()
        geul.notify("sticky scroll: " .. (M.sticky_enabled and "on" or "off"))
    end, { desc = "Toggle sticky scroll" })

    geul.keymap.set("n", "[c", function()
        M.jump_to_context()
    end, { desc = "Jump to enclosing scope" })

    geul.cmd.ex("TexFormat", function()
        M.tex_format_paragraph(0, require("geul.textformat").width(0))
    end, { desc = "AST-aware LaTeX prose wrap" })
    geul.keymap.set("n", "<leader>gq", function()
        M.tex_format_paragraph(0, require("geul.textformat").width(0))
    end, { desc = "Format LaTeX prose paragraph" })

    -- Grammar management (`nvim-treesitter` parity). Builds run as background
    -- local-host jobs, so the editor stays responsive while compiling.
    geul.cmd.ex("TSInstall", function(args)
        local langs = split_args(args)
        if #langs == 0 then
            local l = M.detect_language(0)
            if l then
                langs = { l }
            end
        end
        if #langs == 0 then
            geul.notify("TSInstall: give a language, e.g. :TSInstall rust python", "warn")
            return
        end
        require("geul.ts_install").install(langs, { force = true })
    end, { desc = "Download and compile Tree-sitter grammars" })
    geul.cmd.ex("TSUpdate", function(args)
        require("geul.ts_install").update(split_args(args))
    end, { desc = "Rebuild installed Tree-sitter grammars" })
    geul.cmd.ex("TSUninstall", function(args)
        local ti = require("geul.ts_install")
        for _, l in ipairs(split_args(args)) do
            local ok, err = ti.uninstall(l)
            geul.notify(ok and ("TSUninstall: removed " .. l) or ("TSUninstall " .. l .. ": " .. tostring(err)),
                ok and "info" or "error")
            M.reload_language(l, find_opts)
        end
    end, { desc = "Remove Tree-sitter grammars installed by :TSInstall" })
    geul.cmd.ex("TSInfo", function()
        M.show_info()
    end, { desc = "Tree-sitter grammar status, search paths and build tools" })
    geul.cmd.ex("TSLog", function()
        require("geul.ts_install").show_log()
    end, { desc = "Show the last :TSInstall build log" })

    require("geul.ts_install").cleanup_stale()

    -- Highlight any buffers already open at startup / after `:reload`.
    for _, id in ipairs(geul.buf.list()) do
        if reports[id] then
            bind_report(id, reports[id])
        end
        refresh_buf(id)
    end
end

return M
