-- Git, reinterpreted from gitsigns + fugitive, in pure Lua.
--
-- * Gutter signs (`+ ~ _ ‾`) for unstaged hunks, faded signs for staged ones,
--   recomputed on every edit with `geul.diff.buffer` against a cached copy of the
--   index blob (fetched once per open/save/refresh, never per keystroke).
-- * Inline blame of the cursor line from one cached `git blame --porcelain` per
--   file (lines edited since then read "Not committed yet").
-- * `git_branch` and `git_added/changed/removed` buffer options for the status line.
-- * A fugitive-style `:Git` status buffer (stage, unstage, inline diffs, hunk
--   staging, commit/amend in a `COMMIT_EDITMSG` buffer), `:Git <args>`,
--   `:Gdiffsplit`, `:Git blame`, and `:Git log`.
--
-- Background refreshes (signs, blame) never block typing or saving: local jobs
-- (`geul.host.spawn`) in local workspaces, and background workspace-backend jobs
-- (`geul.proc.spawn`, run on the remote host) in SSH workspaces. Actions you
-- trigger (stage, commit, ...) run synchronously so their result shows at once.

local path = require("geul.path")
local icons = require("geul.icons")

local M = {}

M.config = {
    signs = { add = "+", change = "~", delete = "_", topdelete = "‾", changedelete = "~" },
    staged_signs = { add = "+", change = "~", delete = "_", topdelete = "‾", changedelete = "~" },
    sign_priority = 6, -- below LSP diagnostics so errors win on the same line
    current_line_blame = true,
    blame_summary_max = 60,
    live = true, -- recompute signs on every edit
    async = true, -- refresh signs and blame in the background (local and SSH)
    log_limit = 300,
}

-- Plugin state lives on `geul` so it survives `:reload` (pending job callbacks
-- from before a reload keep writing into the same tables).
geul._git = geul._git or { repos = {}, dir_repo = {}, bufs = {}, status = {}, special = {} }
local S = geul._git
S.commits = S.commits or {}
if S.commit then
    S.commits[S.commit.buf] = S.commit
    S.commit = nil
end

local NS_SIGNS = "git_signs"
local NS_BLAME = "git_blame"
local NS_STATUS = "git_status"
local NS_DIFF = "git_diffsplit"
local ZERO_SHA = string.rep("0", 40)
local render_diffsplit

---------------------------------------------------------------------------
-- Small helpers
---------------------------------------------------------------------------

local function notify(msg, level)
    geul.notify("Git: " .. msg, level)
end

local function split_lines(text)
    local out = {}
    if not text or text == "" then
        return out
    end
    if text:sub(-1) ~= "\n" then
        text = text .. "\n"
    end
    for l in text:gmatch("([^\n]*)\n") do
        out[#out + 1] = l
    end
    return out
end

local function trim(s)
    return (s or ""):gsub("^%s+", ""):gsub("%s+$", "")
end

local function is_file_buffer(buf)
    local ok, kind = pcall(geul.buf.kind, buf)
    if not ok or kind ~= "normal" then
        return false
    end
    local p = geul.buf.path(buf)
    return p ~= nil and p ~= "" and not p:match("^%w+://")
end

local function buffer_exists(buf)
    for _, id in ipairs(geul.buf.list()) do
        if id == buf then
            return true
        end
    end
    return false
end

-- The pane of the current tab that shows `buf`, if any.
local function pane_showing(buf)
    for _, p in ipairs(geul.pane.list()) do
        if p.kind == "editor" and p.buffer == buf then
            return p.id
        end
    end
end

-- Replaces the text of a special (status, log, show, ...) buffer. These stay
-- read-only so stray Vim edits (`dd`, Visual `s`, ...) cannot corrupt them
-- (a binary older than `geul.buf.set_readonly` just leaves them writable).
local function set_special_text(buf, text)
    local set_readonly = geul.buf.set_readonly or function() end
    set_readonly(buf, false)
    local ok, err = pcall(geul.buf.set_text, buf, text)
    set_readonly(buf, true)
    if not ok then
        error(err, 0)
    end
    geul.buf.mark_saved(buf)
end

-- 0-based line that contains byte offset `b`.
local function line_of_byte(buf, b)
    local lo, hi = 0, math.max(geul.buf.line_count(buf) - 1, 0)
    while lo < hi do
        local mid = (lo + hi + 1) // 2
        if geul.buf.line_start_byte(buf, mid) <= b then
            lo = mid
        else
            hi = mid - 1
        end
    end
    return lo
end

local function workspace_root()
    return path.normalize(geul.fs.cwd() or ".")
end

local function abs_path(p)
    if path.is_absolute(p) then
        return path.normalize(p)
    end
    return path.join(workspace_root(), p)
end

--- `3 days ago` style relative time.
function M.relative_time(t, now)
    if not t then
        return ""
    end
    local d = (now or os.time()) - t
    if d < 0 then
        d = 0
    end
    local function fmt(n, unit)
        n = math.floor(n)
        return string.format("%d %s%s ago", n, unit, n == 1 and "" or "s")
    end
    if d < 45 then
        return "just now"
    elseif d < 3600 then
        return fmt(math.max(1, d / 60), "minute")
    elseif d < 86400 then
        return fmt(d / 3600, "hour")
    elseif d < 86400 * 30 then
        return fmt(d / 86400, "day")
    elseif d < 86400 * 365 then
        return fmt(d / (86400 * 30), "month")
    end
    return fmt(d / (86400 * 365), "year")
end

-- Shell-like split of `:Git` arguments (single/double quotes, backslash escapes).
local function split_args(s)
    local args, cur, quote, has = {}, {}, nil, false
    local i = 1
    while i <= #s do
        local ch = s:sub(i, i)
        if quote then
            if ch == quote then
                quote = nil
            elseif ch == "\\" and quote == '"' and i < #s then
                i = i + 1
                cur[#cur + 1] = s:sub(i, i)
            else
                cur[#cur + 1] = ch
            end
        elseif ch == '"' or ch == "'" then
            quote, has = ch, true
        elseif ch:match("%s") then
            if has or #cur > 0 then
                args[#args + 1] = table.concat(cur)
                cur, has = {}, false
            end
        elseif ch == "\\" and i < #s then
            i = i + 1
            cur[#cur + 1] = s:sub(i, i)
        else
            cur[#cur + 1] = ch
        end
        i = i + 1
    end
    if has or #cur > 0 then
        args[#args + 1] = table.concat(cur)
    end
    return args
end
M.split_args = split_args

-- `"a b\"c"` (git's C-style quoting in porcelain output) -> `a b"c`.
local function unquote(p)
    if p:sub(1, 1) ~= '"' or p:sub(-1) ~= '"' then
        return p
    end
    p = p:sub(2, -2)
    local esc = { a = "\a", b = "\b", t = "\t", n = "\n", v = "\v", f = "\f", r = "\r", ['"'] = '"', ["\\"] = "\\" }
    local chunks, pos = {}, 1
    while true do
        local slash = p:find("\\", pos, true)
        if not slash then
            chunks[#chunks + 1] = p:sub(pos)
            return table.concat(chunks)
        end
        chunks[#chunks + 1] = p:sub(pos, slash - 1)
        local oct = p:sub(slash + 1, slash + 3)
        if oct:match("^[0-3][0-7][0-7]$") then
            chunks[#chunks + 1] = string.char(tonumber(oct, 8))
            pos = slash + 4
        else
            local next_char = p:sub(slash + 1, slash + 1)
            chunks[#chunks + 1] = esc[next_char] or ("\\" .. next_char)
            pos = slash + 2
        end
    end
end

---------------------------------------------------------------------------
-- Running git
---------------------------------------------------------------------------

local function use_jobs()
    return M.config.async
        and geul.host ~= nil
        and geul.host.spawn ~= nil
        and not (geul.backend and geul.backend.is_remote())
end

local GIT_ENV = { GIT_TERMINAL_PROMPT = "0", GIT_OPTIONAL_LOCKS = "0" }

local function failed(err)
    return { status = -1, stdout = "", stderr = tostring(err or "git failed to start") }
end

--- Runs git in `cwd` and waits (workspace backend: the remote host over SSH).
function M.run(cwd, args)
    local res, err = geul.proc.run("git", args, { cwd = cwd })
    return res or failed(err)
end

-- Background jobs through the workspace backend (the remote host over SSH).
local function use_backend_jobs()
    return M.config.async and geul.proc ~= nil and geul.proc.spawn ~= nil
end

-- Runs `program` through the workspace backend in the background when possible.
local function proc_async(program, args, cwd, cb)
    if use_backend_jobs() then
        local id, err = geul.proc.spawn(program, args, { cwd = cwd, on_exit = cb })
        if id then
            return
        end
        cb(failed(err))
        return
    end
    local res, err = geul.proc.run(program, args, { cwd = cwd })
    cb(res or failed(err))
end

-- Runs git in the background and calls `cb(result)` later (synchronously only
-- when background jobs are turned off or unavailable).
local function run_async(cwd, args, cb)
    if use_jobs() then
        local id, err = geul.host.spawn("git", args, {
            cwd = cwd,
            env = GIT_ENV,
            on_exit = function(res)
                cb(res)
            end,
        })
        if id then
            return
        end
        cb(failed(err))
        return
    end
    proc_async("git", args, cwd, cb)
end

---------------------------------------------------------------------------
-- Repositories
---------------------------------------------------------------------------

-- Finds the repository containing absolute directory `dir` by looking for `.git`
-- upwards (no process spawn). Results are cached per directory.
function M.find_repo(dir)
    dir = path.normalize(dir)
    local chain = {}
    local d = dir
    for _ = 1, 64 do
        local cached = S.dir_repo[d]
        if cached ~= nil then
            for _, c in ipairs(chain) do
                S.dir_repo[c] = cached
            end
            return cached or nil
        end
        chain[#chain + 1] = d
        local dotgit = path.join(d, ".git")
        local st = geul.fs.stat(dotgit)
        if st then
            local gitdir = dotgit
            if not st.is_dir then
                -- Worktrees and submodules: `.git` is a file `gitdir: <path>`.
                local txt = geul.fs.read(dotgit)
                local gd = txt and txt:match("gitdir:%s*([^\r\n]+)")
                if gd then
                    gitdir = path.is_absolute(gd) and path.normalize(gd) or path.join(d, gd)
                end
            end
            local repo = S.repos[d] or { root = d, gitdir = gitdir }
            S.repos[d] = repo
            for _, c in ipairs(chain) do
                S.dir_repo[c] = repo
            end
            return repo
        end
        local parent = path.dirname(d)
        if not parent or parent == d or parent == "." or parent == "" then
            break
        end
        d = parent
    end
    for _, c in ipairs(chain) do
        S.dir_repo[c] = false
    end
    return nil
end

-- Path of `abs` relative to the repository root (always `/` separators).
local function repo_relative(repo, abs)
    local root = repo.root
    if not path.is_under(abs, root) then
        return nil
    end
    local rel = abs:sub(#root + 1):gsub("^/+", "")
    return rel
end

-- Current branch from `<gitdir>/HEAD` (a short sha when detached).
function M.read_branch(repo)
    local head = geul.fs.read(path.join(repo.gitdir, "HEAD"))
    if not head then
        return nil
    end
    local ref = head:match("^ref:%s*refs/heads/([^\r\n]+)")
    if ref then
        return ref
    end
    local other = head:match("^ref:%s*([^\r\n]+)")
    if other then
        return other
    end
    local sha = head:match("^(%x+)")
    return sha and sha:sub(1, 7) or nil
end

-- Where shared refs live: `<gitdir>/commondir` in a linked worktree.
local function common_dir(repo)
    if repo.common_dir == nil then
        local txt = geul.fs.read(path.join(repo.gitdir, "commondir"))
        local cd = txt and trim(txt)
        if cd and cd ~= "" then
            repo.common_dir = path.is_absolute(cd) and path.normalize(cd) or path.join(repo.gitdir, cd)
        else
            repo.common_dir = repo.gitdir
        end
    end
    return repo.common_dir
end

-- Stamp of the index file and of the commit HEAD points at, to notice staging
-- and commits done outside Geul. The loose ref changes with every commit, even
-- one in the same second as the last check or one that leaves the index as it
-- was (`commit --amend` of the message only).
local function index_stamp(repo)
    local st = geul.fs.stat(path.join(repo.gitdir, "index"))
    local head = geul.fs.read(path.join(repo.gitdir, "HEAD")) or ""
    local ref = head:match("^ref:%s*([^\r\n]+)")
    local target = ""
    if ref then
        target = geul.fs.read(path.join(repo.gitdir, ref))
            or (common_dir(repo) ~= repo.gitdir and geul.fs.read(path.join(common_dir(repo), ref)))
            or ""
    end
    if not st then
        return "none|" .. head .. "|" .. target
    end
    return string.format("%s|%s|%s|%s", tostring(st.modified), tostring(st.size), head, target)
end

-- The repository for the current context: the current file's, an Oil
-- directory's, or the workspace root's.
local function context_repo(buf)
    buf = (buf == nil or buf == 0) and geul.buf.current() or buf
    local st = S.bufs[buf]
    if st and st.repo then
        return st.repo
    end
    if S.special[buf] and S.special[buf].repo then
        return S.special[buf].repo
    end
    if is_file_buffer(buf) then
        local repo = M.find_repo(path.dirname(abs_path(geul.buf.path(buf))))
        if repo then
            return repo
        end
    end
    local ok, oil = pcall(require, "geul.oil")
    local dir = ok and oil.current_dir and oil.current_dir(buf)
    if dir then
        local repo = M.find_repo(abs_path(dir == "." and workspace_root() or dir))
        if repo then
            return repo
        end
    end
    return M.find_repo(workspace_root())
end

local function repo_virtual_path(repo, name)
    if repo == M.find_repo(workspace_root()) then
        return "git://" .. name
    end
    local root = repo.root:gsub("[^%w_.~-]", function(c) return string.format("%%%02X", c:byte()) end)
    return "git://" .. name .. "/" .. root
end

local function publish_branch(buf, repo)
    local branch = repo and M.read_branch(repo) or ""
    pcall(geul.bopt.set, buf, "git_branch", branch or "")
end

local function publish_global_branch()
    local repo = M.find_repo(workspace_root())
    pcall(geul.opt.set, "git_branch", repo and (M.read_branch(repo) or "") or "")
end

---------------------------------------------------------------------------
-- Hunks and signs
---------------------------------------------------------------------------

-- Maps a line through hunks: `from_old` maps an old-side line to the new side,
-- otherwise new -> old. Returns nil when the line lies inside a changed region.
local function map_line(l, hunks, from_old)
    local off = 0
    for _, h in ipairs(hunks or {}) do
        local s, c, oc
        if from_old then
            s, c, oc = h.old_start, h.old_count, h.new_count
        else
            s, c, oc = h.new_start, h.new_count, h.old_count
        end
        if c == 0 then
            if s < l then
                off = off + oc
            else
                break
            end
        else
            if l < s then
                break
            end
            if l <= s + c - 1 then
                return nil
            end
            off = off + oc - c
        end
    end
    return l + off
end
M.map_line = map_line

local function hunk_kind(h)
    if h.old_count == 0 then
        return "add"
    elseif h.new_count == 0 then
        return "delete"
    end
    return "change"
end

-- Gutter sign lines (0-based) for a hunk in new-side coordinates.
local function hunk_sign_lines(h, signs, emit)
    local kind = hunk_kind(h)
    if kind == "delete" then
        if h.new_start == 0 then
            emit(0, signs.topdelete)
        else
            emit(h.new_start - 1, signs.delete)
        end
        return
    end
    local last = h.new_start + h.new_count - 1
    for l = h.new_start, last do
        local text = kind == "add" and signs.add or signs.change
        if kind == "change" and l == last and h.old_count > h.new_count then
            text = signs.changedelete
        end
        emit(l - 1, text)
    end
end

--- Line counts like gitsigns: `added, changed, removed`.
function M.count_hunks(hunks)
    local a, c, r = 0, 0, 0
    for _, h in ipairs(hunks or {}) do
        if h.old_count == 0 then
            a = a + h.new_count
        elseif h.new_count == 0 then
            r = r + h.old_count
        else
            local common = math.min(h.old_count, h.new_count)
            c = c + common
            if h.new_count > h.old_count then
                a = a + h.new_count - common
            else
                r = r + h.old_count - common
            end
        end
    end
    return a, c, r
end

local function publish_counts(buf, hunks)
    local a, c, r = M.count_hunks(hunks)
    pcall(geul.bopt.set, buf, "git_added", a)
    pcall(geul.bopt.set, buf, "git_changed", c)
    pcall(geul.bopt.set, buf, "git_removed", r)
end

local function has_lf(text)
    return text:sub(1, 1) == "\n" or text:find("[^\r]\n") ~= nil
end

-- Git may normalize a CRLF worktree to LF in the index. Convert uniform blobs
-- once to match the Rope, and retain the original line endings for patches.
local function diff_base(raw, line_ending)
    local text, patch_eol = raw, nil
    if raw:find("\r\n", 1, true) then
        if line_ending == "\n" and not has_lf(raw) then
            text, patch_eol = raw:gsub("\r\n", "\n"), "\r\n"
        end
    elseif line_ending == "\r\n" and raw:find("\n", 1, true) then
        text, patch_eol = raw:gsub("\n", "\r\n"), "\n"
    end
    return { text = text, patch_eol = patch_eol, ends_with_eol = text:sub(-1) == "\n" }
end

local function remember_file_format(st)
    -- Lua edits the Rope body. Cache the original file format on BufRead
    -- because the native file buffer keeps its final EOL as separate metadata.
    local text = geul.fs.read(st.abs) or ""
    local crlf = text:find("\r\n", 1, true) ~= nil
    local line_ending = crlf and "\r\n" or "\n"
    st.compare_eol = line_ending
    if crlf and has_lf(text) then
        st.compare_eol = false
    end
    st.saved_eol = text:match("\r?\n$") or ""
    st.file_eol = st.saved_eol ~= "" and line_ending or ""
end

local function base_lines(base)
    if not base.lines then
        base.lines = split_lines(base.text)
    end
    return base.lines
end

local function buffer_hunks(buf, base, file_eol)
    local hunks = geul.diff.buffer(buf, base.text)
    -- Diff compaction can shift one-sided hunks across equal lines. Derive
    -- their empty-side anchors from the cumulative change in line count.
    local offset = 0
    for _, h in ipairs(hunks) do
        if h.old_count == 0 then
            h.old_start = h.new_start - 1 - offset
        elseif h.new_count == 0 then
            h.new_start = h.old_start - 1 + offset
        end
        offset = offset + h.new_count - h.old_count
    end
    if file_eol == "" then
        return hunks
    end

    -- Buffer::from_file stores one final line ending outside the Rope. Repair
    -- the EOF hunk against the serialized line without copying the full buffer.
    local last = geul.buf.line_count(buf)
    local last_len = geul.buf.line_start_byte(buf, last) - geul.buf.line_start_byte(buf, last - 1)
    local h = hunks[#hunks]
    if last_len == 0 then
        -- A final empty Rope line is absent from the native diff.
        if h and h.new_start + math.max(0, h.new_count - 1) == last - 1 then
            if h.new_count == 0 then
                h.new_start = last
            end
            h.new_count = h.new_count + 1
        else
            h = { old_start = #base_lines(base), old_count = 0, new_start = last, new_count = 1 }
            hunks[#hunks + 1] = h
        end
    elseif not h or h.new_count == 0 or h.new_start + h.new_count - 1 ~= last then
        -- The Rope's final line matched an index line that lacked an EOL.
        if not base.ends_with_eol and base.text ~= "" then
            hunks[#hunks + 1] = { old_start = #base_lines(base), old_count = 1, new_start = last, new_count = 1 }
        end
        return hunks
    end
    if h.old_count == 0 then
        return hunks
    end

    local old = base_lines(base)
    local suffix = file_eol == "\r\n" and "\r" or ""
    local old_end = h.old_start + h.old_count - 1
    local last_text
    for i = old_end, h.old_start, -1 do
        if (i < #old or base.ends_with_eol) and old[i] and #old[i] == last_len + #suffix then
            last_text = last_text or ((geul.buf.get_lines(buf, last - 1, last)[1] or "") .. suffix)
            if old[i] == last_text then
                local before, added = i - h.old_start, h.new_count - 1
                hunks[#hunks] = nil
                if before > 0 or added > 0 then
                    hunks[#hunks + 1] = {
                        old_start = h.old_start - (before == 0 and 1 or 0), old_count = before,
                        new_start = h.new_start - (added == 0 and 1 or 0), new_count = added,
                    }
                end
                if i < old_end then
                    hunks[#hunks + 1] = { old_start = i + 1, old_count = old_end - i, new_start = last, new_count = 0 }
                end
                break
            end
        end
    end
    return hunks
end

local function same_hunks(a, b)
    if not a or not b or #a ~= #b then
        return false
    end
    for i = 1, #a do
        local x, y = a[i], b[i]
        if x.old_start ~= y.old_start or x.old_count ~= y.old_count
            or x.new_start ~= y.new_start or x.new_count ~= y.new_count then
            return false
        end
    end
    return true
end

local SIGN_GROUP = { add = "GitAdd", change = "GitChange", delete = "GitDelete" }
local STAGED_GROUP = { add = "GitStagedAdd", change = "GitStagedChange", delete = "GitStagedDelete" }

local function render_signs(buf, st)
    geul.extmark.clear(NS_SIGNS, buf)
    local prio = M.config.sign_priority
    local taken = {}
    for _, h in ipairs(st.hunks or {}) do
        local group = SIGN_GROUP[hunk_kind(h)]
        hunk_sign_lines(h, M.config.signs, function(line0, text)
            taken[line0] = true
            geul.extmark.add_sign(NS_SIGNS, line0, text, group, prio, buf)
        end)
    end
    -- Staged hunks live in index coordinates; map them onto the buffer through
    -- the unstaged hunks (lines changed again since staging show unstaged signs).
    for _, h in ipairs(st.staged or {}) do
        local group = STAGED_GROUP[hunk_kind(h)]
        hunk_sign_lines(h, M.config.staged_signs, function(line0, text)
            local mapped = map_line(line0 + 1, st.hunks, true)
            if mapped and mapped >= 1 and not taken[mapped - 1] then
                taken[mapped - 1] = true
                geul.extmark.add_sign(NS_SIGNS, mapped - 1, text, group, prio - 1, buf)
            end
        end)
    end
end

--- Recomputes the unstaged hunks of `buf` against the cached index blob and
--- repaints its signs and status-line counts. Fast: no process is spawned.
function M.update(buf)
    local st = S.bufs[buf]
    if not st then
        return
    end
    if not st.index then
        if st.rendered then
            return
        end
        st.hunks = {}
        st.rendered = true
        geul.extmark.clear(NS_SIGNS, buf)
        publish_counts(buf, {})
        return
    end
    local rev = geul.buf.revision(buf)
    local hunks = st.hunks
    if st.rev ~= rev or st.hunk_base ~= st.index then
        hunks = buffer_hunks(buf, st.index, st.file_eol)
        st.rev, st.hunk_base = rev, st.index
    end
    -- Most keystrokes edit inside an existing hunk: nothing to repaint then.
    if st.rendered and same_hunks(hunks, st.hunks) then
        return
    end
    st.hunks = hunks
    st.rendered = true
    render_signs(buf, st)
    publish_counts(buf, st.hunks)
end

---------------------------------------------------------------------------
-- Blame
---------------------------------------------------------------------------

--- Parses `git blame --porcelain` output into
--- `{ line_sha = { [n] = sha }, commits = { [sha] = {...} }, base = text }`.
function M.parse_blame(out, file_eol)
    local line_sha, commits, base = {}, {}, {}
    local cur, final = nil, nil
    for l in out:gmatch("([^\n]*)\n") do
        if l:sub(1, 1) == "\t" then
            if final then
                line_sha[final] = cur
                base[final] = l:sub(2)
            end
        else
            local sha, fl = l:match("^(%x+) %d+ (%d+)")
            if sha and #sha >= 40 then
                cur, final = sha, tonumber(fl)
                commits[sha] = commits[sha] or { sha = sha }
            elseif cur then
                local k, v = l:match("^(%S+) (.*)$")
                if k == "author" or k == "author-mail" or k == "summary" then
                    commits[cur][k] = v
                elseif k == "author-time" then
                    commits[cur].time = tonumber(v)
                end
            end
        end
    end
    local lines = {}
    for i = 1, #base do
        lines[i] = base[i] or ""
    end
    local raw = (#lines > 0) and (table.concat(lines, "\n") .. "\n") or ""
    local result = {
        line_sha = line_sha,
        commits = commits,
        base = (raw:gsub("\r\n", "\n")),
    }
    if file_eol then
        -- Porcelain supplies a newline even when its final source line lacks one.
        local text = file_eol == "" and raw:sub(1, -2) or raw
        result.diff_base = diff_base(text, nil)
    end
    return result
end

-- `{ sha, author, time, summary, uncommitted }` for buffer line `l1` (1-based).
function M.blame_info(buf, l1)
    local st = S.bufs[buf]
    local b = st and st.blame
    if not b then
        return nil
    end
    local rev = geul.buf.revision(buf)
    if b.map_rev ~= rev then
        b.diff_base = b.diff_base or diff_base(b.base, st.compare_eol)
        if st.index and st.index.text == b.diff_base.text and st.rev == rev and st.hunk_base == st.index then
            b.map_hunks = st.hunks
        else
            b.map_hunks = buffer_hunks(buf, b.diff_base, st.file_eol)
        end
        b.map_rev = rev
    end
    local base_line = map_line(l1, b.map_hunks, false)
    local sha = base_line and b.line_sha[base_line]
    if not sha or sha == ZERO_SHA then
        return { uncommitted = true }
    end
    local c = b.commits[sha] or {}
    return {
        sha = sha,
        author = c.author or "?",
        mail = c["author-mail"],
        time = c.time,
        summary = c.summary or "",
    }
end

function M.format_blame(info)
    if not info then
        return nil
    end
    if info.uncommitted then
        return "Not committed yet"
    end
    local summary = info.summary or ""
    local max = M.config.blame_summary_max
    if utf8.len(summary) and utf8.len(summary) > max then
        summary = summary:sub(1, utf8.offset(summary, max) - 1) .. "…"
    end
    return string.format("%s, %s • %s", info.author, M.relative_time(info.time), summary)
end

local function clear_blame()
    local shown = S.blame_shown
    if shown then
        local st = S.bufs[shown]
        if st then
            st.last_blame_line, st.last_blame_snapshot = nil, nil
        end
        pcall(geul.extmark.clear, NS_BLAME, shown)
        S.blame_shown = nil
    end
end

--- Draws the inline blame of the cursor line (Normal mode only).
function M.show_line_blame(buf)
    local current = geul.buf.current()
    buf = (buf == nil or buf == 0) and current or buf
    if buf ~= current then
        return
    end
    local st = S.bufs[buf]
    if not M.config.current_line_blame or not st or not st.blame then
        clear_blame()
        return
    end
    local mode = geul.vim.mode()
    if mode == "i" or mode == "R" then
        clear_blame()
        return
    end
    local cur = geul.cursor.get(buf)
    if not cur then
        clear_blame()
        return
    end
    local rev = geul.buf.revision(buf)
    if S.blame_shown == buf and st.last_blame_line == cur.line and st.last_blame_rev == rev
        and st.last_blame_snapshot == st.blame then
        return
    end
    clear_blame()
    local text = M.format_blame(M.blame_info(buf, cur.line + 1))
    if not text then
        return
    end
    local line = geul.buf.get_lines(buf, cur.line, cur.line + 1)[1] or ""
    local eol = geul.buf.line_start_byte(buf, cur.line) + #line
    geul.extmark.add_virtual_text(NS_BLAME, eol, "    " .. text, "GitBlame", true, buf)
    st.last_blame_line, st.last_blame_rev, st.last_blame_snapshot = cur.line, rev, st.blame
    S.blame_shown = buf
end

local function fetch_blame(buf)
    local st = S.bufs[buf]
    if not st or not st.repo then
        return
    end
    local gen = (st.blame_gen or 0) + 1
    st.blame_gen = gen
    local file_eol = st.saved_eol
    run_async(st.repo.root, { "blame", "--porcelain", "--", st.rel }, function(res)
        local cur = S.bufs[buf]
        if cur ~= st or st.blame_gen ~= gen or not buffer_exists(buf) then
            return
        end
        if res.status == 0 then
            st.blame = M.parse_blame(res.stdout or "", file_eol)
        else
            st.blame = nil
        end
        if buf == geul.buf.current() then
            M.show_line_blame(buf)
        end
    end)
end

---------------------------------------------------------------------------
-- Attaching buffers
---------------------------------------------------------------------------

-- Fetches the index and HEAD blobs of a buffer's file (two parallel jobs), then
-- recomputes signs. `sync` forces a blocking refresh (after a user action).
-- SSH workspaces: one round trip for the index blob, the HEAD blob, and
-- (optionally) the blame, separated by `\30<status>\30` markers. The remote end
-- is always a Unix host running `geuld`.
local BATCH_SCRIPT = [[
p=$1
git cat-file -p ":$p"; printf '\036%d\036\n' $?
git cat-file -p "HEAD:$p"; printf '\036%d\036\n' $?
if [ "$2" = 1 ]; then git blame --porcelain -- "$p"; printf '\036%d\036\n' $?; fi
]]

local function parse_batch(res)
    if not res or res.status ~= 0 then
        return nil
    end
    local parts, pos = {}, 1
    local out = res.stdout or ""
    while true do
        local s, e, code = out:find("\30(%d+)\30\n", pos)
        if not s then
            break
        end
        parts[#parts + 1] = { status = tonumber(code), stdout = out:sub(pos, s - 1), stderr = "" }
        pos = e + 1
    end
    if #parts < 2 then
        return nil
    end
    return parts
end

-- One round trip for index, HEAD, and blame; `cb(parts or nil)`, in the
-- background unless `sync`.
local function run_batch(st, with_blame, sync, cb)
    local args = { "-c", BATCH_SCRIPT, "sh", st.rel, with_blame and "1" or "0" }
    if sync then
        cb(parse_batch(geul.proc.run("sh", args, { cwd = st.repo.root })))
    else
        proc_async("sh", args, st.repo.root, function(res)
            cb(parse_batch(res))
        end)
    end
end

local function use_batch()
    return M.config.remote_batch ~= false and geul.backend and geul.backend.is_remote()
end

local function fetch_base(buf, sync, with_blame)
    local st = S.bufs[buf]
    if not st or not st.repo then
        return
    end
    local gen = (st.base_gen or 0) + 1
    st.base_gen = gen
    local file_eol = st.saved_eol
    if geul.backend and geul.backend.is_remote() then
        st.last_remote_check = os.time()
    end
    -- Over SSH this would be two blocking round trips; there the refresh itself
    -- is the check (see check_external_changes).
    if not use_batch() then
        st.stamp = index_stamp(st.repo)
    end
    local results = {}
    local function done()
        if not (results.index and results.head) then
            return
        end
        if S.bufs[buf] ~= st or st.base_gen ~= gen or not buffer_exists(buf) then
            return
        end
        local idx, head = results.index, results.head
        local index_raw = idx.status == 0 and idx.stdout or nil
        local head_raw = head.status == 0 and head.stdout or nil
        local index_changed = index_raw ~= st.index_raw
        -- The file's committed text moved (a commit, reset, or pull, often from
        -- another terminal): the cached blame still calls the newly committed
        -- lines "Not committed yet". Staging alone leaves blame as it is.
        if st.base_loaded and head_raw ~= st.head and M.config.current_line_blame and not with_blame then
            fetch_blame(buf)
        end
        st.base_loaded = true
        st.tracked = index_raw ~= nil
        if index_changed then
            st.index_raw = index_raw
            st.index = index_raw and diff_base(index_raw, st.compare_eol)
        end
        if index_changed or head_raw ~= st.head then
            st.head = head_raw
            if index_raw and head_raw and index_raw ~= head_raw then
                st.staged = geul.diff.hunks(head_raw, index_raw)
            elseif index_raw and not head_raw and index_raw ~= "" then
                st.staged = { { old_start = 0, old_count = 0, new_start = 1, new_count = #base_lines(st.index) } }
            else
                st.staged = {}
            end
            st.rendered = false
        end
        M.update(buf)
        if index_changed and S.diffsplit and S.diffsplit.work == buf then
            render_diffsplit()
        end
    end
    local function run(args, key)
        local function cb(res)
            results[key] = res
            done()
        end
        if sync then
            cb(M.run(st.repo.root, args))
        else
            run_async(st.repo.root, args, cb)
        end
    end
    local function separately()
        run({ "cat-file", "-p", ":" .. st.rel }, "index")
        run({ "cat-file", "-p", "HEAD:" .. st.rel }, "head")
    end
    if use_batch() then
        run_batch(st, with_blame, sync, function(parts)
            if S.bufs[buf] ~= st or st.base_gen ~= gen or not buffer_exists(buf) then
                return
            end
            if not parts then
                separately()
                if with_blame then
                    fetch_blame(buf)
                end
                return
            end
            if with_blame then
                local b = parts[3]
                st.blame = (b and b.status == 0) and M.parse_blame(b.stdout, file_eol) or nil
            end
            results.head = parts[2]
            results.index = parts[1]
            done()
            if with_blame and buf == geul.buf.current() then
                M.show_line_blame(buf)
            end
        end)
        return true
    end
    separately()
    return false
end

--- Starts tracking `buf` if it is a file inside a git repository.
function M.attach(buf)
    if not is_file_buffer(buf) then
        return
    end
    local abs = abs_path(geul.buf.path(buf))
    local repo = M.find_repo(path.dirname(abs))
    if not repo then
        S.bufs[buf] = nil
        publish_branch(buf, nil)
        return
    end
    local rel = repo_relative(repo, abs)
    if not rel or rel == "" or rel == ".git" or rel:match("^%.git/") then
        return
    end
    local st = S.bufs[buf]
    local rev = geul.buf.revision(buf)
    if st and st.rel == rel and st.repo == repo and st.attach_rev == rev then
        return -- already attached to this text (startup scan + BufRead)
    end
    if not st or st.rel ~= rel or st.repo ~= repo then
        st = { repo = repo, rel = rel, abs = abs, hunks = {}, staged = {} }
        S.bufs[buf] = st
        remember_file_format(st)
    end
    st.attach_rev = rev
    publish_branch(buf, repo)
    local batched = fetch_base(buf, false, M.config.current_line_blame)
    if M.config.current_line_blame and not batched then
        fetch_blame(buf)
    end
end

--- Re-reads index/HEAD for every tracked buffer of `repo` (or all repos).
function M.refresh_repo(repo, sync)
    for buf, st in pairs(S.bufs) do
        if (not repo or st.repo == repo) and buffer_exists(buf) then
            publish_branch(buf, st.repo)
            fetch_base(buf, sync)
        elseif not buffer_exists(buf) then
            S.bufs[buf] = nil
        end
    end
    publish_global_branch()
end

-- Notices index/HEAD changes made outside Geul (a `git add` in the terminal).
local function check_external_changes(buf, from_focus)
    local st = S.bufs[buf]
    if not st or not st.repo then
        return
    end
    if from_focus and geul.backend and geul.backend.is_remote() then
        local now = os.time()
        if st.last_remote_check and now >= st.last_remote_check and now - st.last_remote_check < 5 then
            return
        end
        st.last_remote_check = now
    end
    if use_batch() then
        -- SSH: re-read index and HEAD in one background round trip instead of
        -- blocking on a stat of `.git/index` first.
        fetch_base(buf, false, false)
        return
    end
    if index_stamp(st.repo) ~= st.stamp then
        M.refresh_repo(st.repo)
    end
end

---------------------------------------------------------------------------
-- Hunk actions (gitsigns-like)
---------------------------------------------------------------------------

local function ensure_fresh(buf)
    local st = S.bufs[buf]
    if st and st.index and st.rev ~= geul.buf.revision(buf) then
        M.update(buf)
    end
    return st
end

local function hunk_at(hunks, l1)
    for i, h in ipairs(hunks or {}) do
        local s = h.new_start
        local e = h.new_start + math.max(h.new_count, 1) - 1
        if h.new_count == 0 then
            s, e = math.max(h.new_start, 1), math.max(h.new_start, 1)
        end
        if l1 >= s and l1 <= e then
            return h, i
        end
    end
    return nil
end

function M.current_hunk(buf)
    buf = (buf == nil or buf == 0) and geul.buf.current() or buf
    local st = ensure_fresh(buf)
    if not st then
        return nil
    end
    local cur = geul.cursor.get(buf)
    return hunk_at(st.hunks, (cur and cur.line or 0) + 1), st
end

--- Jumps to the next (`dir` = 1) or previous (-1) hunk, wrapping around.
function M.nav_hunk(dir)
    local buf = geul.buf.current()
    local st = ensure_fresh(buf)
    if not st or not st.hunks or #st.hunks == 0 then
        notify("no hunks")
        return
    end
    local cur = (geul.cursor.get(buf) or { line = 0 }).line + 1
    local starts = {}
    for _, h in ipairs(st.hunks) do
        starts[#starts + 1] = math.max(h.new_start, 1)
    end
    local target, idx = nil, nil
    if dir > 0 then
        for i, s in ipairs(starts) do
            if s > cur then
                target, idx = s, i
                break
            end
        end
        target, idx = target or starts[1], idx or 1
    else
        for i = #starts, 1, -1 do
            if starts[i] < cur then
                target, idx = starts[i], i
                break
            end
        end
        target, idx = target or starts[#starts], idx or #starts
    end
    geul.cursor.set(target - 1, 0, buf)
    geul.notify(string.format("Hunk %d of %d", idx, #starts))
end

local function hunk_old_lines(st, h)
    local old = base_lines(st.index)
    local out = {}
    for i = h.old_start, h.old_start + h.old_count - 1 do
        local text = old[i] or ""
        if i < #old or st.index.ends_with_eol then
            text = text:gsub("\r$", "")
        end
        out[#out + 1] = text
    end
    return out
end

local function hunk_new_lines(buf, h)
    if h.new_count == 0 then
        return {}
    end
    return geul.buf.get_lines(buf, h.new_start - 1, h.new_start - 1 + h.new_count)
end

local function hunk_header(h)
    return string.format("@@ -%d,%d +%d,%d @@", h.old_start, h.old_count, h.new_start, h.new_count)
end

function M.preview_hunk()
    local buf = geul.buf.current()
    if not S.bufs[buf] then
        notify("no file in buffer or not tracked")
        return
    end
    local h, st = M.current_hunk(buf)
    if not h then
        -- Nothing under the cursor: preview the next hunk (or the last one).
        local cur = (geul.cursor.get(buf) or { line = 0 }).line + 1
        for _, cand in ipairs(st and st.hunks or {}) do
            h = cand
            if cand.new_start >= cur then
                break
            end
        end
    end
    if not h then
        notify("no unstaged hunks in " .. (st and st.rel or "this buffer"))
        return
    end
    local lines = { hunk_header(h) }
    for _, l in ipairs(hunk_old_lines(st, h)) do
        lines[#lines + 1] = "-" .. l
    end
    for _, l in ipairs(hunk_new_lines(buf, h)) do
        lines[#lines + 1] = "+" .. l
    end
    local idx = 1
    for i, cand in ipairs(st.hunks) do
        if cand == h then
            idx = i
        end
    end
    geul.ui.float({
        title = string.format("Hunk %d/%d · %s", idx or 1, #st.hunks, st.rel),
        lines = lines,
        max_width = 100,
        max_height = 24,
    })
end

-- Replaces 0-based lines [s0, e0) of `buf` with `new_lines` (insertions with
-- s0 == e0, deletions with an empty list) working around `set_lines` edge cases.
local function replace_lines(buf, s0, e0, new_lines)
    local total = geul.buf.line_count(buf)
    if #new_lines == 0 then
        if e0 <= s0 then
            return
        end
        if e0 < total then
            local nxt = geul.buf.get_lines(buf, e0, e0 + 1)[1] or ""
            geul.buf.set_lines(buf, s0, e0 + 1, { nxt })
        elseif s0 > 0 then
            local prev = geul.buf.get_lines(buf, s0 - 1, s0)[1] or ""
            geul.buf.set_lines(buf, s0 - 1, e0, { prev })
        else
            geul.buf.set_lines(buf, 0, -1, { "" })
        end
        return
    end
    if s0 == e0 and s0 >= total then
        local last = geul.buf.get_lines(buf, total - 1, total)[1] or ""
        local rows = { last }
        for _, l in ipairs(new_lines) do
            rows[#rows + 1] = l
        end
        geul.buf.set_lines(buf, total - 1, total, rows)
        return
    end
    geul.buf.set_lines(buf, s0, e0, new_lines)
end

function M.reset_hunk()
    local buf = geul.buf.current()
    local h, st = M.current_hunk(buf)
    if not h then
        notify("no unstaged hunk under the cursor")
        return
    end
    local old = hunk_old_lines(st, h)
    if h.new_count == 0 then
        replace_lines(buf, h.new_start, h.new_start, old)
    else
        replace_lines(buf, h.new_start - 1, h.new_start - 1 + h.new_count, old)
    end
    M.update(buf)
    notify("reset hunk")
end

-- Zero-context patch that applies hunk `h` (index -> buffer) to the index.
function M.hunk_patch(rel, h, old_lines, new_lines, old_no_eol, new_no_eol)
    local new_start = h.old_start
    if h.old_count == 0 then
        new_start = h.old_start + 1
    elseif h.new_count == 0 then
        new_start = h.old_start - 1
    end
    local out = {
        "diff --git a/" .. rel .. " b/" .. rel,
        "--- a/" .. rel,
        "+++ b/" .. rel,
        string.format("@@ -%d,%d +%d,%d @@", h.old_start, h.old_count, new_start, h.new_count),
    }
    for _, l in ipairs(old_lines) do
        out[#out + 1] = "-" .. l
    end
    if old_no_eol and #old_lines > 0 then
        out[#out + 1] = "\\ No newline at end of file"
    end
    for _, l in ipairs(new_lines) do
        out[#out + 1] = "+" .. l
    end
    if new_no_eol and #new_lines > 0 then
        out[#out + 1] = "\\ No newline at end of file"
    end
    return table.concat(out, "\n") .. "\n"
end

local function buffer_line_ending(buf, line, text, line_count, file_eol)
    if line == line_count then
        return file_eol
    end
    local eol_len = geul.buf.line_start_byte(buf, line) - geul.buf.line_start_byte(buf, line - 1) - #text
    return eol_len == 2 and "\r\n" or "\n"
end

-- Applies a patch to the index through a temporary file in the git dir.
local function apply_patch(repo, patch, reverse)
    local file = path.join(repo.gitdir, "geul-hunk.patch")
    local ok, err = geul.fs.write(file, patch)
    if not ok then
        return false, tostring(err)
    end
    local args = { "apply", "--cached", "--unidiff-zero", "--whitespace=nowarn" }
    if reverse then
        args[#args + 1] = "--reverse"
    end
    args[#args + 1] = file
    local res = M.run(repo.root, args)
    pcall(geul.fs.remove, file)
    if res.status ~= 0 then
        return false, trim(res.stderr)
    end
    return true
end

function M.stage_hunk()
    local buf = geul.buf.current()
    local h, st = M.current_hunk(buf)
    if not h then
        notify("no unstaged hunk under the cursor")
        return
    end
    if not st.tracked or not st.index then
        notify("untracked file: stage it from :Git with s")
        return
    end
    local old = split_lines(st.index_raw)
    local index_no_eol = #old > 0 and st.index_raw:sub(-1) ~= "\n"
    if index_no_eol and h.old_count == 0 and h.old_start == #old then
        -- Include the preceding EOF line so the patch can add its separator.
        h = { old_start = h.old_start, old_count = 1, new_start = h.new_start - 1, new_count = h.new_count + 1 }
    end
    local old_lines = {}
    for i = h.old_start, h.old_start + h.old_count - 1 do
        old_lines[#old_lines + 1] = old[i]
    end
    local old_no_eol = index_no_eol and h.old_start + h.old_count - 1 == #old
    local new_lines = hunk_new_lines(buf, h)
    local total = geul.buf.line_count(buf)
    local new_no_eol = false
    for i, line in ipairs(new_lines) do
        local eol = buffer_line_ending(buf, h.new_start + i - 1, line, total, st.file_eol)
        new_no_eol = eol == ""
        if not new_no_eol and (st.index.patch_eol or eol) == "\r\n" then
            new_lines[i] = line .. "\r"
        end
    end
    local patch = M.hunk_patch(st.rel, h, old_lines, new_lines, old_no_eol, new_no_eol)
    local ok, err = apply_patch(st.repo, patch, false)
    if not ok then
        notify("stage failed: " .. tostring(err), "error")
        return
    end
    fetch_base(buf, true)
    M.refresh_status_buffers()
    notify("staged hunk")
end

--- Blame card for the cursor line (full commit message).
function M.blame_float()
    local buf = geul.buf.current()
    local st = S.bufs[buf]
    if not st then
        notify("no file in buffer or not tracked")
        return
    end
    if not st.blame then
        local res = M.run(st.repo.root, { "blame", "--porcelain", "--", st.rel })
        if res.status ~= 0 then
            notify("blame unavailable for " .. st.rel)
            return
        end
        st.blame = M.parse_blame(res.stdout or "", st.saved_eol)
    end
    local cur = geul.cursor.get(buf)
    local l1 = (cur and cur.line or 0) + 1
    local info = M.blame_info(buf, l1)
    local lines
    if not info or info.uncommitted then
        lines = { "Not committed yet" }
    else
        lines = {
            string.format("%s  %s %s", info.sha:sub(1, 8), info.author, info.mail or ""),
            string.format("%s (%s)", os.date("%Y-%m-%d %H:%M", info.time or 0), M.relative_time(info.time)),
            "",
        }
        local msg = M.run(st.repo.root, { "show", "-s", "--format=%B", info.sha })
        local body = (msg.status == 0 and msg.stdout ~= "") and msg.stdout or info.summary
        for _, l in ipairs(split_lines(trim(body))) do
            lines[#lines + 1] = l
        end
    end
    geul.ui.float({
        title = string.format("Blame · %s:%d", st.rel, l1),
        lines = lines,
        max_width = 80,
        max_height = 18,
    })
end

function M.toggle_line_blame()
    M.config.current_line_blame = not M.config.current_line_blame
    if M.config.current_line_blame then
        for buf, st in pairs(S.bufs) do
            if not st.blame and buffer_exists(buf) then
                fetch_blame(buf)
            end
        end
        M.show_line_blame(0)
    else
        clear_blame()
    end
    notify("inline blame " .. (M.config.current_line_blame and "on" or "off"))
end

---------------------------------------------------------------------------
-- Special buffers: output, show, log, blame
---------------------------------------------------------------------------

-- Reuses (or creates) a virtual `git://` buffer, shows it in the focused pane,
-- and fills it with `lines`.
local function scratch_buffer(name, lines, filetype)
    local vpath = "git://" .. name
    local buf = nil
    for _, id in ipairs(geul.buf.list()) do
        if geul.buf.path(id) == vpath then
            buf = id
            break
        end
    end
    if buf then
        geul.buf.set_active(buf)
    else
        buf = geul.buf.create_virtual("git", vpath, "", { filetype = filetype })
    end
    set_special_text(buf, table.concat(lines, "\n"))
    geul.extmark.clear(NS_STATUS, buf)
    geul.cursor.set(0, 0, buf)
    return buf
end

-- Colors diff-shaped lines (`+`, `-`, `@@`, headers) of a buffer.
local function highlight_diff_lines(buf, lines, first_line0)
    first_line0 = first_line0 or 0
    for i, l in ipairs(lines) do
        local line0 = first_line0 + i - 1
        local group
        if l:match("^diff %-%-git") or l:match("^index %x") or l:match("^%-%-%- ") or l:match("^%+%+%+ ") then
            group = "DiffHeader"
        elseif l:match("^@@") then
            group = "DiffHunk"
        elseif l:match("^%+") then
            group = "DiffAdd"
        elseif l:match("^%-") then
            group = "DiffDelete"
        elseif l:match("^commit %x+") then
            group = "GitHash"
        end
        if group and #l > 0 then
            local base = geul.buf.line_start_byte(buf, line0)
            geul.extmark.add_span(NS_STATUS, base, base + #l, group, 60, buf)
        end
    end
end

local function back_keymap(buf, fallback_buf)
    geul.keymap.set("n", "q", function()
        if fallback_buf and buffer_exists(fallback_buf) then
            geul.buf.set_active(fallback_buf)
        elseif geul.pane.count() > 1 then
            geul.pane.close()
        else
            geul.cmd.exec("buffer.prev")
        end
    end, { buffer = buf, desc = "Git: close" })
end

-- Diff-shaped text (`git show`, `git diff`) in the one `git://show` buffer,
-- reused for every commit and diff so they do not pile up; `q` goes back.
local function show_diff_text(repo, lines, return_buf, rev)
    local buf = scratch_buffer("show", lines, "git")
    S.special[buf] = { repo = repo, kind = "show", rev = rev }
    highlight_diff_lines(buf, lines)
    back_keymap(buf, return_buf ~= buf and return_buf or nil)
    return buf
end

--- `git show <rev>` in the `git://show` buffer, with diff coloring.
function M.show_commit(repo, rev, return_buf)
    local res = M.run(repo.root, { "-c", "core.quotepath=off", "show", "--stat", "--patch", "--format=fuller", rev })
    if res.status ~= 0 then
        notify(trim(res.stderr), "error")
        return
    end
    return show_diff_text(repo, split_lines(res.stdout), return_buf, rev)
end

-- Result of a non-interactive `:Git <args>`: a notification when it is one
-- line, otherwise the command output panel (`:help messages`) under a
-- `:Git <args>` heading. `diff` and `show` go to the `git://show` buffer.
local function show_output(repo, args, res, return_buf)
    local text = (res.stdout or "") .. (res.stderr or "")
    local lines = split_lines(text)
    local ok = res.status == 0
    if #lines == 0 then
        notify(table.concat(args, " ") .. (ok and ": done" or (": exit " .. res.status)), ok and "info" or "error")
        return
    end
    if ok and (args[1] == "diff" or args[1] == "show") then
        show_diff_text(repo, lines, return_buf)
        return
    end
    if #lines == 1 then
        notify(lines[1], ok and "info" or "error")
        return
    end
    local title = ":Git " .. table.concat(args, " ") .. (ok and "" or ("  (exit " .. res.status .. ")"))
    -- Replaces the "git push …" note of a background run (an info note: the
    -- panel already shows a failure, and warnings would repeat it there).
    notify(table.concat(args, " ") .. (ok and ": done" or (": exit " .. res.status)))
    if geul.output then
        geul.output.show({ title = title, lines = lines, level = ok and "info" or "error" })
    else
        -- A Geul binary older than the output panel.
        local buf = scratch_buffer("output", lines, "git")
        S.special[buf] = { repo = repo, kind = "output" }
        back_keymap(buf, nil)
    end
end

---------------------------------------------------------------------------
-- Log
---------------------------------------------------------------------------

--- Graph log buffer (`:Git log [args]`, `<leader>gl`); `<CR>` shows a commit.
function M.open_log(extra)
    local repo = context_repo(0)
    if not repo then
        notify("not a git repository")
        return
    end
    local return_buf = geul.buf.current()
    local args = {
        "-c", "core.quotepath=off", "log", "--graph", "--decorate=short",
        "--format=%x1f%h%x1f%d%x1f%s%x1f%an%x1f%ar", "-n", tostring(M.config.log_limit),
    }
    for _, a in ipairs(extra or {}) do
        args[#args + 1] = a
    end
    local res = M.run(repo.root, args)
    if res.status ~= 0 then
        notify(trim(res.stderr), "error")
        return
    end
    local lines, rows = {}, {}
    for _, raw in ipairs(split_lines(res.stdout)) do
        local graph, sha, refs, subject, author, when = raw:match("^(.-)\31(%x+)\31(.-)\31(.-)\31(.-)\31(.*)$")
        if sha then
            refs = trim(refs)
            local text = graph .. sha .. " " .. (refs ~= "" and (refs .. " ") or "") .. subject
            local meta = string.format("  %s, %s", author, when)
            rows[#lines + 1] = {
                sha = sha,
                graph_len = #graph,
                refs_len = refs ~= "" and #refs or 0,
                subject_len = #subject,
                meta_len = #meta,
            }
            lines[#lines + 1] = text .. meta
        else
            lines[#lines + 1] = raw
            rows[#lines] = { graph_len = #raw }
        end
    end
    local buf = scratch_buffer("log", lines, "gitlog")
    S.special[buf] = { repo = repo, kind = "log", rows = rows }
    for i, l in ipairs(lines) do
        local r = rows[i]
        local base = geul.buf.line_start_byte(buf, i - 1)
        if r.graph_len > 0 then
            geul.extmark.add_span(NS_STATUS, base, base + r.graph_len, "GitGraph", 60, buf)
        end
        if r.sha then
            local p = base + r.graph_len
            geul.extmark.add_span(NS_STATUS, p, p + #r.sha, "GitHash", 60, buf)
            p = p + #r.sha + 1
            if r.refs_len > 0 then
                geul.extmark.add_span(NS_STATUS, p, p + r.refs_len, "GitRef", 60, buf)
                p = p + r.refs_len + 1
            end
            geul.extmark.add_span(NS_STATUS, base + #l - r.meta_len, base + #l, "GitDate", 60, buf)
        end
    end
    geul.keymap.set("n", "<CR>", function()
        local cur = geul.cursor.get(buf)
        local row = cur and rows[cur.line + 1]
        if row and row.sha then
            M.show_commit(repo, row.sha, buf)
        end
    end, { buffer = buf, desc = "Git: show commit" })
    back_keymap(buf, return_buf)
    return buf
end

---------------------------------------------------------------------------
-- Blame buffer
---------------------------------------------------------------------------

--- Annotated blame view of the current file (`:Git blame`).
function M.open_blame_buffer()
    local src = geul.buf.current()
    local st = S.bufs[src]
    if not st then
        notify("no file in buffer or not tracked")
        return
    end
    local res = M.run(st.repo.root, { "blame", "--porcelain", "--", st.rel })
    if res.status ~= 0 then
        notify(trim(res.stderr), "error")
        return
    end
    local b = M.parse_blame(res.stdout or "", st.saved_eol)
    st.blame = b
    local cur_line = (geul.cursor.get(src) or { line = 0 }).line
    local code = split_lines(b.base)
    local lines, shas = {}, {}
    local author_w = 14
    for i, text in ipairs(code) do
        local sha = b.line_sha[i] or ZERO_SHA
        local c = b.commits[sha] or {}
        local who, date
        if sha == ZERO_SHA then
            who, date = "Not committed", ""
        else
            who = c.author or "?"
            date = c.time and os.date("%Y-%m-%d", c.time) or ""
        end
        if utf8.len(who) and utf8.len(who) > author_w then
            who = who:sub(1, utf8.offset(who, author_w) - 1)
        end
        who = who .. string.rep(" ", author_w - (utf8.len(who) or #who))
        local prefix = string.format("%s %s %-10s │ ", sha:sub(1, 7), who, date)
        lines[i] = prefix .. text
        shas[i] = { sha = sha, prefix = #prefix, who = #who }
    end
    local buf = scratch_buffer("blame/" .. st.rel, lines, "gitblame")
    S.special[buf] = { repo = st.repo, kind = "blame", src = src }
    for i, row in ipairs(shas) do
        local base = geul.buf.line_start_byte(buf, i - 1)
        geul.extmark.add_span(NS_STATUS, base, base + 7, row.sha == ZERO_SHA and "GitDate" or "GitHash", 60, buf)
        geul.extmark.add_span(NS_STATUS, base + 8, base + 8 + row.who, "GitAuthor", 60, buf)
        geul.extmark.add_span(NS_STATUS, base + 8 + row.who, base + row.prefix, "GitDate", 60, buf)
    end
    geul.cursor.set(math.min(cur_line, math.max(#lines - 1, 0)), 0, buf)
    geul.keymap.set("n", "<CR>", function()
        local cur = geul.cursor.get(buf)
        local row = cur and shas[cur.line + 1]
        if row and row.sha ~= ZERO_SHA then
            M.show_commit(st.repo, row.sha, buf)
        end
    end, { buffer = buf, desc = "Git: show commit" })
    geul.keymap.set("n", "o", function()
        local cur = geul.cursor.get(buf)
        if buffer_exists(src) then
            geul.buf.set_active(src)
            geul.cursor.set(cur and cur.line or 0, 0, src)
        end
    end, { buffer = buf, desc = "Git: jump to line in file" })
    back_keymap(buf, src)
    return buf
end

---------------------------------------------------------------------------
-- Diff split
---------------------------------------------------------------------------

local function clear_diffsplit()
    local d = S.diffsplit
    if not d then
        return
    end
    pcall(geul.extmark.clear, NS_DIFF, d.work)
    pcall(geul.extmark.clear, NS_DIFF, d.old)
    S.diffsplit = nil
end

local FILLER = string.rep("╱", 48)

-- Colors both sides of a diff split and pads them with filler lines so hunks
-- line up. Re-run on every edit of the working buffer (live diff).
render_diffsplit = function()
    local d = S.diffsplit
    local st = d and S.bufs[d.work]
    if not st or not buffer_exists(d.work) or not buffer_exists(d.old) then
        clear_diffsplit()
        return
    end
    local index = d.use_index and (st.index or (st.tracked == false and d.empty_base))
    if index and d.base ~= index then
        d.base = index
        set_special_text(d.old, (d.base.text:gsub("\r\n", "\n"):gsub("\n$", "")))
    end
    local rev = geul.buf.revision(d.work)
    if d.rendered_rev == rev and d.rendered_base == d.base then
        return
    end
    d.rendered_rev, d.rendered_base = rev, d.base
    geul.extmark.clear(NS_DIFF, d.work)
    geul.extmark.clear(NS_DIFF, d.old)
    local hunks
    if st.index and st.rev == rev and st.hunk_base == st.index and d.base.text == st.index.text then
        hunks = st.hunks
    else
        hunks = buffer_hunks(d.work, d.base, st.file_eol)
    end
    local function paint(buf, start1, count, group, sign)
        for l = start1, start1 + count - 1 do
            local line = geul.buf.get_lines(buf, l - 1, l)[1]
            if line then
                local base = geul.buf.line_start_byte(buf, l - 1)
                if #line > 0 then
                    geul.extmark.add_span(NS_DIFF, base, base + #line, group, 70, buf)
                end
                geul.extmark.add_sign(NS_DIFF, l - 1, sign, group, 8, buf)
            end
        end
    end
    local function pad(buf, after1, n)
        if n <= 0 then
            return
        end
        for _ = 1, n do
            if after1 <= 0 then
                geul.extmark.add_virtual_line(NS_DIFF, 0, FILLER, "DiffFiller", true, buf)
            else
                geul.extmark.add_virtual_line(NS_DIFF, after1 - 1, FILLER, "DiffFiller", false, buf)
            end
        end
    end
    for _, h in ipairs(hunks) do
        local kind = hunk_kind(h)
        if kind == "add" then
            paint(d.work, h.new_start, h.new_count, "DiffAdd", "+")
            pad(d.old, h.old_start, h.new_count)
        elseif kind == "delete" then
            paint(d.old, h.old_start, h.old_count, "DiffDelete", "-")
            pad(d.work, h.new_start, h.old_count)
        else
            paint(d.old, h.old_start, h.old_count, "DiffChange", "~")
            paint(d.work, h.new_start, h.new_count, "DiffChange", "~")
            if h.new_count > h.old_count then
                pad(d.old, h.old_start + h.old_count - 1, h.new_count - h.old_count)
            elseif h.old_count > h.new_count then
                pad(d.work, h.new_start + h.new_count - 1, h.old_count - h.new_count)
            end
        end
    end
end

--- Side-by-side diff of the current file against the index (or `rev`).
function M.diffsplit(rev)
    local work = geul.buf.current()
    local st = S.bufs[work]
    if not st then
        notify("no file in buffer or not tracked")
        return
    end
    rev = (rev and rev ~= "") and rev or nil
    local empty_base = diff_base("")
    local base
    if rev then
        local res = M.run(st.repo.root, { "cat-file", "-p", rev .. ":" .. st.rel })
        base = res.status == 0 and diff_base(res.stdout, st.compare_eol) or empty_base
    else
        if use_batch() or not st.stamp or index_stamp(st.repo) ~= st.stamp then
            fetch_base(work, true)
        end
        base = st.index or empty_base
    end
    clear_diffsplit()
    local work_pane = geul.pane.current()
    local new_pane = geul.pane.split("vertical", work)
    geul.pane.focus(work_pane)
    local label = rev or "index"
    local old = scratch_buffer(string.format("%s/%s", label, st.rel),
        split_lines((base.text:gsub("\r\n", "\n"))), geul.buf.filetype(work))
    S.special[old] = { repo = st.repo, kind = "diff" }
    geul.keymap.set("n", "q", function()
        clear_diffsplit()
        if geul.pane.count() > 1 then
            geul.pane.close()
        end
    end, { buffer = old, desc = "Git: close diff" })
    geul.pane.focus(new_pane)
    S.diffsplit = { work = work, old = old, base = base, use_index = not rev, empty_base = empty_base }
    render_diffsplit()
    return old
end

---------------------------------------------------------------------------
-- Status buffer (fugitive-style)
---------------------------------------------------------------------------

local SECTION_TITLES = {
    untracked = "Untracked",
    unstaged = "Unstaged",
    staged = "Staged",
    unmerged = "Unmerged",
}
local STATUS_GROUP = {
    M = "GitStatusModified",
    T = "GitStatusModified",
    A = "GitStatusAdded",
    D = "GitStatusDeleted",
    R = "GitStatusRenamed",
    C = "GitStatusRenamed",
    U = "GitStatusConflict",
    ["?"] = "GitStatusUntracked",
}
local UNMERGED = { DD = true, AU = true, UD = true, UA = true, DU = true, AA = true, UU = true }

local function rename_separator(p)
    local quoted, i = false, 1
    while i <= #p do
        local c = p:sub(i, i)
        if c == '"' then
            quoted = not quoted
        elseif quoted and c == "\\" then
            i = i + 1
        elseif not quoted and p:sub(i, i + 3) == " -> " then
            return i
        end
        i = i + 1
    end
end

--- Parses `git status --porcelain=v1 -b` into a model.
function M.parse_status(out)
    local model = { untracked = {}, unstaged = {}, staged = {}, unmerged = {} }
    for raw in out:gmatch("([^\n]*)\n") do
        local line = raw:gsub("\r$", "")
        if line:sub(1, 3) == "## " then
            local h = line:sub(4)
            local initial = h:match("^No commits yet on (.+)$") or h:match("^Initial commit on (.+)$")
            if initial then
                model.head, model.initial = initial, true
            elseif h:match("^HEAD %(no branch%)") then
                model.head, model.detached = "HEAD", true
            else
                local branch, rest = h:match("^(.-)%.%.%.(%S+)")
                if branch then
                    model.head, model.upstream = branch, rest
                else
                    model.head = h:match("^(%S+)")
                end
                model.ahead = tonumber(h:match("ahead (%d+)")) or 0
                model.behind = tonumber(h:match("behind (%d+)")) or 0
                model.gone = h:match("%[gone%]") ~= nil
            end
        elseif #line >= 4 then
            local xy, p = line:sub(1, 2), line:sub(4)
            local x, y = xy:sub(1, 1), xy:sub(2, 2)
            local orig
            if x == "R" or x == "C" then
                local sep = rename_separator(p)
                if sep then
                    orig, p = unquote(p:sub(1, sep - 1)), p:sub(sep + 4)
                end
            end
            p = unquote(p)
            if xy == "??" then
                table.insert(model.untracked, { status = "?", path = p })
            elseif xy == "!!" then
                -- ignored
            elseif UNMERGED[xy] then
                table.insert(model.unmerged, { status = "U", path = p, xy = xy })
            else
                if x ~= " " then
                    table.insert(model.staged, { status = x, path = p, orig = orig })
                end
                if y ~= " " then
                    table.insert(model.unstaged, { status = y, path = p })
                end
            end
        end
    end
    return model
end

local function status_state(buf)
    return S.status[buf]
end

local function file_diff_lines(repo, section, entry)
    local args = { "-c", "core.quotepath=off", "diff", "--no-color", "--no-ext-diff" }
    if section == "staged" then
        args[#args + 1] = "--cached"
    end
    args[#args + 1] = "--"
    args[#args + 1] = entry.path
    if section == "untracked" then
        return {}
    end
    local res = M.run(repo.root, args)
    if res.status ~= 0 then
        return { trim(res.stderr) }
    end
    return split_lines(res.stdout)
end

-- The commit sections under the files, as fugitive shows them: "Unpushed to
-- <upstream>" and "Unpulled from <upstream>"; without an upstream (or with
-- one that is gone), "Unpushed to *": the commits on no remote branch. When
-- there is nothing to push or pull, the last few commits.
local function fetch_log_sections(stt)
    local m, repo = stt.model, stt.repo
    stt.logs = {}
    local function log(title, kind, args)
        local cmd = { "log", "--format=%h%x1f%s%x1f%ar", "-n", "256" }
        for _, a in ipairs(args) do
            cmd[#cmd + 1] = a
        end
        local res = M.run(repo.root, cmd)
        if res.status ~= 0 then
            return
        end
        local rows = {}
        for _, l in ipairs(split_lines(res.stdout)) do
            local sha, subject, when = l:match("^(%x+)\31(.-)\31(.*)$")
            if sha then
                rows[#rows + 1] = { sha = sha, subject = subject, when = when }
            end
        end
        if #rows > 0 then
            stt.logs[#stt.logs + 1] = { title = title, kind = kind, rows = rows }
        end
    end
    if m.initial then
        return
    end
    if m.upstream and not m.gone then
        if (m.ahead or 0) > 0 then
            log("Unpushed to " .. m.upstream, "unpushed", { m.upstream .. "..HEAD" })
        end
        if (m.behind or 0) > 0 then
            log("Unpulled from " .. m.upstream, "unpulled", { "HEAD.." .. m.upstream })
        end
    elseif trim(M.run(repo.root, { "remote" }).stdout) ~= "" then
        log("Unpushed to *", "unpushed", { "HEAD", "--not", "--remotes" })
    end
    if #stt.logs == 0 then
        log("Recent commits", "recent", { "-n", "5" })
    end
end

local function render_status(buf)
    local stt = status_state(buf)
    if not stt then
        return
    end
    local m = stt.model
    local lines, rows, spans, vts = {}, {}, {}, {}
    local function add(text, row)
        lines[#lines + 1] = text
        rows[#lines] = row
        return #lines
    end
    local function span(ln, s, e, group)
        spans[#spans + 1] = { ln, s, e, group }
    end

    local head = m.head or "?"
    if m.detached then
        local r = M.run(stt.repo.root, { "rev-parse", "--short", "HEAD" })
        head = r.status == 0 and ("(detached " .. trim(r.stdout) .. ")") or "(detached)"
    end
    local ln = add("Head: " .. head, { kind = "head" })
    span(ln, 0, 5, "GitStatusHead")
    span(ln, 6, 6 + #head, "GitStatusBranch")
    if m.upstream then
        local ab = ""
        if (m.ahead or 0) > 0 then
            ab = ab .. " ↑" .. m.ahead
        end
        if (m.behind or 0) > 0 then
            ab = ab .. " ↓" .. m.behind
        end
        ln = add("Push: " .. m.upstream .. ab, { kind = "head" })
        span(ln, 0, 5, "GitStatusHead")
        span(ln, 6, 6 + #m.upstream, "GitRef")
    end
    ln = add("Help: g?", { kind = "head" })
    span(ln, 0, #lines[ln], "GitStatusHelp")

    local any = false
    for _, section in ipairs({ "unmerged", "untracked", "unstaged", "staged" }) do
        local entries = m[section]
        if #entries > 0 then
            any = true
            add("", { kind = "blank" })
            local title = string.format("%s (%d)", SECTION_TITLES[section], #entries)
            ln = add(title, { kind = "section", section = section })
            span(ln, 0, #SECTION_TITLES[section], "GitStatusSection")
            span(ln, #SECTION_TITLES[section], #title, "GitStatusCount")
            for _, e in ipairs(entries) do
                local text = e.status .. " " .. (e.orig and (e.orig .. " -> ") or "") .. e.path
                ln = add(text, { kind = "file", section = section, entry = e })
                span(ln, 0, 1, STATUS_GROUP[e.status] or "GitStatusModified")
                if icons.enabled() then
                    local is_dir = e.path:sub(-1) == "/"
                    local glyph, group = icons.get(e.path, is_dir)
                    vts[#vts + 1] = { ln, 2, glyph .. " ", group }
                end
                local key = section .. "\0" .. e.path
                if stt.expanded[key] then
                    local dl = stt.diff_cache[key]
                    if not dl then
                        dl = file_diff_lines(stt.repo, section, e)
                        stt.diff_cache[key] = dl
                    end
                    local hunk = nil
                    local header = {}
                    for _, d in ipairs(dl) do
                        if d:match("^@@") then
                            hunk = { header = header, lines = {} }
                        end
                        if hunk then
                            table.insert(hunk.lines, d)
                        else
                            header[#header + 1] = d
                        end
                        local dln = add(d, { kind = "diff", section = section, entry = e, hunk = hunk })
                        if not hunk then
                            rows[dln].kind = "diffheader"
                        end
                    end
                end
            end
        end
    end
    if not any then
        add("", { kind = "blank" })
        ln = add("Nothing to commit, working tree clean", { kind = "info" })
        span(ln, 0, #lines[ln], "GitStatusHelp")
    end
    for _, sec in ipairs(stt.logs or {}) do
        add("", { kind = "blank" })
        local title = string.format("%s (%d)", sec.title, #sec.rows)
        ln = add(title, { kind = "logsection" })
        span(ln, 0, #sec.title, "GitStatusSection")
        span(ln, #sec.title, #title, "GitStatusCount")
        for _, r in ipairs(sec.rows) do
            ln = add(string.format("%s %s  (%s)", r.sha, r.subject, r.when), { kind = "commit", sha = r.sha, log = sec.kind })
            span(ln, 0, #r.sha, "GitHash")
            span(ln, #lines[ln] - #r.when - 2, #lines[ln], "GitDate")
        end
    end

    stt.rows = rows
    set_special_text(buf, table.concat(lines, "\n"))
    geul.extmark.clear(NS_STATUS, buf)
    for _, s in ipairs(spans) do
        local base = geul.buf.line_start_byte(buf, s[1] - 1)
        if s[3] > s[2] then
            geul.extmark.add_span(NS_STATUS, base + s[2], base + s[3], s[4], 60, buf)
        end
    end
    for _, v in ipairs(vts) do
        if v[3] ~= "" then
            local base = geul.buf.line_start_byte(buf, v[1] - 1)
            geul.extmark.add_virtual_text(NS_STATUS, base + v[2], v[3], v[4], false, buf)
        end
    end
    -- Diff lines inside the status buffer.
    for i, r in ipairs(rows) do
        if r.kind == "diff" or r.kind == "diffheader" then
            highlight_diff_lines(buf, { lines[i] }, i - 1)
        end
    end
end

-- Re-reads `git status` (and the commit sections when `with_logs`).
local function refresh_status(buf, with_logs)
    local stt = status_state(buf)
    if not stt then
        return
    end
    local res = M.run(stt.repo.root, { "-c", "core.quotepath=off", "--no-optional-locks", "status", "--porcelain=v1", "-b" })
    if res.status ~= 0 then
        notify(trim(res.stderr), "error")
        return
    end
    stt.model = M.parse_status(res.stdout)
    stt.diff_cache = {}
    if with_logs or not stt.logs then
        fetch_log_sections(stt)
    end
    local cur = geul.cursor.get(buf)
    render_status(buf)
    local n = geul.buf.line_count(buf)
    if cur then
        geul.cursor.set(math.min(cur.line, math.max(n - 1, 0)), 0, buf)
    end
end

function M.refresh_status_buffers(with_logs)
    for buf in pairs(S.status) do
        if buffer_exists(buf) then
            refresh_status(buf, with_logs)
        else
            S.status[buf] = nil
        end
    end
end

local function row_at_cursor(buf)
    local stt = status_state(buf)
    local cur = geul.cursor.get(buf)
    if not stt or not cur or not stt.rows then
        return nil, stt
    end
    return stt.rows[cur.line + 1], stt
end

local function move_to_first_file(buf)
    local stt = status_state(buf)
    for i, r in ipairs(stt and stt.rows or {}) do
        if r.kind == "file" then
            geul.cursor.set(i - 1, 0, buf)
            return
        end
    end
end

-- Repository-changing action from the status buffer: run it, then refresh the
-- status buffer and the signs of open files.
local function status_action(stt, args, quiet)
    local res = M.run(stt.repo.root, args)
    if res.status ~= 0 then
        notify(trim(res.stderr ~= "" and res.stderr or res.stdout), "error")
        return false
    end
    if not quiet then
        local msg = trim(res.stdout)
        if msg ~= "" then
            notify(split_lines(msg)[1])
        end
    end
    M.refresh_repo(stt.repo, true)
    M.refresh_status_buffers(true)
    return true
end

-- Hunk patch (with context) from an inline diff: the file header + one hunk.
local function inline_hunk_patch(row)
    local out = {}
    for _, l in ipairs(row.hunk.header) do
        out[#out + 1] = l
    end
    for _, l in ipairs(row.hunk.lines) do
        out[#out + 1] = l
    end
    return table.concat(out, "\n") .. "\n"
end

-- `git apply --cached` of `patch` (reversed to unstage). `--recount` lets
-- trimmed hunks (Visual line staging) keep their original `@@` counts.
local function apply_cached_patch(stt, patch, reverse)
    local file = path.join(stt.repo.gitdir, "geul-hunk.patch")
    local ok, err = geul.fs.write(file, patch)
    if not ok then
        notify(tostring(err), "error")
        return
    end
    local args = { "apply", "--cached", "--recount", "--whitespace=nowarn" }
    if reverse then
        args[#args + 1] = "--reverse"
    end
    args[#args + 1] = file
    status_action(stt, args, true)
    pcall(geul.fs.remove, file)
end

local function apply_inline_hunk(stt, row, reverse)
    apply_cached_patch(stt, inline_hunk_patch(row), reverse)
end

local function stage_args(entries)
    local args = { "add", "-A", "--" }
    for _, e in ipairs(entries) do
        args[#args + 1] = e.path
    end
    return args
end

-- `git reset` of staged entries (both sides of a rename); `git rm --cached`
-- before the first commit, when there is no HEAD to reset to.
local function unstage_args(stt, entries)
    local args
    if stt.model.initial then
        args = { "rm", "--cached", "-q", "-r", "--" }
    else
        args = { "reset", "-q", "--" }
    end
    for _, e in ipairs(entries) do
        args[#args + 1] = e.path
        if e.orig then
            args[#args + 1] = e.orig
        end
    end
    return args
end

function M.status_stage(buf)
    local row, stt = row_at_cursor(buf)
    if not row then
        return
    end
    if row.kind == "section" and (row.section == "unstaged" or row.section == "untracked" or row.section == "unmerged") then
        status_action(stt, stage_args(stt.model[row.section] or {}), true)
    elseif row.kind == "file" and row.section ~= "staged" then
        status_action(stt, stage_args({ row.entry }), true)
    elseif row.kind == "diff" and row.hunk and row.section == "unstaged" then
        apply_inline_hunk(stt, row, false)
    end
end

function M.status_unstage(buf)
    local row, stt = row_at_cursor(buf)
    if not row then
        return
    end
    if row.kind == "section" and row.section == "staged" then
        status_action(stt, unstage_args(stt, stt.model.staged), true)
    elseif row.kind == "file" and row.section == "staged" then
        status_action(stt, unstage_args(stt, { row.entry }), true)
    elseif row.kind == "diff" and row.hunk and row.section == "staged" then
        apply_inline_hunk(stt, row, true)
    end
end

function M.status_toggle(buf)
    local row = row_at_cursor(buf)
    if not row then
        return
    end
    if row.section == "staged" then
        M.status_unstage(buf)
    else
        M.status_stage(buf)
    end
end

-- Patch of the selected lines of inline-diff hunks. Unselected changes on the
-- side the patch applies to (the index's `-` lines when staging, its `+`
-- lines when unstaging with `--reverse`) become context; the others are
-- dropped. Returns nil when the selection holds no `+`/`-` line.
local function selected_lines_patch(hunks, reverse)
    local out, changed = {}, false
    local header_done = {}
    for _, h in ipairs(hunks) do
        if not header_done[h.hunk.header] then
            header_done[h.hunk.header] = true
            for _, l in ipairs(h.hunk.header) do
                out[#out + 1] = l
            end
        end
        out[#out + 1] = h.hunk.lines[1]
        local keep_prev = true
        for j = 2, #h.hunk.lines do
            local l = h.hunk.lines[j]
            local c = l:sub(1, 1)
            if c == "\\" then
                if keep_prev then
                    out[#out + 1] = l
                end
            elseif c == "+" or c == "-" then
                if h.selected[j] then
                    out[#out + 1] = l
                    changed = true
                    keep_prev = true
                elseif (c == "-") ~= (reverse == true) then
                    out[#out + 1] = " " .. l:sub(2)
                    keep_prev = true
                else
                    keep_prev = false
                end
            else
                out[#out + 1] = l
                keep_prev = true
            end
        end
    end
    return changed and (table.concat(out, "\n") .. "\n") or nil
end

-- Visual `s` / `u` / `-`: stage, unstage, or toggle every file in the
-- selection (a section header counts as all of its files); inside an inline
-- diff, just the selected lines.
function M.status_visual(buf, action)
    local stt = status_state(buf)
    local cur = geul.cursor.get(buf)
    geul.vim.feedkeys("<Esc>")
    if not stt or not stt.rows or not cur then
        return
    end
    local anchor = line_of_byte(buf, cur.anchor or cur.byte)
    local first, last = math.min(anchor, cur.line) + 1, math.max(anchor, cur.line) + 1

    -- Files of `section` are staged ("stage") or unstaged ("unstage"), or not touched.
    local function verb(section)
        if section == "staged" then
            return action ~= "stage" and "unstage" or nil
        end
        return action ~= "unstage" and "stage" or nil
    end
    local files = { stage = {}, unstage = {} }
    local seen = {}
    local function add_file(section, e)
        local v = verb(section)
        local key = section .. "\0" .. e.path
        if v and not seen[key] then
            seen[key] = true
            table.insert(files[v], e)
        end
    end
    for i = first, last do
        local r = stt.rows[i]
        if r and r.kind == "section" then
            for _, e in ipairs(stt.model[r.section] or {}) do
                add_file(r.section, e)
            end
        elseif r and r.kind == "file" then
            add_file(r.section, r.entry)
        end
    end

    -- Diff lines of files that are not staged whole: index of each row in its hunk.
    local hunks = { stage = {}, unstage = {} }
    local by_hunk = {}
    for i = first, last do
        local r = stt.rows[i]
        local v = r and r.kind == "diff" and r.hunk and verb(r.section)
        if v and not seen[r.section .. "\0" .. r.entry.path] then
            local h = by_hunk[r.hunk]
            if not h then
                h = { hunk = r.hunk, selected = {} }
                by_hunk[r.hunk] = h
                table.insert(hunks[v], h)
            end
            local j = 1
            while stt.rows[i - j] and stt.rows[i - j].hunk == r.hunk do
                j = j + 1
            end
            h.selected[j] = true
        end
    end
    local patches = {
        stage = selected_lines_patch(hunks.stage, false),
        unstage = selected_lines_patch(hunks.unstage, true),
    }

    if #files.stage > 0 then
        status_action(stt, stage_args(files.stage), true)
    end
    if #files.unstage > 0 then
        status_action(stt, unstage_args(stt, files.unstage), true)
    end
    if patches.stage then
        apply_cached_patch(stt, patches.stage, false)
    end
    if patches.unstage then
        apply_cached_patch(stt, patches.unstage, true)
    end
end

function M.status_toggle_diff(buf)
    local row, stt = row_at_cursor(buf)
    if not row or not row.entry then
        return
    end
    local key = row.section .. "\0" .. row.entry.path
    stt.expanded[key] = not stt.expanded[key] or nil
    local cur = geul.cursor.get(buf)
    render_status(buf)
    -- Keep the cursor on the file line.
    for i, r in ipairs(stt.rows) do
        if r.kind == "file" and r.entry and r.entry.path == row.entry.path and r.section == row.section then
            geul.cursor.set(i - 1, 0, buf)
            return
        end
    end
    if cur then
        geul.cursor.set(cur.line, 0, buf)
    end
end

-- Yes/No confirmation through a small picker ("No" is the default).
local function confirm(question, on_yes)
    geul.ui.picker({
        title = question,
        prompt = "Confirm > ",
        items = {
            { id = "no", label = "No, keep it" },
            { id = "yes", label = "Yes" },
        },
        on_select = function(item)
            if item and item.id == "yes" then
                on_yes()
            end
        end,
    })
end

function M.status_discard(buf)
    local row, stt = row_at_cursor(buf)
    if not row or row.kind ~= "file" then
        return
    end
    local e = row.entry
    if row.section == "untracked" then
        confirm("Delete untracked " .. e.path .. "?", function()
            local ok, err = geul.fs.remove(path.join(stt.repo.root, e.path))
            if not ok then
                notify(tostring(err), "error")
            end
            M.refresh_status_buffers()
        end)
    elseif row.section == "unstaged" then
        confirm("Discard changes to " .. e.path .. "?", function()
            if not status_action(stt, { "checkout", "--", e.path }, true) then
                return
            end
            for b, bst in pairs(S.bufs) do
                if bst.repo == stt.repo and bst.rel == e.path and not geul.buf.is_modified(b) then
                    local text = geul.fs.read(path.join(stt.repo.root, e.path))
                    if text then
                        bst.saved_eol = text:match("\r?\n$") or ""
                        -- set_text replaces the Rope body. The final EOL already
                        -- stored by Buffer::from_file is still appended on save.
                        local suffix = bst.file_eol or ""
                        if suffix ~= "" and text:sub(-#suffix) == suffix then
                            text = text:sub(1, -#suffix - 1)
                        end
                        geul.buf.set_text(b, text)
                        geul.buf.mark_saved(b)
                    end
                end
            end
        end)
    else
        notify("unstage it first (u), then discard with X")
    end
end

local function open_in_previous_pane(stt, file, line)
    if stt.return_pane and stt.return_pane ~= geul.pane.current() then
        local ok = geul.pane.focus(stt.return_pane)
        if not ok then
            stt.return_pane = nil
        end
    end
    geul.buf.open(file, line and { line = line, col = 0 } or nil)
end

function M.status_open(buf)
    local row, stt = row_at_cursor(buf)
    if not row then
        return
    end
    if row.kind == "commit" then
        M.show_commit(stt.repo, row.sha, buf)
    elseif row.kind == "file" or row.kind == "diff" or row.kind == "diffheader" then
        local p = row.entry.path
        if p:sub(-1) == "/" then
            require("geul.oil").open(path.join(stt.repo.root, p))
            return
        end
        local line = nil
        if row.kind == "diff" and row.hunk then
            local start = tonumber(row.hunk.lines[1]:match("^@@ %-%d+,?%d* %+(%d+)"))
            if start then
                -- Count new-side lines up to the cursor row within the hunk.
                local cur = geul.cursor.get(buf).line + 1
                local first = cur
                while first > 1 and stt.rows[first - 1] and stt.rows[first - 1].hunk == row.hunk do
                    first = first - 1
                end
                local n = start - 1
                for i = first + 1, cur do
                    local prefix = row.hunk.lines[i - first + 1]:sub(1, 1)
                    if prefix == "+" or prefix == " " then
                        n = n + 1
                    end
                end
                line = math.max(n, start, 1) - 1
            end
        end
        local root = stt.repo.root
        local rel_ws = repo_relative({ root = workspace_root() }, path.join(root, p))
        open_in_previous_pane(stt, rel_ws or path.join(root, p), line)
    end
end

-- Where `P` pushes a commit: the upstream's remote and branch, or the push
-- remote (`branch.<name>.pushRemote`, `remote.pushDefault`) and a branch of
-- the same name. Without either, the only remote (or `origin`). Returns
-- `remote, ref` or `nil, reason`.
local function push_destination(stt)
    local m = stt.model
    if m.detached or not m.head then
        return nil, "detached HEAD: no branch to push to"
    end
    local function config(key)
        local res = M.run(stt.repo.root, { "config", "--get", key })
        local value = res.status == 0 and trim(res.stdout) or ""
        return value ~= "" and value or nil
    end
    local upstream_remote = config("branch." .. m.head .. ".remote")
    local remote = config("branch." .. m.head .. ".pushRemote") or config("remote.pushDefault") or upstream_remote
    if not remote then
        local remotes = split_lines(trim(M.run(stt.repo.root, { "remote" }).stdout))
        for _, r in ipairs(remotes) do
            if r == "origin" then
                remote = r
            end
        end
        remote = remote or (#remotes == 1 and remotes[1] or nil)
    end
    if not remote or remote == "." then
        return nil, "no remote to push to (use :Git push <remote> <branch>)"
    end
    local merge = remote == upstream_remote and config("branch." .. m.head .. ".merge")
    return remote, merge or ("refs/heads/" .. m.head)
end

--- `P` in the status buffer: on an unpushed commit, push it (and the commits
--- before it) to the branch's remote; anywhere else, `git push`.
function M.status_push(buf)
    local row, stt = row_at_cursor(buf)
    if not stt then
        return
    end
    if not (row and row.kind == "commit") then
        return M.run_command(stt.repo, { "push" })
    end
    local m = stt.model
    if row.log == "unpulled" then
        notify(row.sha .. " is on " .. (m.upstream or "the remote") .. " but not in " .. (m.head or "HEAD") .. ": pull it first", "warn")
        return
    elseif row.log == "recent" and m.upstream and not m.gone then
        notify(row.sha .. " is already on " .. m.upstream)
        return
    end
    local remote, ref = push_destination(stt)
    if not remote then
        notify(ref, "warn")
        return
    end
    M.run_command(stt.repo, { "push", remote, row.sha .. ":" .. ref })
end

local STATUS_HELP = {
    "s      stage file / section / hunk under the cursor",
    "u      unstage file / section / hunk",
    "-      toggle staged",
    "         (in Visual mode: every selected file, or the selected diff lines)",
    "=      toggle inline diff",
    "X      discard changes (asks first)",
    "<CR>   open file (at the hunk line) or commit",
    "dv     diff split of the file",
    "cc     commit      ca  amend      ce  amend, keep message",
    "P      push: the commit under the cursor (and those before it), or the branch",
    "R      refresh     q   close",
}

local COMMIT_TEMPLATE_TAIL = {
    "# Please enter the commit message for your changes. Lines starting",
    "# with '#' will be ignored, and an empty message aborts the commit.",
    "# Write it with :w (or :wq); closing the buffer without writing aborts.",
    "#",
}

local function open_commit_buffer(stt, status_buf, amend, extra)
    if not amend and (not extra or #extra == 0) and #stt.model.staged == 0 then
        notify("nothing staged to commit (s stages the file under the cursor)", "warn")
        return
    end
    local lines = { "" }
    if amend then
        local res = M.run(stt.repo.root, { "log", "-1", "--format=%B" })
        if res.status == 0 then
            lines = split_lines(trim(res.stdout))
        end
    end
    lines[#lines + 1] = ""
    for _, l in ipairs(COMMIT_TEMPLATE_TAIL) do
        lines[#lines + 1] = l
    end
    lines[#lines + 1] = "# On branch " .. (stt.model.head or "?")
    lines[#lines + 1] = amend and "# Amending the last commit; changes to be committed:" or "# Changes to be committed:"
    local names = { M = "modified", A = "new file", D = "deleted", R = "renamed", C = "copied", T = "typechange" }
    for _, e in ipairs(stt.model.staged) do
        lines[#lines + 1] = string.format("#\t%-11s %s", (names[e.status] or e.status) .. ":", e.path)
    end
    lines[#lines + 1] = "#"

    local buf = nil
    local vpath = repo_virtual_path(stt.repo, "COMMIT_EDITMSG")
    for _, id in ipairs(geul.buf.list()) do
        if geul.buf.path(id) == vpath then
            buf = id
            break
        end
    end
    -- In its own split above the status buffer, as fugitive does, so the
    -- status stays open for pushing after the commit.
    local shown = buf and pane_showing(buf)
    if shown then
        geul.pane.focus(shown)
    else
        local status_pane = pane_showing(status_buf)
        if status_pane then
            geul.pane.focus(status_pane)
        end
        geul.pane.split("horizontal")
        if buf then
            geul.buf.set_active(buf)
        else
            buf = geul.buf.create_virtual("git", vpath, "", { filetype = "gitcommit" })
        end
        if status_pane then
            geul.pane.swap("up")
        end
    end
    geul.buf.set_text(buf, table.concat(lines, "\n"))
    geul.buf.mark_saved(buf)
    geul.cursor.set(0, 0, buf)
    S.commits[buf] = { buf = buf, repo = stt.repo, amend = amend, status_buf = status_buf, extra = extra }
    S.special[buf] = { repo = stt.repo, kind = "commit" }
    geul.extmark.clear(NS_STATUS, buf)
    for i, l in ipairs(lines) do
        if l:sub(1, 1) == "#" then
            local base = geul.buf.line_start_byte(buf, i - 1)
            geul.extmark.add_span(NS_STATUS, base, base + #l, "GitCommitComment", 60, buf)
        end
    end
    notify(amend and "amend: edit the message, then :w" or "write the message, then :w to commit")
    return buf
end

-- Closes the split of a finished (or abandoned) `COMMIT_EDITMSG` buffer,
-- drops the buffer, and puts the cursor in the status buffer, on the newest
-- unpushed commit. Runs after the `:w` (or `:wq`) that committed.
function M.close_commit_buffer(buf, status_buf)
    if buffer_exists(buf) then
        local pane = pane_showing(buf)
        if pane and geul.pane.count() > 1 then
            geul.pane.focus(pane)
            geul.pane.close()
        elseif pane and status_buf and buffer_exists(status_buf) then
            geul.buf.set_active(status_buf)
        end
        S.commits[buf] = nil
        geul.buf.delete(buf)
    end
    local status_pane = status_buf and buffer_exists(status_buf) and pane_showing(status_buf)
    if status_pane then
        geul.pane.focus(status_pane)
        local stt = status_state(status_buf)
        for i, r in ipairs(stt and stt.rows or {}) do
            if r.kind == "commit" then
                geul.cursor.set(i - 1, 0, status_buf)
                break
            end
        end
    end
end

--- Commits with the message in the `COMMIT_EDITMSG` buffer (its `:w`).
--- Returns `false, reason` when git refuses, which keeps `:wq` from closing it.
function M.finish_commit(buf)
    local c = S.commits[buf]
    if not c then
        return
    end
    local msg = {}
    for _, l in ipairs(geul.buf.get_lines(buf, 0, -1)) do
        if l:sub(1, 1) ~= "#" then
            msg[#msg + 1] = l
        end
    end
    local text = trim(table.concat(msg, "\n"))
    if text == "" then
        -- As git does: no commit, and the message split closes.
        S.commits[buf] = nil
        geul.buf.mark_saved(buf)
        notify("aborting commit due to empty commit message", "warn")
        S.closing_commit = { buf = buf, status_buf = c.status_buf }
        geul.cmd.exec("git.close_commit")
        return true
    end
    local file = path.join(c.repo.gitdir, "COMMIT_EDITMSG")
    local ok, err = geul.fs.write(file, text .. "\n")
    if not ok then
        notify(tostring(err), "error")
        return
    end
    local args = { "commit", "--cleanup=strip", "-F", file }
    if c.amend and not c.extra then
        args[#args + 1] = "--amend"
    end
    for _, flag in ipairs(c.extra or {}) do
        args[#args + 1] = flag
    end
    local res = M.run(c.repo.root, args)
    if res.status ~= 0 then
        return false, "commit failed: " .. trim(res.stderr ~= "" and res.stderr or res.stdout)
    end
    geul.buf.mark_saved(buf)
    S.commits[buf] = nil
    notify(split_lines(trim(res.stdout))[1] or "committed")
    local gens = {}
    for b, st in pairs(S.bufs) do
        gens[b] = st.blame_gen
    end
    M.refresh_repo(c.repo, true)
    -- Files in the commit already refetch their blame (their HEAD text moved);
    -- the rest still need a new summary after a message-only amend.
    for b, st in pairs(S.bufs) do
        if st.repo == c.repo and st.blame_gen == gens[b] and buffer_exists(b) then
            fetch_blame(b)
        end
    end
    if c.status_buf and buffer_exists(c.status_buf) then
        refresh_status(c.status_buf, true)
    end
    -- After the whole command: `:wq` closes the split itself first.
    S.closing_commit = { buf = buf, status_buf = c.status_buf }
    geul.cmd.exec("git.close_commit")
    return true
end

local function status_keymaps(buf)
    local function map(lhs, fn, desc)
        geul.keymap.set("n", lhs, function()
            fn(buf)
        end, { buffer = buf, desc = "Git: " .. desc })
    end
    map("s", M.status_stage, "stage")
    map("u", M.status_unstage, "unstage")
    map("-", M.status_toggle, "toggle staged")
    -- In Visual mode the keys act on every selected file (or diff line);
    -- without these, Vim's Visual `s` would delete the lines.
    for lhs, action in pairs({ s = "stage", u = "unstage", ["-"] = "toggle" }) do
        geul.keymap.set({ "v", "V", "vb" }, lhs, function()
            M.status_visual(buf, action)
        end, { buffer = buf, desc = "Git: " .. action .. " selection" })
    end
    map("=", M.status_toggle_diff, "toggle inline diff")
    map("X", M.status_discard, "discard changes")
    map("<CR>", M.status_open, "open")
    map("R", function(b)
        refresh_status(b, true)
    end, "refresh")
    map("r", function(b)
        refresh_status(b, true)
    end, "refresh")
    map("cc", function(b)
        open_commit_buffer(status_state(b), b, false)
    end, "commit")
    map("ca", function(b)
        open_commit_buffer(status_state(b), b, true)
    end, "amend")
    map("ce", function(b)
        status_action(status_state(b), { "commit", "--amend", "--no-edit" })
    end, "amend without editing")
    map("P", M.status_push, "push")
    map("dv", function(b)
        local row, stt = row_at_cursor(b)
        if row and row.entry then
            open_in_previous_pane(stt, path.join(stt.repo.root, row.entry.path))
            M.diffsplit(row.section == "staged" and "HEAD" or nil)
        end
    end, "diff split")
    map("g?", function()
        geul.ui.float({ title = "Git status", lines = STATUS_HELP, max_width = 70, max_height = 14 })
    end, "help")
    map("q", function(b)
        local stt = status_state(b)
        if stt and stt.split and geul.pane.count() > 1 then
            geul.pane.close()
        elseif stt and stt.return_buf and buffer_exists(stt.return_buf) then
            geul.buf.set_active(stt.return_buf)
        elseif geul.pane.count() > 1 then
            geul.pane.close()
        end
    end, "close")
end

--- Opens (or focuses and refreshes) the status buffer for the current repository.
function M.open_status()
    local repo = context_repo(0)
    if not repo then
        notify("not a git repository", "warn")
        return nil
    end
    local current = geul.buf.current()
    -- Already visible: focus and refresh.
    for buf, stt in pairs(S.status) do
        if buffer_exists(buf) and stt.repo == repo then
            for _, p in ipairs(geul.pane.list()) do
                if p.kind == "editor" and p.buffer == buf then
                    geul.pane.focus(p.id)
                    refresh_status(buf, true)
                    return buf
                end
            end
        end
    end
    local return_pane, return_buf = geul.pane.current(), current
    local reuse_pane = not is_file_buffer(current) or (geul.buf.line_count(current) <= 1
        and (geul.buf.get_lines(current, 0, 1)[1] or "") == "" and not geul.buf.path(current))
    if not reuse_pane then
        -- Below the file, like fugitive's `:Git` (a stacked split).
        geul.pane.split("horizontal")
    end
    local buf = nil
    for b, stt in pairs(S.status) do
        if buffer_exists(b) and stt.repo == repo then
            buf = b
            geul.buf.set_active(b)
            break
        end
    end
    if not buf then
        buf = geul.buf.create_virtual("git", repo_virtual_path(repo, "status"), "", { filetype = "gitstatus" })
    end
    S.status[buf] = S.status[buf] or { repo = repo, expanded = {}, diff_cache = {} }
    local stt = S.status[buf]
    stt.return_pane = (not reuse_pane) and return_pane or nil
    stt.return_buf = return_buf
    stt.split = not reuse_pane
    S.special[buf] = { repo = repo, kind = "status" }
    status_keymaps(buf)
    refresh_status(buf, true)
    publish_branch(buf, repo)
    move_to_first_file(buf)
    return buf
end

---------------------------------------------------------------------------
-- :Git
---------------------------------------------------------------------------

local INTERACTIVE = {
    rebase = { "-i", "--interactive" },
    add = { "-p", "--patch", "-i", "--interactive", "-e", "--edit" },
    checkout = { "-p", "--patch" },
    reset = { "-p", "--patch" },
    restore = { "-p", "--patch" },
    stash = { "-p", "--patch" },
    commit = { "-p", "--patch", "--interactive" },
}

local function has_flag(args, flags)
    for i = 2, #args do
        if args[i] == "--" then
            break
        end
        for _, f in ipairs(flags) do
            if args[i] == f then
                return true
            end
        end
    end
    return false
end

local function commit_has_message(args)
    for i = 2, #args do
        local a = args[i]
        if a == "--" then
            break
        end
        local option = a:match("^[^=]+")
        if a:match("^%-[mFC]") or option == "--message" or option == "--file" or option == "--reuse-message"
            or option == "--fixup" or option == "--no-edit" or option == "--dry-run" then
            return true
        end
    end
    return false
end

local function is_interactive(args)
    local sub = args[1]
    if sub == "mergetool" or sub == "difftool" or sub == "citool" then
        return true
    end
    return INTERACTIVE[sub] ~= nil and has_flag(args, INTERACTIVE[sub])
end

--- `:Git [args]`: status without arguments; commit/blame/log/diffsplit get
--- buffers; interactive commands run in a terminal split; the rest show output.
function M.git_command(argline)
    local args = split_args(argline or "")
    if #args == 0 then
        return M.open_status()
    end
    local repo = context_repo(0)
    if not repo then
        notify("not a git repository", "warn")
        return
    end
    local sub = args[1]
    if sub == "blame" and #args == 1 then
        return M.open_blame_buffer()
    elseif sub == "log" then
        return M.open_log({ table.unpack(args, 2) })
    elseif sub == "commit" and not commit_has_message(args) and not is_interactive(args) then
        local status_buf = M.open_status()
        local stt = status_buf and status_state(status_buf)
        if stt then
            local extra = #args > 1 and { table.unpack(args, 2) } or nil
            open_commit_buffer(stt, status_buf, has_flag(args, { "--amend" }), extra)
        end
        return
    elseif sub == "difftool" and #args == 1 then
        return M.diffsplit()
    end
    if is_interactive(args) then
        local cmd = { "git" }
        for _, a in ipairs(args) do
            cmd[#cmd + 1] = a
        end
        local id, err = geul.term.open({ command = cmd, cwd = repo.root, split = "horizontal" })
        if not id then
            notify(tostring(err), "error")
        end
        return
    end
    M.run_command(repo, args)
end

--- Runs a non-interactive git command (in the background when it can) and
--- shows its result: a notification, the command output panel, or the
--- `git://show` buffer for `diff` and `show`. Signs and status buffers
--- (with their commit sections) refresh afterwards.
function M.run_command(repo, args)
    local sub = args[1]
    local full = { "-c", "core.quotepath=off", "-c", "color.ui=never" }
    for _, a in ipairs(args) do
        full[#full + 1] = a
    end
    local return_buf = geul.buf.current()
    local function done(res)
        show_output(repo, args, res, return_buf)
        M.refresh_repo(repo)
        M.refresh_status_buffers(true)
    end
    local network = sub == "push" or sub == "pull" or sub == "fetch"
    if (use_jobs() or (network and use_backend_jobs())) and not (sub == "diff" or sub == "show") then
        notify("git " .. table.concat(args, " ") .. " …")
        run_async(repo.root, full, done)
    else
        done(M.run(repo.root, full))
    end
end

---------------------------------------------------------------------------
-- Setup
---------------------------------------------------------------------------

function M.setup()
    geul.off("geul.git")
    local group = { group = "geul.git" }

    geul.on("BufRead", function(ev)
        if ev and ev.buffer then
            M.attach(ev.buffer)
        end
    end, group)

    geul.on("BufWritePost", function(ev)
        if not (ev and ev.buffer) then
            return
        end
        local st = S.bufs[ev.buffer]
        if st then
            check_external_changes(ev.buffer)
            st.tracked = st.tracked or st.index ~= nil
            st.saved_eol = st.file_eol
            if st.saved_eol == "" then
                local total = geul.buf.line_count(ev.buffer)
                if total > 1 and geul.buf.line_start_byte(ev.buffer, total - 1) == geul.buf.line_start_byte(ev.buffer, total) then
                    local line = geul.buf.get_lines(ev.buffer, total - 2, total - 1)[1] or ""
                    st.saved_eol = buffer_line_ending(ev.buffer, total - 1, line, total, st.file_eol)
                end
            end
            if M.config.current_line_blame then
                fetch_blame(ev.buffer)
            else
                st.blame = nil
            end
            M.update(ev.buffer)
        else
            M.attach(ev.buffer) -- `:w newname` into a repository
        end
    end, group)

    geul.on("BufWriteCmd", function(ev)
        if ev and ev.buffer and S.commits[ev.buffer] then
            local ok, err = M.finish_commit(ev.buffer)
            if ok == false then
                error(err, 0) -- the write fails, so `:wq` keeps the message
            end
        end
    end, group)
    geul.cmd.register("git.close_commit", function()
        local c = S.closing_commit
        S.closing_commit = nil
        if c then
            M.close_commit_buffer(c.buf, c.status_buf)
        end
    end, { desc = "Git: close the COMMIT_EDITMSG split after committing" })

    geul.on("TextChanged", function(ev)
        if not (ev and ev.buffer) then
            return
        end
        if M.config.live and S.bufs[ev.buffer] then
            M.update(ev.buffer)
        end
        if S.diffsplit and S.diffsplit.work == ev.buffer then
            render_diffsplit()
        end
    end, group)

    geul.on("CursorMoved", function(ev)
        if ev and ev.buffer and (S.bufs[ev.buffer] or S.blame_shown) then
            M.show_line_blame(ev.buffer)
        end
    end, group)

    geul.on("ModeChanged", function(ev)
        if not ev then
            return
        end
        if ev.to == "i" or ev.to == "R" then
            clear_blame()
        elseif ev.from == "i" or ev.from == "R" then
            M.show_line_blame(0)
        end
    end, group)

    geul.on("PaneFocusChanged", function()
        local buf = geul.buf.current()
        check_external_changes(buf, true)
        M.show_line_blame(buf)
    end, group)

    geul.on("BufDelete", function(ev)
        if not (ev and ev.buffer) then
            return
        end
        S.bufs[ev.buffer] = nil
        S.status[ev.buffer] = nil
        S.special[ev.buffer] = nil
        if S.blame_shown == ev.buffer then
            S.blame_shown = nil
        end
        if S.commits[ev.buffer] then
            S.commits[ev.buffer] = nil
            notify("commit aborted")
        end
        if S.diffsplit and (S.diffsplit.work == ev.buffer or S.diffsplit.old == ev.buffer) then
            clear_diffsplit()
        end
    end, group)

    geul.cmd.ex("Git", function(args)
        M.git_command(args)
    end, { desc = "Git status, or run git <args>" })
    geul.cmd.ex("G", function(args)
        M.git_command(args)
    end, { desc = "Alias of :Git" })
    geul.cmd.ex("GitStatus", function()
        M.open_status()
    end, { desc = "Open the Git status buffer" })
    geul.cmd.ex("Gdiffsplit", function(args)
        M.diffsplit(args)
    end, { desc = "Diff the file against the index (or a revision) side by side" })
    geul.cmd.ex("Gvdiffsplit", function(args)
        M.diffsplit(args)
    end, { desc = "Alias of :Gdiffsplit" })
    geul.cmd.ex("GitBlame", function()
        M.blame_float()
    end, { desc = "Show Git blame for the cursor line" })
    geul.cmd.ex("GitHunk", function()
        M.preview_hunk()
    end, { desc = "Preview the Git hunk under the cursor" })

    local map = geul.keymap.set
    map("n", "<leader>gs", function() M.open_status() end, { desc = "Git status" })
    map("n", "<leader>gl", function() M.open_log() end, { desc = "Git log graph" })
    map("n", "]h", function() M.nav_hunk(1) end, { desc = "Next Git hunk" })
    map("n", "[h", function() M.nav_hunk(-1) end, { desc = "Previous Git hunk" })
    map("n", "<leader>hp", function() M.preview_hunk() end, { desc = "Git preview hunk" })
    map("n", "<leader>hs", function() M.stage_hunk() end, { desc = "Git stage hunk" })
    map("n", "<leader>hr", function() M.reset_hunk() end, { desc = "Git reset hunk" })
    map("n", "<leader>hb", function() M.blame_float() end, { desc = "Git blame line" })
    map("n", "<leader>Tb", function() M.toggle_line_blame() end, { desc = "Toggle Git inline blame" })

    -- Directory lookups are cheap; forget them so a fresh `git init` is noticed.
    S.dir_repo = {}
    publish_global_branch()
    clear_blame()
    for _, id in ipairs(geul.buf.list()) do
        if S.status[id] then
            status_keymaps(id)
            if S.status[id].model then
                pcall(render_status, id)
            end
        elseif S.bufs[id] then
            local st = S.bufs[id]
            if st.compare_eol == nil then
                remember_file_format(st)
            end
            if type(st.index) == "string" then
                st.index = diff_base(st.index_raw or st.index, st.compare_eol)
            end
            st.rendered = false -- `:reload` cleared the decorations
            M.update(id)
        else
            M.attach(id)
        end
    end
    M.show_line_blame(0)
    if S.diffsplit then
        local d = S.diffsplit
        local st = S.bufs[d.work]
        if st then
            d.base = d.base or diff_base(d.old_text or "", st.compare_eol)
            d.rendered_rev = nil
            render_diffsplit()
        end
    end
end

return M
