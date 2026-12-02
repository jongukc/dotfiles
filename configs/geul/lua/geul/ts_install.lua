-- Pure-Lua Tree-sitter grammar installer behind `:TSInstall` / `:TSUpdate` /
-- `:TSUninstall` (nvim-treesitter parity).
--
-- Everything runs on the LOCAL host through `geul.host.*` (never `geul.proc`,
-- which targets the workspace backend and may be a remote SSH machine): parser
-- libraries are always loaded into this process. Steps run as background jobs,
-- so the UI never blocks:
--   1. fetch nvim-treesitter's queries at the pinned commit (once, cached),
--   2. fetch the grammar source at its pinned revision (`curl` + `tar`, which
--      ship with Windows 10+, or `git`),
--   3. `tree-sitter generate` when the repo ships no `src/parser.c`,
--   4. compile `src/parser.c` (+ scanner) with the first working tool:
--      `tree-sitter build`, `cl.exe` (PATH or located via vswhere + vcvars64),
--      `cc`/`gcc`/`clang`, or `zig cc`,
--   5. install `<data_dir>/parsers/<lang>.<dll|so|dylib>` and
--      `<data_dir>/queries/<lang>/` (+ inherited query languages), license
--      notices, and a `<lang>.revision` stamp,
--   6. emit `TSInstalled { lang }` so `geul.syntax` re-attaches open buffers.

local path = require("geul.path")

local M = {}

local registry = require("geul.ts_parsers")
local custom = {}

-- Tree-sitter ABI generated for grammars that need `tree-sitter generate`
-- (the editor's tree-sitter runtime accepts ABI 13..=15).
local GENERATE_ABI = { "15", "14" }

-- Host jobs outlive :reload. Keep their batch and the waiting requests shared
-- with any new instance of this module.
geul._ts_install = geul._ts_install or { requests = {}, log_lines = {}, old_seq = 0 }
local state = geul._ts_install
M.log_lines = state.log_lines

local tool_cache = nil
local vcvars_cache = nil
local msvc_env_cache = nil

----------------------------------------------------------------------------
-- Registry
----------------------------------------------------------------------------

--- Adds or overrides grammar sources: `{ lang = { url = ..., revision = ...,
--- location = "subdir", generate = bool, requires = { ... } } }`. `url` may also
--- be a local directory containing a grammar (e.g. a private grammar checkout).
function M.add_parsers(tbl)
    for k, v in pairs(tbl or {}) do
        custom[k] = v
    end
end

function M.spec(lang)
    return custom[lang] or registry.langs[lang]
end

function M.known(lang)
    local s = M.spec(lang)
    return s ~= nil and not s.queries_only
end

function M.available()
    local out = {}
    for k, v in pairs(registry.langs) do
        if not v.queries_only then
            out[#out + 1] = k
        end
    end
    for k, v in pairs(custom) do
        if not registry.langs[k] and not v.queries_only then
            out[#out + 1] = k
        end
    end
    table.sort(out)
    return out
end

----------------------------------------------------------------------------
-- Paths, logging, helpers
----------------------------------------------------------------------------

local function lib_ext()
    local os_name = geul.platform().os
    if os_name == "windows" then
        return "dll"
    elseif os_name == "macos" then
        return "dylib"
    end
    return "so"
end

function M.parser_dir()
    local d = geul.data_dir()
    return d and path.join(d, "parsers") or nil
end

function M.query_dir()
    local d = geul.data_dir()
    return d and path.join(d, "queries") or nil
end

--- Download/build cache; override with `M.cache_dir_override` (packaging does).
function M.cache_dir()
    if M.cache_dir_override then
        return path.normalize(M.cache_dir_override)
    end
    local c = geul.cache_dir() or path.join(geul.data_dir() or ".", "cache")
    return path.join(c, "ts")
end

local function log(msg)
    M.log_lines[#M.log_lines + 1] = msg
    if #M.log_lines > 4000 then
        table.remove(M.log_lines, 1)
    end
end

local function notify(msg, level)
    if state.batch and state.batch.quiet then
        return
    end
    geul.notify(msg, level)
end

local function tail_lines(text, n)
    local lines = {}
    for l in (text or ""):gmatch("[^\r\n]+") do
        lines[#lines + 1] = l
    end
    local out = {}
    for i = math.max(1, #lines - n + 1), #lines do
        out[#out + 1] = lines[i]
    end
    return out
end

--- Runs `program args...` on the local host in the background, then `cb(ok, res)`.
local function run(program, args, cwd, cb, env)
    local shown = {}
    for i, a in ipairs(args) do
        shown[i] = a:find("%s") and ('"' .. a .. '"') or a
    end
    log("$ " .. program .. " " .. table.concat(shown, " ") .. (cwd and ("    [in " .. cwd .. "]") or ""))
    local id, err = geul.host.spawn(path.native(program), args, {
        cwd = cwd and path.native(cwd) or nil,
        env = env,
        on_exit = function(res)
            if res.status ~= 0 then
                log("  -> exit " .. tostring(res.status))
                for _, l in ipairs(tail_lines(res.stdout, 40)) do
                    log("  | " .. l)
                end
                for _, l in ipairs(tail_lines(res.stderr, 40)) do
                    log("  ! " .. l)
                end
            end
            cb(res.status == 0, res)
        end,
    })
    if not id then
        log("  -> failed to start: " .. tostring(err))
        cb(false, { status = -1, stdout = "", stderr = tostring(err) })
    end
end

local function first_line(s)
    return (s or ""):match("^%s*([^\r\n]-)%s*[\r\n]") or (s or ""):match("^%s*(.-)%s*$")
end

local function host_which(name)
    local p = geul.host.which(name)
    return p and path.normalize(p) or nil
end

----------------------------------------------------------------------------
-- Tool detection
----------------------------------------------------------------------------

local function detect_tools()
    if tool_cache then
        return tool_cache
    end
    local win = path.is_windows()
    local t = { compilers = {} }
    t.git = host_which("git")
    t.curl = host_which("curl")
    if win then
        -- Prefer Windows' bsdtar: Git's GNU tar treats `C:` as a remote host.
        local sysroot = geul.host.getenv("SystemRoot") or "C:/Windows"
        local systar = path.join(sysroot, "System32/tar.exe")
        t.tar = geul.host.is_file(systar) and systar or host_which("tar")
        local syscurl = path.join(sysroot, "System32/curl.exe")
        t.curl = t.curl or (geul.host.is_file(syscurl) and syscurl or nil)
    else
        t.tar = host_which("tar")
    end
    t.node = host_which("node")
    t.tree_sitter = host_which("tree-sitter")

    local function add(kind, label, program)
        if program then
            t.compilers[#t.compilers + 1] = { kind = kind, label = label, program = program }
        end
    end
    if win then
        -- Direct MSVC first: `tree-sitter build` compiles with `/O2`, which takes
        -- minutes on large grammars, while we use `/Os` (see `msvc_args`).
        add("msvc", "cl.exe (PATH)", host_which("cl"))
        local pf86 = geul.host.getenv("ProgramFiles(x86)") or geul.host.getenv("ProgramFiles")
        if pf86 then
            local vswhere = path.join(pf86, "Microsoft Visual Studio/Installer/vswhere.exe")
            if geul.host.is_file(vswhere) then
                add("vcvars", "MSVC via vswhere + vcvars", vswhere)
            end
        end
        add("tree-sitter", "tree-sitter build", t.tree_sitter)
        add("cc", "gcc", host_which("gcc"))
        add("zig", "zig cc", host_which("zig"))
        add("cc", "clang", host_which("clang"))
    else
        add("tree-sitter", "tree-sitter build", t.tree_sitter)
        local env_cc = geul.host.getenv("CC")
        if env_cc and env_cc ~= "" then
            add("cc", "$CC (" .. env_cc .. ")", host_which(env_cc))
        end
        add("cc", "cc", host_which("cc"))
        add("cc", "gcc", host_which("gcc"))
        add("cc", "clang", host_which("clang"))
        add("zig", "zig cc", host_which("zig"))
    end
    tool_cache = t
    return t
end

--- Human-readable tool status for `:TSInfo`.
function M.describe_tools()
    tool_cache = nil
    local t = detect_tools()
    local out = {}
    if #t.compilers == 0 then
        out[#out + 1] = "✗ no C compiler found: install the tree-sitter CLI plus a compiler"
        if path.is_windows() then
            out[#out + 1] = "  (Visual Studio Build Tools with C++, or `winget install zig.zig`)"
        else
            out[#out + 1] = "  (cc/gcc/clang from your package manager, or zig)"
        end
    end
    for i, c in ipairs(t.compilers) do
        out[#out + 1] = string.format("%d. %-26s %s", i, c.label, c.program)
    end
    local fetch = {}
    if t.curl and t.tar then
        fetch[#fetch + 1] = "curl+tar"
    end
    if t.git then
        fetch[#fetch + 1] = "git"
    end
    out[#out + 1] = "download: " .. (#fetch > 0 and table.concat(fetch, ", ") or "✗ none (need curl+tar or git)")
    out[#out + 1] = "generate: " .. (t.tree_sitter and ("tree-sitter" .. (t.node and " + node" or " (native JS runtime)")) or "✗ tree-sitter CLI not found (only needed for a few grammars, e.g. latex)")
    return out
end

----------------------------------------------------------------------------
-- Fetching sources
----------------------------------------------------------------------------

local function repo_key(url, rev)
    local name = path.basename((url or "grammar"):gsub("%.git$", ""))
    return name .. "-" .. (rev or "HEAD"):gsub("[^%w%.%-_]", "_"):sub(1, 12)
end

local function has_entries(dir)
    local rows = geul.host.readdir(dir)
    return rows ~= nil and #rows > 0
end

--- Fetches `url` at `rev` into the cache and calls `cb(ok, dir_or_err)`.
local function fetch_repo(url, rev, cb)
    local dest = path.join(M.cache_dir(), "src", repo_key(url, rev))
    -- A local grammar checkout: copy it afresh so builds see working-tree
    -- changes and never write into the user's tree.
    if url and geul.host.is_dir(url) then
        local removed, remove_err = geul.host.remove(dest)
        if not removed then
            return cb(false, remove_err)
        end
        local ok, err = geul.host.copy(url, dest)
        return cb(ok, ok and dest or err)
    end
    if geul.host.is_dir(dest) and has_entries(dest) then
        log("using cached source " .. dest)
        return cb(true, dest)
    end
    local t = detect_tools()
    local tmp = dest .. ".tmp"

    local function via_git()
        if not t.git then
            return cb(false, "cannot download " .. url .. ": need curl+tar or git")
        end
        geul.host.remove(tmp)
        geul.host.mkdir(tmp)
        local function finish(ok)
            if not ok then
                return cb(false, "git could not fetch " .. url .. " @ " .. tostring(rev))
            end
            geul.host.remove(path.join(tmp, ".git"))
            geul.host.remove(dest)
            local moved = geul.host.rename(tmp, dest)
            cb(true, moved and dest or tmp)
        end
        run(t.git, { "init", "-q" }, tmp, function(ok)
            if not ok then
                return finish(false)
            end
            run(t.git, { "fetch", "-q", "--depth", "1", url, rev or "HEAD" }, tmp, function(ok2)
                if ok2 then
                    return run(t.git, { "checkout", "-q", "FETCH_HEAD" }, tmp, finish)
                end
                -- Servers that refuse fetching a bare commit: fetch everything.
                run(t.git, { "fetch", "-q", url }, tmp, function(ok3)
                    if not ok3 then
                        return finish(false)
                    end
                    run(t.git, { "checkout", "-q", rev or "FETCH_HEAD" }, tmp, finish)
                end)
            end)
        end)
    end

    local owner, repo = (url or ""):match("^https?://github%.com/([^/]+)/([^/]+)$")
    if repo then
        repo = repo:gsub("%.git$", "")
    end
    if M.prefer_git or not (owner and t.curl and t.tar) then
        return via_git()
    end
    geul.host.remove(tmp)
    geul.host.mkdir(tmp)
    local archive = "https://github.com/" .. owner .. "/" .. repo .. "/archive/" .. (rev or "HEAD") .. ".tar.gz"
    run(t.curl, { "-fsSL", "--retry", "2", "-o", "src.tar.gz", archive }, tmp, function(ok)
        if not ok then
            log("curl failed; falling back to git")
            return via_git()
        end
        run(t.tar, { "-xzf", "src.tar.gz" }, tmp, function()
            -- bsdtar may exit non-zero on symlinks it cannot create on Windows;
            -- judge success by the extracted tree instead.
            local top = nil
            for _, e in ipairs(geul.host.readdir(tmp) or {}) do
                if e.is_dir then
                    top = e.name
                end
            end
            if not top then
                log("archive extraction failed; falling back to git")
                return via_git()
            end
            geul.host.remove(dest)
            local extracted = path.join(tmp, top)
            local moved, err = geul.host.rename(extracted, dest)
            if not moved then
                -- Windows: an antivirus scan can briefly hold freshly extracted files
                -- open, which blocks renaming the directory; build from it in place.
                log("  could not move " .. extracted .. " (" .. tostring(err) .. "); using it in place")
                return cb(true, extracted)
            end
            geul.host.remove(tmp)
            cb(true, dest)
        end)
    end)
end

local function nts_queries_dir(root)
    for _, rel in ipairs({ "runtime/queries", "queries" }) do
        local q = path.join(root, rel)
        if geul.host.is_dir(q) then
            return q
        end
    end
    return nil
end

--- Fetches nvim-treesitter (queries + license) once per revision.
local function ensure_query_repo(cb)
    local nts = registry.nvim_treesitter
    if not nts or M.skip_nvim_queries then
        return cb(nil)
    end
    local batch = state.batch
    if batch.nts_root ~= nil then
        return cb(batch.nts_root or nil)
    end
    fetch_repo(nts.url, nts.revision, function(ok, dir)
        local root = ok and dir or false
        if not ok then
            log("could not fetch nvim-treesitter queries (" .. tostring(dir) .. "); using grammar repo queries")
        end
        batch.nts_root = root
        cb(root or nil)
    end)
end

----------------------------------------------------------------------------
-- Building
----------------------------------------------------------------------------

local function source_files(gdir)
    local files = { "src/parser.c" }
    for _, name in ipairs({ "scanner.c", "scanner.cc", "scanner.cpp" }) do
        if geul.host.is_file(path.join(gdir, "src", name)) then
            files[#files + 1] = "src/" .. name
            break
        end
    end
    return files
end

local function maybe_generate(spec, gdir, cb)
    if geul.host.is_file(path.join(gdir, "src/parser.c")) then
        return cb(true)
    end
    local t = detect_tools()
    if not t.tree_sitter then
        return cb(false, "this grammar must be generated: install the tree-sitter CLI (`cargo install tree-sitter-cli`, `npm i -g tree-sitter-cli`, or a GitHub release binary)")
    end
    local function attempt(i)
        local abi = GENERATE_ABI[i]
        if not abi then
            return cb(false, "tree-sitter generate failed (see :TSLog)")
        end
        local args = { "generate", "--abi", abi }
        if spec.generate_from_json then
            args[#args + 1] = "src/grammar.json"
        elseif not t.node then
            args[#args + 1] = "--js-runtime"
            args[#args + 1] = "native"
        end
        run(t.tree_sitter, args, gdir, function(ok)
            if ok and geul.host.is_file(path.join(gdir, "src/parser.c")) then
                return cb(true)
            end
            attempt(i + 1)
        end)
    end
    attempt(1)
end

local function find_vcvars(vswhere, cb)
    if vcvars_cache ~= nil then
        return cb(vcvars_cache or nil)
    end
    run(vswhere, {
        "-latest", "-products", "*",
        "-requires", "Microsoft.VisualStudio.Component.VC.Tools.x86.x64",
        "-property", "installationPath",
    }, nil, function(ok, res)
        local install = ok and first_line(res.stdout) or ""
        local arch = geul.platform().arch
        local bat = (arch == "aarch64") and "vcvarsarm64.bat" or "vcvars64.bat"
        local vcvars = install ~= "" and path.join(install, "VC/Auxiliary/Build", bat) or nil
        if vcvars and not geul.host.is_file(vcvars) then
            vcvars = nil
        end
        vcvars_cache = vcvars or false
        cb(vcvars)
    end)
end

--- Runs `vcvars64.bat` once per session and captures the variables `cl.exe`
--- needs (`PATH`, `INCLUDE`, `LIB`, `LIBPATH`), so each grammar compiles with a
--- direct `cl.exe` call instead of re-running the slow vcvars script.
local function msvc_env(vswhere, cb)
    if msvc_env_cache ~= nil then
        return cb(msvc_env_cache or nil)
    end
    find_vcvars(vswhere, function(vcvars)
        if not vcvars then
            msvc_env_cache = false
            return cb(nil)
        end
        local dir = path.join(M.cache_dir(), "msvc")
        geul.host.mkdir(dir)
        local bat = path.join(dir, "geul-vcvars-env.bat")
        geul.host.write(bat, table.concat({
            "@echo off",
            'call "' .. path.native(vcvars) .. '" >nul',
            "if errorlevel 1 exit /b 1",
            "set",
            "",
        }, "\r\n"))
        run(bat, {}, dir, function(ok, res)
            local env = {}
            for line in ((ok and res.stdout) or ""):gmatch("[^\r\n]+") do
                local k, v = line:match("^([^=]+)=(.*)$")
                if k then
                    local up = k:upper()
                    if up == "PATH" or up == "INCLUDE" or up == "LIB" or up == "LIBPATH" then
                        env[up] = v
                    end
                end
            end
            local cl = nil
            for d in (env.PATH or ""):gmatch("[^;]+") do
                local cand = path.join(d, "cl.exe")
                if geul.host.is_file(cand) then
                    cl = cand
                    break
                end
            end
            if not (cl and env.INCLUDE and env.LIB) then
                msvc_env_cache = false
                return cb(nil)
            end
            log("  MSVC environment from " .. vcvars .. " (cl.exe: " .. cl .. ")")
            msvc_env_cache = { env = env, cl = cl }
            cb(msvc_env_cache)
        end)
    end)
end

local function msvc_args(lang, files, out, cxx)
    -- `/Os` like nvim-treesitter: `/O1`/`/O2` take minutes on large parse tables
    -- (gitcommit: 223-299 s vs 10 s) for no practical parsing speedup.
    local args = { "/nologo", "/LD", "/Os", "/utf-8", "/I", "src" }
    if cxx then
        args[#args + 1] = "/EHsc"
    end
    for _, f in ipairs(files) do
        args[#args + 1] = path.native(f)
    end
    args[#args + 1] = "/Fe" .. out
    args[#args + 1] = "/link"
    -- Older generated parsers lack `__declspec(dllexport)`; export explicitly.
    args[#args + 1] = "/EXPORT:tree_sitter_" .. lang:gsub("-", "_")
    return args
end

local function compile_with(c, lang, gdir, out, cb)
    local files = source_files(gdir)
    local cxx = files[2] ~= nil and files[2]:match("%.c$") == nil
    local win = path.is_windows()
    if c.kind == "tree-sitter" then
        return run(c.program, { "build", "-o", out, "." }, gdir, cb)
    elseif c.kind == "msvc" then
        return run(c.program, msvc_args(lang, files, out, cxx), gdir, cb)
    elseif c.kind == "vcvars" then
        return msvc_env(c.program, function(m)
            if not m then
                log("  vswhere found no usable Visual C++ build tools")
                return cb(false)
            end
            run(m.cl, msvc_args(lang, files, out, cxx), gdir, cb, m.env)
        end)
    end
    local args = {}
    local program = c.program
    if c.kind == "zig" then
        args[#args + 1] = cxx and "c++" or "cc"
    end
    for _, a in ipairs({ "-shared", "-O2", "-I", "src" }) do
        args[#args + 1] = a
    end
    if not win then
        args[#args + 1] = "-fPIC"
    end
    for _, f in ipairs(files) do
        args[#args + 1] = f
    end
    args[#args + 1] = "-o"
    args[#args + 1] = out
    if cxx and c.kind ~= "zig" then
        args[#args + 1] = (geul.platform().os == "macos") and "-lc++" or "-lstdc++"
    end
    run(program, args, gdir, cb)
end

--- Compiles with the first tool that succeeds; `cb(ok, out_path_or_err)`.
local function compile(lang, gdir, cb)
    local t = detect_tools()
    if #t.compilers == 0 then
        return cb(false, "no C compiler found (see :TSInfo)")
    end
    local out = "geul-out." .. lib_ext()
    local out_path = path.join(gdir, out)
    local function attempt(i)
        local c = t.compilers[i]
        if not c then
            return cb(false, "every compiler failed (see :TSLog)")
        end
        geul.host.remove(out_path)
        notify(string.format("TSInstall %s: compiling (%s)…", lang, c.label))
        compile_with(c, lang, gdir, out, function(ok)
            if ok and geul.host.is_file(out_path) then
                log("  built with " .. c.label)
                return cb(true, out_path)
            end
            attempt(i + 1)
        end)
    end
    attempt(1)
end

----------------------------------------------------------------------------
-- Installing
----------------------------------------------------------------------------

local function old_filename(file)
    local prefix = file .. ".old-" .. tostring(os.time()) .. "-"
    local aside
    repeat
        state.old_seq = state.old_seq + 1
        aside = prefix .. tostring(state.old_seq)
    until not geul.host.exists(aside)
    return aside
end

--- Replaces `dest` with `src`. A loaded DLL cannot be deleted on Windows but can
--- be renamed, so an in-use file is moved aside (`cleanup_stale` deletes it later).
local function replace_file(src, dest)
    if geul.host.exists(dest) then
        local removed = geul.host.remove(dest)
        if not removed then
            local ok, err = geul.host.rename(dest, old_filename(dest))
            if not ok then
                return false, err
            end
        end
    end
    local ok, err = geul.host.rename(src, dest)
    if not ok then
        ok, err = geul.host.copy(src, dest)
        if ok then
            geul.host.remove(src)
        end
    end
    return ok, err
end

local function scm_inherits(file)
    local deps = {}
    local text = geul.host.read(file) or ""
    for line in text:gmatch("[^\r\n]+") do
        if not line:match("^%s*;") then
            break
        end
        local list = line:match("^%s*;+%s*inherits%s*:?%s*(.+)$")
        if list then
            for dep in list:gmatch("[^,%s()]+") do
                deps[#deps + 1] = dep
            end
        end
    end
    return deps
end

local function install_queries(lang, gdir, repo_root, nts_root, qdir)
    local nts_q = nts_root and nts_queries_dir(nts_root)
    local done = {}
    local count = 0
    local function copy_lang(l)
        if done[l] then
            return true
        end
        done[l] = true
        local src = nts_q and path.join(nts_q, l)
        if not (src and geul.host.is_dir(src)) then
            return false
        end
        local dst = path.join(qdir, l)
        geul.host.remove(dst)
        local ok = geul.host.copy(src, dst)
        count = count + 1
        for _, e in ipairs(geul.host.readdir(src) or {}) do
            if e.name:match("%.scm$") then
                for _, dep in ipairs(scm_inherits(path.join(src, e.name))) do
                    copy_lang(dep)
                end
            end
        end
        return ok
    end
    if copy_lang(lang) then
        if nts_root then
            local lic = path.join(nts_root, "LICENSE")
            if geul.host.is_file(lic) then
                geul.host.copy(lic, path.join(qdir, "LICENSE.nvim-treesitter.txt"))
            end
        end
        return "nvim-treesitter", count
    end
    -- Fall back to the grammar repository's own queries.
    if not gdir then
        return nil, 0
    end
    for _, d in ipairs({ path.join(gdir, "queries"), path.join(repo_root or gdir, "queries") }) do
        if geul.host.is_dir(d) then
            local dst = path.join(qdir, lang)
            geul.host.remove(dst)
            geul.host.mkdir(dst)
            for _, e in ipairs(geul.host.readdir(d) or {}) do
                if e.name:match("%.scm$") then
                    geul.host.copy(path.join(d, e.name), path.join(dst, e.name))
                end
            end
            return "grammar repo", 1
        end
    end
    return nil, 0
end

local function install_license(lang, repo_root, pdir)
    for _, e in ipairs(geul.host.readdir(repo_root) or {}) do
        local upper = e.name:upper()
        if not e.is_dir and (upper:match("^LICEN[CS]E") or upper:match("^COPYING")) then
            geul.host.copy(path.join(repo_root, e.name), path.join(pdir, "licenses", lang .. ".txt"))
            return true
        end
    end
    return false
end

--- Rewrites `<parser_dir>/NOTICE.txt` from the `<lang>.revision` stamps.
function M.write_notice(pdir)
    pdir = pdir or M.parser_dir()
    local rows = {}
    for _, e in ipairs(geul.host.readdir(pdir) or {}) do
        local lang = e.name:match("^(.+)%.revision$")
        if lang then
            local stamp = first_line(geul.host.read(path.join(pdir, e.name)) or "")
            rows[#rows + 1] = string.format("%-18s %s", lang, stamp)
        end
    end
    table.sort(rows)
    local text = {
        "Tree-sitter grammars in this directory were compiled from the sources below.",
        "Each grammar is distributed under its own license; see licenses/<lang>.txt.",
        "Highlight queries (../queries) come from nvim-treesitter (Apache-2.0,",
        "see ../queries/LICENSE.nvim-treesitter.txt) unless noted otherwise.",
        "",
    }
    for _, r in ipairs(rows) do
        text[#text + 1] = r
    end
    geul.host.write(path.join(pdir, "NOTICE.txt"), table.concat(text, "\n") .. "\n")
end

local function install_one(task, done)
    local lang = task.lang
    local spec = M.spec(lang)
    local pdir, qdir = state.batch.parser_dir, state.batch.query_dir
    if not spec then
        return done(false, "unknown language (add it with setup({ parsers = { " .. lang .. " = { url = ... } } }))")
    end
    ensure_query_repo(function(nts_root)
        if spec.queries_only then
            local src = install_queries(lang, nil, nil, nts_root, qdir)
            return done(src ~= nil, src and nil or "queries not found")
        end
        notify(string.format("TSInstall %s: downloading…", lang))
        fetch_repo(spec.url, spec.revision or spec.branch, function(ok, root)
            if not ok then
                return done(false, root)
            end
            local gdir = spec.location and path.join(root, spec.location) or root
            maybe_generate(spec, gdir, function(gen_ok, gen_err)
                if not gen_ok then
                    return done(false, gen_err)
                end
                compile(lang, gdir, function(c_ok, out)
                    if not c_ok then
                        return done(false, out)
                    end
                    local dest = path.join(pdir, lang .. "." .. lib_ext())
                    geul.host.mkdir(pdir)
                    local r_ok, r_err = replace_file(out, dest)
                    if not r_ok then
                        return done(false, "could not install " .. dest .. ": " .. tostring(r_err))
                    end
                    local qsrc = install_queries(lang, gdir, root, nts_root, qdir)
                    install_license(lang, root, pdir)
                    geul.host.write(
                        path.join(pdir, lang .. ".revision"),
                        (spec.url or "?") .. " " .. (spec.revision or spec.branch or "HEAD") .. "\n"
                    )
                    log(string.format("installed %s -> %s (queries: %s)", lang, dest, qsrc or "none"))
                    done(true, dest)
                end)
            end)
        end)
    end)
end

local function now()  -- wall clock seconds
    return os.time()
end

local function start_pending()
    if state.dispatching then
        return
    end
    state.dispatching = true
    while not state.batch and #state.requests > 0 do
        local request = table.remove(state.requests, 1)
        request.start()
    end
    state.dispatching = nil
end

local function finish_batch(b)
    if #b.order > 0 then
        local ok_list, bad_list = {}, {}
        for _, l in ipairs(b.order) do
            if b.results[l] == true then
                ok_list[#ok_list + 1] = l
            else
                bad_list[#bad_list + 1] = l
            end
        end
        if b.parser_dir and b.query_dir then
            pcall(M.write_notice, b.parser_dir)
        end
        local secs = os.time() - b.started
        if #bad_list == 0 then
            notify(string.format("TSInstall: installed %s (%ds)", table.concat(ok_list, ", "), secs))
        else
            notify(string.format("TSInstall failed: %s — %s (see :TSLog)",
                table.concat(bad_list, ", "), tostring(b.results[bad_list[1]])), "error")
        end
        log(string.format("batch done in %ds: ok=[%s] failed=[%s]", secs, table.concat(ok_list, ","), table.concat(bad_list, ",")))
    end
    if b.on_done then
        local ok, err = pcall(b.on_done, b.results)
        if not ok then
            geul.notify("TSInstall on_done: " .. tostring(err), "error")
        end
    end
    state.batch = nil
    start_pending()
end

local function start_next(b)
    local task = table.remove(b.queue, 1)
    if not task then
        return finish_batch(b)
    end
    b.current = task
    local t0 = now()
    log(string.format("== %s ==", task.lang))
    local finished = false
    local function done(ok, info)
        if finished then
            return
        end
        finished = true
        b.current = nil
        b.results[task.lang] = ok and true or tostring(info)
        if ok then
            log(string.format("== %s ok (%ds) ==", task.lang, now() - t0))
            if not b.no_reload then
                geul.emit("TSInstalled", { lang = task.lang, path = info })
            end
        else
            log(string.format("== %s FAILED: %s ==", task.lang, tostring(info)))
        end
        start_next(b)
    end
    local ok, err = pcall(install_one, task, function(a, b)
        local cb_ok, cb_err = pcall(done, a, b)
        if not cb_ok then
            log("internal error: " .. tostring(cb_err))
        end
    end)
    if not ok then
        done(false, "internal error: " .. tostring(err))
    end
end

local function installed_in(pdir, lang)
    return geul.host.is_file(path.join(pdir, lang .. "." .. lib_ext()))
end

local function begin_batch(langs, opts)
    tool_cache = nil
    local batch = {
        parser_dir = path.normalize(opts.parser_dir or M.parser_dir()),
        query_dir = path.normalize(opts.query_dir or M.query_dir()),
        results = {},
        order = {},
        queue = {},
        started = os.time(),
        quiet = opts.quiet,
        no_reload = opts.no_reload,
        on_done = opts.on_done,
    }
    state.batch = batch
    for i = #M.log_lines, 1, -1 do
        M.log_lines[i] = nil
    end
    if not batch.parser_dir or not batch.query_dir then
        local err = "no parser or query directory configured"
        log(err)
        for _, lang in ipairs(langs) do
            if not batch.results[lang] then
                batch.order[#batch.order + 1] = lang
                batch.results[lang] = err
            end
        end
        return finish_batch(batch)
    end

    log("TSInstall into " .. batch.parser_dir)
    local queued = {}
    local function add(lang, explicit, depth)
        if queued[lang] or depth > 8 then
            return
        end
        local spec = M.spec(lang)
        for _, dep in ipairs((spec and spec.requires) or {}) do
            add(dep, false, depth + 1)
        end
        if queued[lang] then
            return
        end
        local present
        if spec and spec.queries_only then
            present = geul.host.is_dir(path.join(batch.query_dir, lang))
        else
            present = installed_in(batch.parser_dir, lang)
        end
        if explicit and present and not opts.force then
            notify("TSInstall: " .. lang .. " is already installed (use :TSUpdate to rebuild)")
        end
        if (explicit and opts.force) or not present then
            queued[lang] = true
            batch.queue[#batch.queue + 1] = { lang = lang }
            batch.order[#batch.order + 1] = lang
        end
    end
    for _, l in ipairs(langs) do
        add(l, true, 0)
    end
    if #batch.order > 0 then
        notify("TSInstall: queued " .. table.concat(batch.order, ", ") .. " (building in the background)")
    end
    start_next(batch)
end

--- Installs `langs` (plus their `requires`). `opts`: `force` (rebuild even if
--- present), `parser_dir`/`query_dir` (default `<data_dir>/{parsers,queries}`),
--- `quiet`, `no_reload`, `on_done(results)` where `results[lang] = true | err`.
function M.install(langs, opts)
    local requested = { table.unpack(langs) }
    local options = {}
    for name, value in pairs(opts or {}) do
        options[name] = value
    end
    state.requests[#state.requests + 1] = {
        langs = requested,
        start = function() begin_batch(requested, options) end,
    }
    start_pending()
end

--- Languages currently queued or building.
function M.pending()
    local out = {}
    local batch = state.batch
    if batch then
        if batch.current then
            out[#out + 1] = batch.current.lang
        end
        for _, t in ipairs(batch.queue) do
            out[#out + 1] = t.lang
        end
    end
    for _, request in ipairs(state.requests) do
        for _, lang in ipairs(request.langs) do
            out[#out + 1] = lang
        end
    end
    return out
end

--- Languages installed by `:TSInstall` in `<data_dir>/parsers`.
function M.installed()
    local out = {}
    local pdir = M.parser_dir()
    if not pdir then
        return out
    end
    local ext = lib_ext()
    for _, e in ipairs(geul.host.readdir(pdir) or {}) do
        local l = e.name:match("^(.+)%." .. ext .. "$")
        if l and not e.is_dir then
            out[#out + 1] = l
        end
    end
    return out
end

function M.update(langs)
    if not langs or #langs == 0 then
        langs = M.installed()
    end
    if #langs == 0 then
        geul.notify("TSUpdate: nothing installed in " .. tostring(M.parser_dir()))
        return
    end
    M.install(langs, { force = true })
end

function M.uninstall(lang)
    local pdir, qdir = M.parser_dir(), M.query_dir()
    if not pdir or not qdir then
        return false, "no parser or query directory configured"
    end
    local lib = path.join(pdir, lang .. "." .. lib_ext())
    if not geul.host.exists(lib) and not geul.host.is_dir(path.join(qdir, lang)) then
        return false, "not installed in " .. pdir
    end
    if geul.host.exists(lib) and not geul.host.remove(lib) then
        local ok, err = geul.host.rename(lib, old_filename(lib))
        if not ok then
            return false, err
        end
    end
    geul.host.remove(path.join(pdir, lang .. ".revision"))
    geul.host.remove(path.join(pdir, "licenses", lang .. ".txt"))
    geul.host.remove(path.join(qdir, lang))
    pcall(M.write_notice, pdir)
    return true
end

--- Deletes parser libraries that were moved aside while still loaded.
function M.cleanup_stale()
    local pdir = M.parser_dir()
    if not pdir or not geul.host or not geul.host.is_dir(pdir) then
        return
    end
    for _, e in ipairs(geul.host.readdir(pdir) or {}) do
        if e.name:match("%.old%-%d+$") or e.name:match("%.old%-%d+%-%d+$") then
            geul.host.remove(path.join(pdir, e.name))
        end
    end
end

function M.show_log()
    local lines = #M.log_lines > 0 and M.log_lines or { "(no :TSInstall run yet)" }
    return require("geul.syntax")._show_report("log", lines)
end

return M
