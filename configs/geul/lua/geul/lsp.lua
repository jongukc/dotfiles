-- Pure-Lua LSP orchestration, diagnostics rendering, completion + snippets,
-- and direct external formatting (`PLAN.md` M6).
-- Zero server configs or formatter policies are compiled into Rust.

local M = {}

M.format_on_save = true
M.inlay_hints_enabled = false
M.skip_next_format = false

local IS_WINDOWS = package.config:sub(1, 1) == "\\"
local SERVER_SPECS, FORMATTERS

-- Executable discovery is lazy (only for filetypes that are actually opened) and
-- cached on the `geul` table, which survives `:reload` (unlike `package.loaded`).
-- The cache is keyed by PATH/PATHEXT so changing them refreshes it; `:LspRestart`
-- clears it explicitly (e.g. after installing a server).
local function exe_cache()
    local remote = (geul.backend and geul.backend.is_remote()) and true or false
    local key = (geul.host.getenv("PATH") or "") .. "\0" .. (geul.host.getenv("PATHEXT") or "")
    local cache = geul._lsp_exe_cache
    if type(cache) ~= "table" or cache.key ~= key or cache.remote ~= remote then
        cache = { key = key, remote = remote, found = {}, missing = {}, remote_bins = nil }
        geul._lsp_exe_cache = cache
    end
    return cache
end

local function search_dirs()
    local dirs, seen = {}, {}
    local function add(dir)
        if not dir then
            return
        end
        dir = dir:gsub('^"(.*)"$', "%1"):gsub("[/\\]+$", "")
        local k = IS_WINDOWS and dir:lower() or dir
        if #dir > 0 and not seen[k] then
            seen[k] = true
            dirs[#dirs + 1] = dir
        end
    end
    for part in (geul.host.getenv("PATH") or ""):gmatch(IS_WINDOWS and "[^;]+" or "[^:]+") do
        add(part)
    end
    -- Read environment variables through Rust for Unicode paths on Windows.
    local env = geul.host.getenv
    local home = (geul.home_dir and geul.home_dir()) or env("HOME") or env("USERPROFILE")
    if home and #home > 0 then
        -- Read-only lookup of existing Mason / Cargo / local toolchains.
        add(home .. "/.local/share/nvim/mason/bin")
        add(home .. "/.cargo/bin")
        add(home .. "/.local/bin")
    end
    if IS_WINDOWS then
        -- Mason on Windows installs into `%LOCALAPPDATA%\nvim-data\mason\bin`.
        local local_app = env("LOCALAPPDATA")
        if (not local_app or #local_app == 0) and home and #home > 0 then
            local_app = home .. "/AppData/Local"
        end
        if local_app and #local_app > 0 then
            add(local_app .. "/nvim-data/mason/bin")
        end
    end
    return dirs
end

-- Windows: only extensions CreateProcess can launch (npm installs `.cmd` shims next
-- to extensionless shell scripts, which cannot be spawned), in PATHEXT order.
local function exe_suffixes(bin_name)
    if not IS_WINDOWS then
        return { "" }
    end
    local pathext = (geul.host.getenv("PATHEXT") or ".COM;.EXE;.BAT;.CMD"):lower()
    local lower = bin_name:lower()
    local runnable = { [".exe"] = true, [".cmd"] = true, [".bat"] = true, [".com"] = true }
    local out = {}
    for ext in pathext:gmatch("[^;]+") do
        if lower:sub(-#ext) == ext then
            return { "" }
        end
        if runnable[ext] then
            out[#out + 1] = ext
        end
    end
    table.sort(out, function(a, b)
        -- Prefer real executables over batch shims.
        return (a == ".exe" and 0 or 1) < (b == ".exe" and 0 or 1)
    end)
    return out
end

local REMOTE_PROBE = [[
PATH="$PATH:$HOME/.cargo/bin:$HOME/.local/bin:$HOME/.local/share/nvim/mason/bin"
export PATH
for b do
  p=$(command -v -- "$b" 2>/dev/null)
  if [ -n "$p" ]; then
    printf '%s=%s\n' "$b" "$p"
  fi
done
]]

local function probe_remote_bins(cache, bin_name)
    cache.remote_bins = cache.remote_bins or {}
    local args = { "-c", REMOTE_PROBE, "sh" }
    local pending = {}
    local function add(bin)
        if type(bin) == "string" and bin ~= "" and not bin:find("[/\\]")
            and not (pending[bin] or cache.remote_bins[bin] or cache.missing[bin]) then
            pending[bin] = true
            args[#args + 1] = bin
        end
    end
    add(bin_name)
    for _, spec in ipairs(M.servers) do
        add(spec.bin)
    end
    if M.servers ~= SERVER_SPECS then
        for _, spec in ipairs(SERVER_SPECS) do
            add(spec.bin)
        end
    end
    for _, spec in pairs(FORMATTERS) do
        add(spec.bin)
    end
    local res = geul.proc.run("sh", args)
    if res and res.status == 0 and res.stdout then
        for line in res.stdout:gmatch("[^\r\n]+") do
            local k, v = line:match("^([^=]+)=(.+)$")
            if k and v then
                cache.remote_bins[k] = v
            end
        end
        for bin in pairs(pending) do
            if not cache.remote_bins[bin] then
                cache.missing[bin] = true
            end
        end
    end
    return cache.remote_bins
end

local function is_file(path)
    local st = geul.fs.stat(path)
    return st ~= nil and not st.is_dir
end

local function find_executable(bin_name)
    if bin_name:find("[/\\]") then
        return is_file(bin_name) and bin_name or nil
    end
    local cache = exe_cache()
    if cache.found[bin_name] then
        return cache.found[bin_name]
    end
    if cache.missing[bin_name] then
        return nil
    end
    local exe
    if cache.remote then
        exe = (cache.remote_bins or {})[bin_name] or probe_remote_bins(cache, bin_name)[bin_name]
    else
        local suffixes = exe_suffixes(bin_name)
        for _, dir in ipairs(search_dirs()) do
            for _, ext in ipairs(suffixes) do
                local candidate = dir .. (IS_WINDOWS and "\\" or "/") .. bin_name .. ext
                if is_file(candidate) then
                    exe = candidate
                    break
                end
            end
            if exe then
                break
            end
        end
    end
    if exe then
        cache.found[bin_name] = exe
    else
        cache.missing[bin_name] = true
    end
    return exe
end

M.find_executable = find_executable

--- Forget cached executable lookups (next attach/format searches PATH again).
function M.clear_executable_cache()
    geul._lsp_exe_cache = nil
end

SERVER_SPECS = {
    {
        name = "clangd",
        bin = "clangd",
        args = { "--background-index", "--clang-tidy" },
        filetypes = { "c", "cpp", "objc", "objcpp", "cuda" },
        root_markers = { "compile_commands.json", ".clangd", ".git" },
    },
    {
        name = "rust_analyzer",
        bin = "rust-analyzer",
        args = {},
        filetypes = { "rust" },
        root_markers = { "Cargo.toml", ".git" },
    },
    {
        name = "ts_ls",
        bin = "typescript-language-server",
        args = { "--stdio" },
        filetypes = { "typescript", "typescriptreact", "javascript", "javascriptreact" },
        root_markers = { "tsconfig.json", "jsconfig.json", "package.json", ".git" },
    },
    {
        name = "basedpyright",
        bin = "basedpyright-langserver",
        args = { "--stdio" },
        filetypes = { "python" },
        root_markers = { "pyproject.toml", "pyrightconfig.json", "setup.py", ".git" },
    },
    {
        name = "ruff",
        bin = "ruff",
        args = { "server" },
        filetypes = { "python" },
        root_markers = { "ruff.toml", "pyproject.toml", ".git" },
    },
    {
        name = "html",
        bin = "vscode-html-language-server",
        args = { "--stdio" },
        filetypes = { "html" },
        root_markers = { "package.json", ".git" },
    },
    {
        name = "cssls",
        bin = "vscode-css-language-server",
        args = { "--stdio" },
        filetypes = { "css", "scss", "less" },
        root_markers = { "package.json", ".git" },
    },
    {
        name = "tailwindcss",
        bin = "tailwindcss-language-server",
        args = { "--stdio" },
        filetypes = { "html", "css", "javascriptreact", "typescriptreact", "svelte", "vue" },
        root_markers = { "tailwind.config.js", "tailwind.config.ts", "postcss.config.js" },
    },
    {
        name = "dockerls",
        bin = "docker-langserver",
        args = { "--stdio" },
        filetypes = { "dockerfile" },
        root_markers = { "Dockerfile", ".git" },
    },
    {
        name = "sqlls",
        bin = "sql-language-server",
        args = { "up", "--method", "stdio" },
        filetypes = { "sql" },
        root_markers = { ".sqllsrc.json", ".git" },
    },
    {
        name = "terraformls",
        bin = "terraform-ls",
        args = { "serve" },
        filetypes = { "terraform", "hcl" },
        root_markers = { ".terraform", ".git" },
    },
    {
        name = "jsonls",
        bin = "vscode-json-language-server",
        args = { "--stdio" },
        filetypes = { "json", "jsonc" },
        root_markers = { "package.json", ".git" },
    },
    {
        name = "yamlls",
        bin = "yaml-language-server",
        args = { "--stdio" },
        filetypes = { "yaml" },
        root_markers = { ".git" },
    },
    {
        name = "lua_ls",
        bin = "lua-language-server",
        args = {},
        filetypes = { "lua" },
        root_markers = { ".luarc.json", ".luarc.jsonc", ".stylua.toml", ".git" },
        settings = {
            Lua = {
                diagnostics = { globals = { "geul" } },
            },
        },
    },
}

FORMATTERS = {
    lua = { bin = "stylua", args = function(p) return { p } end },
    javascript = { bin = "prettier", args = function(p) return { "--write", p } end },
    javascriptreact = { bin = "prettier", args = function(p) return { "--write", p } end },
    typescript = { bin = "prettier", args = function(p) return { "--write", p } end },
    typescriptreact = { bin = "prettier", args = function(p) return { "--write", p } end },
    tsx = { bin = "prettier", args = function(p) return { "--write", p } end },
    jsx = { bin = "prettier", args = function(p) return { "--write", p } end },
    json = { bin = "prettier", args = function(p) return { "--write", p } end },
    yaml = { bin = "prettier", args = function(p) return { "--write", p } end },
    html = { bin = "prettier", args = function(p) return { "--write", p } end },
    css = { bin = "prettier", args = function(p) return { "--write", p } end },
    markdown = { bin = "prettier", args = function(p) return { "--write", p } end },
    sh = { bin = "shfmt", args = function(p) return { "-w", p } end },
    bash = { bin = "shfmt", args = function(p) return { "-w", p } end },
    python = { bin = "ruff", args = function(p) return { "format", p } end },
    terraform = { bin = "terraform", args = function(p) return { "fmt", p } end },
    c = { bin = "clang-format", args = function(p) return { "-i", p } end },
    cpp = { bin = "clang-format", args = function(p) return { "-i", p } end },
    rust = { bin = "rustfmt", args = function(p) return { p } end },
}

M.servers = SERVER_SPECS

-- Editor filetypes whose LSP languageId differs (`syntax.lua` names TSX buffers
-- `tsx`; typescript-language-server expects `typescriptreact`).
M.language_ids = {
    tsx = "typescriptreact",
    jsx = "javascriptreact",
}

-- `geul.buf.kind()` returns "virtual:<scheme>" for virtual buffers (oil://, git://, ...).
local function is_virtual(buf_id)
    local kind = geul.buf.kind(buf_id)
    return type(kind) == "string" and kind:sub(1, 7) == "virtual"
end

-- Per-setup registration state (reset on `:reload`; the executable cache is not).
local resolved_filetypes = {}
local considered_servers = {}

local function has_value(list, value)
    for _, v in ipairs(list or {}) do
        if v == value then
            return true
        end
    end
    return false
end

--- Registers the known servers for `ft` whose executables exist. Runs once per
--- filetype per setup, so startup and `:reload` never scan PATH for every server.
function M.ensure_servers_for_filetype(ft)
    if not ft or #ft == 0 or resolved_filetypes[ft] then
        return
    end
    resolved_filetypes[ft] = true
    for _, spec in ipairs(M.servers) do
        if not considered_servers[spec.name] and has_value(spec.filetypes, ft) then
            considered_servers[spec.name] = true
            local exe = find_executable(spec.bin)
            if exe then
                local cmd = { exe }
                for _, a in ipairs(spec.args or {}) do
                    table.insert(cmd, a)
                end
                geul.lsp.register({
                    name = spec.name,
                    cmd = cmd,
                    filetypes = spec.filetypes,
                    root_markers = spec.root_markers,
                    settings = spec.settings,
                })
            end
        end
    end
end

local function severity_meta(sev)
    if sev == "error" then
        return "E", "DiagnosticError", "DiagnosticUnderlineError", 80
    elseif sev == "warn" then
        return "W", "DiagnosticWarn", "DiagnosticUnderlineWarn", 60
    elseif sev == "info" then
        return "I", "DiagnosticInfo", "DiagnosticUnderlineInfo", 40
    else
        return "H", "DiagnosticHint", "DiagnosticUnderlineHint", 30
    end
end

local function truncate_utf8(str, max_chars)
    local overflow = utf8.offset(str, max_chars + 1)
    if overflow and overflow <= #str then
        return str:sub(1, utf8.offset(str, max_chars) - 1) .. "…"
    end
    return str
end

-- Last painted diagnostics per buffer, so a publish for one file does not repaint
-- every open buffer (`LspDiagnosticsChanged` is global).
local painted_signatures = {}

local function diagnostics_signature(diags)
    local parts = { tostring(#diags) }
    for _, d in ipairs(diags) do
        parts[#parts + 1] = string.format(
            "%d:%d:%d:%d:%s:%s",
            d.line or 0,
            d.col or 0,
            d.end_line or 0,
            d.end_col or 0,
            d.severity or "",
            d.message or ""
        )
    end
    return table.concat(parts, "\n")
end

--- Paints diagnostics for `buf_id`; skipped when they are unchanged since the last
--- paint unless `force` is set (e.g. after decorations were cleared).
function M.paint_diagnostics(buf_id, force)
    if not buf_id or buf_id == 0 then
        buf_id = geul.buf.current()
    end
    local diags = geul.lsp.diagnostics(buf_id) or {}
    local signature = diagnostics_signature(diags)
    if not force and painted_signatures[buf_id] == signature then
        return
    end
    painted_signatures[buf_id] = signature
    geul.extmark.clear("lsp_diagnostics", buf_id)
    if #diags == 0 then
        return
    end

    local line_count = geul.buf.line_count(buf_id)
    local last_line = math.max(0, line_count - 1)
    local line_messages = {}

    for _, d in ipairs(diags) do
        local l0 = math.max(0, math.min(d.line or 0, last_line))
        local sign_txt, sign_hl, under_hl, prio = severity_meta(d.severity)

        -- 1. Gutter sign (highest severity wins via priority)
        geul.extmark.add_sign("lsp_diagnostics", l0, sign_txt, sign_hl, prio, buf_id)

        -- 2. Undercurl span on the diagnostic range
        local from = geul.buf.utf16_col_to_byte(buf_id, l0, math.max(0, d.col or 0))
        local end_line = math.max(l0, math.min(d.end_line or l0, last_line))
        local to = geul.buf.utf16_col_to_byte(buf_id, end_line, math.max(0, d.end_col or 0))
        if to <= from then
            local base = geul.buf.line_start_byte(buf_id, l0)
            local text = geul.buf.get_lines(buf_id, l0, l0 + 1)[1] or ""
            local byte = from - base
            if byte < #text then
                to = base + (utf8.offset(text, 2, byte + 1) or #text + 1) - 1
            elseif #text > 0 then
                from, to = base + utf8.offset(text, -1) - 1, base + #text
            end
        end
        if to > from then
            geul.extmark.add_span("lsp_diagnostics", from, to, under_hl, 210, buf_id)
        end

        local prev = line_messages[l0]
        if not prev or prio > prev.priority then
            line_messages[l0] = { priority = prio, highlight = sign_hl, message = d.message }
        end
    end

    -- Paint only the first highest-priority diagnostic per line.
    for l0, diag in pairs(line_messages) do
        local first_line = (diag.message or ""):match("^([^\r\n]+)")
        if first_line then
            local text = geul.buf.get_lines(buf_id, l0, l0 + 1)[1] or ""
            local eol = geul.buf.line_start_byte(buf_id, l0) + #text
            geul.extmark.add_virtual_text(
                "lsp_diagnostics", eol, "  ● " .. truncate_utf8(first_line, 72), diag.highlight, true, buf_id
            )
        end
    end
end

function M.paint_all_diagnostics()
    for _, id in ipairs(geul.buf.list()) do
        M.paint_diagnostics(id)
    end
end

function M.refresh_inlay_hints(buf_id)
    buf_id = buf_id or geul.buf.current()
    geul.extmark.clear("lsp_inlay_hints", buf_id)
    if not M.inlay_hints_enabled then
        return
    end
    local total = geul.buf.line_count(buf_id)
    local hints = geul.lsp.inlay_hints(buf_id, 0, math.min(total, 400))
    if not hints then
        return
    end
    for _, h in ipairs(hints) do
        local l0 = math.max(0, math.min(h.line or 0, math.max(0, total - 1)))
        local byte = geul.buf.utf16_col_to_byte(buf_id, l0, math.max(0, h.col or 0))
        geul.extmark.add_virtual_text("lsp_inlay_hints", byte, h.label, "LspInlayHint", false, buf_id)
    end
end

function M.toggle_inlay_hints()
    M.inlay_hints_enabled = not M.inlay_hints_enabled
    M.refresh_inlay_hints(0)
    geul.notify("LSP inlay hints: " .. (M.inlay_hints_enabled and "on" or "off"), "info")
end

function M.attach_buffer(buf_id)
    buf_id = buf_id or geul.buf.current()
    if is_virtual(buf_id) then
        return {}
    end
    local path = geul.buf.path(buf_id)
    if not path or #path == 0 then
        return {}
    end
    local ft = geul.buf.filetype(buf_id)
    if not ft or #ft == 0 then
        return {}
    end
    -- The LSP languageId (and server filetype match) for this filetype.
    local lang_id = M.language_ids[ft] or ft
    M.ensure_servers_for_filetype(lang_id)
    local attached = geul.lsp.attach(buf_id, lang_id)
    M.paint_diagnostics(buf_id, true)
    if M.inlay_hints_enabled then
        M.refresh_inlay_hints(buf_id)
    end
    return attached
end

-- Servers answer nothing until `initialize` completes (startup never blocks the
-- editor), so say so instead of implying there is no result.
local function starting_suffix()
    local starting = geul.lsp.starting and geul.lsp.starting() or {}
    if #starting == 0 then
        return ""
    end
    return " (" .. table.concat(starting, ", ") .. " still starting)"
end

function M.hover()
    local doc = geul.lsp.hover(0)
    if not doc or #doc == 0 then
        geul.notify("LSP: no hover information" .. starting_suffix(), "info")
        return
    end
    local lines = {}
    for line in (doc .. "\n"):gmatch("([^\r\n]*)\r?\n") do
        table.insert(lines, line)
    end
    geul.ui.float({
        title = "LSP Hover",
        lines = lines,
        max_width = 76,
        max_height = 22,
    })
end

local function jump_or_pick_locations(title, locs)
    if not locs or #locs == 0 then
        geul.notify("LSP: no " .. title:lower() .. " found" .. starting_suffix(), "info")
        return
    end
    if #locs == 1 then
        local loc = locs[1]
        geul.buf.open(loc.path, { line = loc.line, col = loc.col })
        return
    end
    local items = {}
    for _, loc in ipairs(locs) do
        local short = loc.path:match("([^/\\]+)$") or loc.path
        table.insert(items, {
            label = string.format("%s:%d:%d", short, loc.line + 1, loc.col + 1),
            detail = loc.path,
            path = loc.path,
            line = loc.line,
            col = loc.col,
        })
    end
    geul.ui.picker({
        title = title,
        prompt = "LSP> ",
        items = items,
        on_select = function(item)
            if item and item.path then
                geul.buf.open(item.path, { line = item.line or 0, col = item.col or 0 })
            end
        end,
    })
end

function M.navigate(kind, title)
    local locs = geul.lsp.navigate(kind, 0)
    jump_or_pick_locations(title or kind, locs)
end

function M.document_symbols()
    local syms = geul.lsp.document_symbols(0)
    if not syms or #syms == 0 then
        geul.notify("LSP: no document symbols" .. starting_suffix(), "info")
        return
    end
    local items = {}
    for _, s in ipairs(syms) do
        table.insert(items, {
            label = string.format("[%s] %s", s.kind or "sym", s.name),
            detail = string.format("Ln %d", (s.line or 0) + 1),
            path = s.path,
            line = s.line or 0,
            col = s.col or 0,
        })
    end
    geul.ui.picker({
        title = "Document Symbols",
        prompt = "Sym> ",
        items = items,
        on_select = function(item)
            if item then
                if item.path and #item.path > 0 then
                    geul.buf.open(item.path, { line = item.line, col = item.col })
                else
                    geul.cursor.set(item.line, item.col)
                end
            end
        end,
    })
end

function M.workspace_symbols()
    geul.ui.picker({
        title = "Workspace Symbols",
        prompt = "WSym> ",
        live = true,
        items = {},
        on_query = function(query)
            local syms = geul.lsp.workspace_symbols(query or "")
            local items = {}
            for _, s in ipairs(syms or {}) do
                local short = (s.path or ""):match("([^/\\]+)$") or s.path or ""
                table.insert(items, {
                    label = string.format("[%s] %s", s.kind or "sym", s.name),
                    detail = string.format("%s:%d", short, (s.line or 0) + 1),
                    path = s.path,
                    line = s.line or 0,
                    col = s.col or 0,
                })
            end
            return items
        end,
        on_select = function(item)
            if item and item.path and #item.path > 0 then
                geul.buf.open(item.path, { line = item.line or 0, col = item.col or 0 })
            end
        end,
    })
end

function M.code_actions()
    local actions = geul.lsp.code_actions(0)
    if not actions or #actions == 0 then
        geul.notify("LSP: no code actions at cursor" .. starting_suffix(), "info")
        return
    end
    local items = {}
    for idx, act in ipairs(actions) do
        table.insert(items, {
            label = act.title,
            detail = act.kind or "action",
            value = tostring(idx),
        })
    end
    geul.ui.picker({
        title = "Code Actions",
        prompt = "Action> ",
        items = items,
        on_select = function(item)
            local idx = item and tonumber(item.value)
            if idx and actions[idx] and actions[idx].apply then
                local n = actions[idx].apply()
                geul.notify(string.format("Applied '%s' (%d edits)", actions[idx].title, n or 0), "info")
            end
        end,
    })
end

function M.document_highlight()
    local buf_id = geul.buf.current()
    geul.extmark.clear("lsp_references", buf_id)
    local ranges = geul.lsp.document_highlight(buf_id)
    if not ranges or #ranges == 0 then
        return
    end
    local total = geul.buf.line_count(buf_id)
    for _, r in ipairs(ranges) do
        local l0 = math.max(0, math.min(r.start_line or 0, math.max(0, total - 1)))
        local end_line = math.max(l0, math.min(r.end_line or l0, math.max(0, total - 1)))
        local from = geul.buf.utf16_col_to_byte(buf_id, l0, math.max(0, r.start_col or 0))
        local to = geul.buf.utf16_col_to_byte(buf_id, end_line, math.max(0, r.end_col or 0))
        if to > from then
            geul.extmark.add_span("lsp_references", from, to, "LspReferenceText", 140, buf_id)
        end
    end
end

function M.goto_diagnostic(delta)
    local buf_id = geul.buf.current()
    local diags = geul.lsp.diagnostics(buf_id)
    if not diags or #diags == 0 then
        geul.notify("No diagnostics in buffer", "info")
        return
    end
    table.sort(diags, function(a, b)
        if a.line ~= b.line then
            return a.line < b.line
        end
        return a.col < b.col
    end)
    local cur = geul.cursor.get()
    local cur_line, cur_col = cur.line, cur.col
    local chosen = nil
    if delta > 0 then
        for _, d in ipairs(diags) do
            if d.line > cur_line or (d.line == cur_line and d.col > cur_col) then
                chosen = d
                break
            end
        end
        chosen = chosen or diags[1]
    else
        for i = #diags, 1, -1 do
            local d = diags[i]
            if d.line < cur_line or (d.line == cur_line and d.col < cur_col) then
                chosen = d
                break
            end
        end
        chosen = chosen or diags[#diags]
    end
    if chosen then
        geul.cursor.set(chosen.line, chosen.col)
        geul.notify(string.format("[%s] %s", chosen.severity:upper(), chosen.message), "info")
    end
end

function M.line_diagnostics_float()
    local buf_id = geul.buf.current()
    local diags = geul.lsp.diagnostics(buf_id)
    local cur_line = geul.cursor.get().line
    local lines = {}
    for _, d in ipairs(diags or {}) do
        if d.line == cur_line then
            local src = d.source and (" (" .. d.source .. ")") or ""
            table.insert(lines, string.format("[%s]%s %s", d.severity:upper(), src, d.message))
        end
    end
    if #lines == 0 then
        geul.notify("No diagnostics on current line", "info")
        return
    end
    geul.ui.float({
        title = string.format("Diagnostics (Ln %d)", cur_line + 1),
        lines = lines,
        max_width = 76,
        max_height = 16,
    })
end

function M.diagnostics_picker(workspace_wide)
    local items = {}
    if workspace_wide then
        local all = geul.lsp.all_diagnostics()
        for _, d in ipairs(all or {}) do
            local short = (d.path or ""):match("([^/\\]+)$") or d.path or ""
            table.insert(items, {
                label = string.format("[%s] %s:%d  %s", d.severity:upper(), short, (d.line or 0) + 1, d.message),
                detail = d.source or "",
                path = d.path,
                line = d.line or 0,
                col = d.col or 0,
            })
        end
    else
        local buf_id = geul.buf.current()
        local path = geul.buf.path(buf_id) or ""
        for _, d in ipairs(geul.lsp.diagnostics(buf_id) or {}) do
            table.insert(items, {
                label = string.format("[%s] Ln %d: %s", d.severity:upper(), (d.line or 0) + 1, d.message),
                detail = d.source or "",
                path = path,
                line = d.line or 0,
                col = d.col or 0,
            })
        end
    end
    if #items == 0 then
        geul.notify("No diagnostics", "info")
        return
    end
    geul.ui.picker({
        title = workspace_wide and "Workspace Diagnostics" or "Buffer Diagnostics",
        prompt = "Diag> ",
        items = items,
        on_select = function(item)
            if item then
                if item.path and #item.path > 0 then
                    geul.buf.open(item.path, { line = item.line, col = item.col })
                else
                    geul.cursor.set(item.line, item.col)
                end
            end
        end,
    })
end

local function collect_buffer_words(buf_id, line, exclude_prefix)
    local lines = geul.buf.get_lines(buf_id, math.max(0, line - 500), line + 501)
    local seen = {}
    local words = {}
    for _, text in ipairs(lines) do
        for word in text:gmatch("[%a_][%w_][%w_]+") do
            if word ~= exclude_prefix and not seen[word] then
                seen[word] = true
                table.insert(words, {
                    label = word,
                    kind = "text",
                    detail = "buffer",
                    insert_text = word,
                    is_snippet = false,
                })
                if #words >= 150 then
                    return words
                end
            end
        end
    end
    return words
end

function M.trigger_completion(buf_id)
    buf_id = buf_id or geul.buf.current()
    local cur = geul.cursor.get(buf_id)
    local line, col = cur.line, cur.col
    local lines = geul.buf.get_lines(buf_id, line, line + 1)
    local line_txt = (lines and lines[1]) or ""
    local base = geul.buf.line_start_byte(buf_id, line)
    local local_byte = math.max(0, cur.byte - base)
    local before = line_txt:sub(1, local_byte)
    local prefix = before:match("([%w_]+)$") or ""
    local replace_start_byte = cur.byte - #prefix

    local items = {}
    local seen = {}
    local lsp_items = geul.lsp.complete(buf_id) or {}
    for _, it in ipairs(lsp_items) do
        local stem = it.filter_text or (it.label and it.label:match("^([%w_]+)")) or it.label
        if it.label and not seen[it.label] then
            seen[it.label] = true
            if stem then
                seen[stem] = true
            end
            table.insert(items, it)
        end
    end
    for _, w in ipairs(collect_buffer_words(buf_id, line, prefix)) do
        if not seen[w.label] then
            seen[w.label] = true
            table.insert(items, w)
        end
    end

    if #items == 0 then
        geul.ui.close_completion()
        return 0
    end

    return geul.ui.completion({
        prefix = prefix,
        replace_start_byte = replace_start_byte,
        anchor_line = line,
        anchor_col = col,
        items = items,
    })
end

function M.format(buf_id)
    buf_id = buf_id or geul.buf.current()
    if is_virtual(buf_id) then
        return false
    end
    local path = geul.buf.path(buf_id)
    local ft = geul.buf.filetype(buf_id)
    if not path or #path == 0 or not ft or #ft == 0 then
        return false
    end
    local spec = FORMATTERS[ft]
    if not spec then
        return false
    end
    local exe = find_executable(spec.bin)
    if not exe then
        return false
    end

    -- Ensure latest buffer text is on disk if called manually via `:Format`.
    if geul.buf.is_modified(buf_id) then
        local txt = geul.buf.text(buf_id)
        if txt then
            geul.fs.write(path, txt)
        end
    end

    local res, err = geul.proc.run(exe, spec.args(path))
    if not res or err or res.status ~= 0 then
        local msg = err or (res and res.stderr) or "formatter failed"
        geul.notify("Format (" .. spec.bin .. "): " .. msg, "warn")
        return false
    end

    local formatted, read_err = geul.fs.read(path)
    if not formatted or read_err then
        return false
    end
    local current = geul.buf.text(buf_id) or ""
    if formatted ~= current then
        local cur = geul.cursor.get(buf_id)
        local cur_l, cur_c = cur.line, cur.col
        geul.buf.set_text(buf_id, formatted)
        geul.buf.mark_saved(buf_id)
        local max_l = math.max(0, geul.buf.line_count(buf_id) - 1)
        geul.cursor.set(math.min(cur_l, max_l), cur_c, buf_id)
    else
        geul.buf.mark_saved(buf_id)
    end
    return true
end

function M.save_no_format()
    local buf = geul.buf.current()
    local path = geul.buf.path(buf)
    M.skip_next_format = false
    if path and path ~= "" and not is_virtual(buf) then
        M.skip_next_format = { buf = buf, rev = geul.buf.revision(buf) }
    end
    geul.vim.feedkeys(":w<CR>")
end

--- `:LspRestart`: rediscover executables (e.g. after installing a server) and
--- restart every server, re-attaching open buffers.
function M.restart()
    M.clear_executable_cache()
    resolved_filetypes = {}
    considered_servers = {}
    geul.lsp.stop_all()
    local attached = {}
    for _, id in ipairs(geul.buf.list()) do
        for _, name in ipairs(M.attach_buffer(id)) do
            attached[name] = true
        end
    end
    local names = {}
    for name in pairs(attached) do
        names[#names + 1] = name
    end
    table.sort(names)
    geul.notify("LSP restarted: " .. (#names > 0 and table.concat(names, ", ") or "no servers"), "info")
end

function M.setup()
    geul.off("geul.lsp")
    resolved_filetypes = {}
    considered_servers = {}
    painted_signatures = {}

    -- Auto-attach LSP servers on filetype detection & file open.
    geul.on("FileType", function(ev)
        if ev and ev.buffer then
            M.attach_buffer(ev.buffer)
        end
    end, { group = "geul.lsp" })

    geul.on("BufRead", function(ev)
        if ev and ev.buffer then
            M.attach_buffer(ev.buffer)
        end
    end, { group = "geul.lsp" })

    geul.on("LspDiagnosticsChanged", function()
        M.paint_all_diagnostics()
    end, { group = "geul.lsp" })

    local skip_write
    geul.on("BufWritePre", function(ev)
        local skip = M.skip_next_format
        M.skip_next_format = false
        skip_write = nil
        if type(skip) == "table" and ev and ev.buffer == skip.buf and geul.buf.revision(skip.buf) == skip.rev then
            skip_write = skip.buf
        end
    end, { group = "geul.lsp" })

    geul.on("BufWritePost", function(ev)
        if not (ev and ev.buffer) then
            return
        end
        local skip = ev.buffer == skip_write
        skip_write = nil
        if M.format_on_save and not skip then
            M.format(ev.buffer)
        end
    end, { group = "geul.lsp" })

    geul.on("BufDelete", function(ev)
        if ev and ev.buffer then
            painted_signatures[ev.buffer] = nil
        end
    end, { group = "geul.lsp" })

    -- Ex commands
    geul.cmd.ex("LspAttach", function()
        local attached = M.attach_buffer(0)
        if #attached == 0 then
            geul.notify("LSP: no matching server available", "info")
        else
            geul.notify("LSP attached: " .. table.concat(attached, ", "), "info")
        end
    end, { desc = "Attach configured LSP servers to current buffer" })

    geul.cmd.ex("LspRestart", function()
        M.restart()
    end, { desc = "Rediscover LSP server executables and restart servers" })

    geul.cmd.ex("LspRename", function(new_name)
        if not new_name or #new_name == 0 then
            geul.notify("Usage: :LspRename <new_name>", "warn")
            return
        end
        local res = geul.lsp.rename(new_name, 0)
        geul.notify(
            string.format("LSP rename -> '%s' (%d file(s), %d edit(s))", new_name, res.files or 0, res.edits or 0),
            "info"
        )
    end, { desc = "LSP rename symbol under cursor" })

    geul.cmd.ex("LspCodeAction", function()
        M.code_actions()
    end, { desc = "LSP code actions at cursor" })

    geul.cmd.ex("Format", function()
        if M.format(0) then
            geul.notify("Formatted buffer", "info")
        else
            geul.notify("No formatter available for buffer filetype", "info")
        end
    end, { desc = "Format current buffer via external formatter" })

    geul.cmd.ex("FormatToggle", function()
        M.format_on_save = not M.format_on_save
        geul.notify("Format on save: " .. (M.format_on_save and "on" or "off"), "info")
    end, { desc = "Toggle format-on-save" })

    -- Prefix-free LSP, diagnostics, completion & formatting keymaps
    geul.keymap.set("n", "K", function() M.hover() end, { desc = "LSP hover" })
    geul.keymap.set("n", "gd", function() M.navigate("definition", "Definition") end, { desc = "LSP go to definition" })
    geul.keymap.set("n", "gr", function() M.navigate("references", "References") end, { desc = "LSP find references" })
    geul.keymap.set("n", "gI", function() M.navigate("implementation", "Implementation") end, { desc = "LSP go to implementation" })
    geul.keymap.set("n", "gt", function() M.navigate("type_definition", "Type Definition") end, { desc = "LSP type definition" })
    geul.keymap.set("n", "ga", function() M.code_actions() end, { desc = "LSP code actions" })
    geul.keymap.set("n", "[d", function() M.goto_diagnostic(-1) end, { desc = "Previous diagnostic" })
    geul.keymap.set("n", "]d", function() M.goto_diagnostic(1) end, { desc = "Next diagnostic" })
    geul.keymap.set("n", "<leader>dd", function() M.line_diagnostics_float() end, { desc = "Line diagnostics float" })
    geul.keymap.set("n", "<leader>ds", function() M.document_symbols() end, { desc = "LSP document symbols" })
    -- `<leader>ss` lists every picker (picker.lua); workspace symbols sit next to it.
    geul.keymap.set("n", "<leader>sS", function() M.workspace_symbols() end, { desc = "LSP workspace symbols" })
    geul.keymap.set("n", "<leader>sd", function() M.diagnostics_picker(true) end, { desc = "Workspace diagnostics" })
    geul.keymap.set("n", "<leader>q", function() M.diagnostics_picker(false) end, { desc = "Buffer diagnostics list" })
    geul.keymap.set("n", "<leader>rn", function() geul.vim.feedkeys(":LspRename ") end, { desc = "LSP rename symbol" })
    geul.keymap.set("n", "<leader>la", function() M.code_actions() end, { desc = "LSP code actions" })
    geul.keymap.set("n", "<leader>lh", function() M.document_highlight() end, { desc = "LSP highlight references" })
    geul.keymap.set("n", "<leader>Th", function() M.toggle_inlay_hints() end, { desc = "Toggle LSP inlay hints" })
    geul.keymap.set("n", "<leader>f", function() M.format(0) end, { desc = "Format buffer" })
    geul.keymap.set("n", "<leader>sn", function() M.save_no_format() end, { desc = "Save without formatting" })
    geul.keymap.set("i", "<C-Space>", function() M.trigger_completion(0) end, { desc = "Trigger completion" })

    -- Attach to any file buffers already open before init.lua finished.
    for _, id in ipairs(geul.buf.list()) do
        M.attach_buffer(id)
    end
end

return M
