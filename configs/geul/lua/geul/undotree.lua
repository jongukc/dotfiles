-- Pure-Lua branching UndoTree pane (`PLAN.md` Section 4 #7 & M4).
-- `<leader>u` / `:UndoTree` opens a split displaying `geul-core`'s true
-- branching `UndoTree` DAG; press `<CR>` on any node to jump directly to it.

local M = {}

geul._undo_panes = geul._undo_panes or {}
local undo_panes = geul._undo_panes

local function render_tree(undo_buf_id, target_buf_id)
    local tree = geul.buf.undo_tree(target_buf_id)
    if not tree then
        geul.buf.set_text(undo_buf_id, "(no undo history)")
        geul.buf.mark_saved(undo_buf_id)
        return
    end

    local by_id = {}
    for _, node in ipairs(tree.nodes) do
        by_id[node.id] = node
    end

    local target_name = geul.buf.path(target_buf_id) or ("buf#" .. target_buf_id)
    local lines = {
        "UndoTree · " .. target_name,
        "Keys: [Enter] jump to node  [r] refresh  [q] close",
        string.rep("─", 48),
    }
    local line_to_node = {}

    local stack = { { id = 0, prefix = "" } }
    while #stack > 0 do
        local entry = table.remove(stack)
        local node = by_id[entry.id]
        if node then
            local cur_mark = (node.id == tree.current) and "*" or " "
            local save_mark = (node.id == tree.saved) and " [S]" or ""
            line_to_node[#lines] = node.id
            lines[#lines + 1] = string.format(
                "%s%s%s #%d%s  %s",
                entry.prefix,
                entry.branch or "",
                cur_mark,
                node.id,
                save_mark,
                node.summary or ""
            )

            local prefix = entry.child_prefix or entry.prefix
            local children = node.children or {}
            if #children == 1 then
                stack[#stack + 1] = { id = children[1], prefix = prefix }
            elseif #children > 1 then
                for i = #children, 1, -1 do
                    local last = i == #children
                    stack[#stack + 1] = {
                        id = children[i],
                        prefix = prefix,
                        branch = last and "└─ " or "├─ ",
                        child_prefix = prefix .. (last and "   " or "│  "),
                    }
                end
            end
        end
    end

    undo_panes[undo_buf_id] = {
        target_buf = target_buf_id,
        line_to_node = line_to_node,
    }
    geul.buf.set_text(undo_buf_id, table.concat(lines, "\n"))
    geul.buf.mark_saved(undo_buf_id)

    -- Highlight current (*) and saved ([S]) nodes cleanly
    geul.extmark.clear("undotree", undo_buf_id)
    for l0, nid in pairs(line_to_node) do
        if nid == tree.current or nid == tree.saved then
            local base = geul.buf.line_start_byte(undo_buf_id, l0)
            local current = nid == tree.current
            geul.extmark.add_span("undotree", base, base + #lines[l0 + 1],
                current and "UndoCurrent" or "UndoSaved", current and 120 or 110, undo_buf_id)
        end
    end
end

local function close(undo_buf_id)
    local st = undo_panes[undo_buf_id]
    if not geul.pane.close() and st then
        geul.buf.set_active(st.target_buf)
    end
    undo_panes[undo_buf_id] = nil
    geul.buf.delete(undo_buf_id)
end

local function bind_keys(undo_buf_id)
    geul.keymap.set("n", "<CR>", function()
        local st = undo_panes[undo_buf_id]
        if not st then
            return
        end
        local cur = geul.cursor.get(undo_buf_id)
        if not cur then
            return
        end
        local node_id = st.line_to_node[cur.line]
        if node_id ~= nil then
            if geul.buf.goto_undo(st.target_buf, node_id) then
                render_tree(undo_buf_id, st.target_buf)
                geul.notify("UndoTree: jumped to state #" .. tostring(node_id))
            end
        end
    end, { buffer = undo_buf_id, desc = "UndoTree: jump to state" })

    geul.keymap.set("n", "r", function()
        local st = undo_panes[undo_buf_id]
        if st then
            render_tree(undo_buf_id, st.target_buf)
        end
    end, { buffer = undo_buf_id, desc = "UndoTree: refresh" })

    geul.keymap.set("n", "q", function()
        close(undo_buf_id)
    end, { buffer = undo_buf_id, desc = "UndoTree: close pane" })
end

local function find_pane(target_buf_id)
    for _, pane in ipairs(geul.pane.list()) do
        local buf = pane.buffer
        if buf and geul.buf.kind(buf) == "virtual:undotree" then
            local st = undo_panes[buf]
            if not target_buf_id or (st and st.target_buf == target_buf_id) then
                return pane.id, buf
            end
        end
    end
end

function M.open(target_buf_id)
    target_buf_id = target_buf_id or geul.buf.current()
    if target_buf_id == 0 then
        target_buf_id = geul.buf.current()
    end
    if geul.buf.kind(target_buf_id) == "virtual:undotree" then
        return target_buf_id
    end
    local pane, undo_buf_id = find_pane(target_buf_id)
    if pane then
        geul.pane.focus(pane)
    else
        geul.pane.split("vertical")
        undo_buf_id = geul.buf.create_virtual(
            "undotree",
            "undotree://" .. tostring(target_buf_id),
            "",
            { filetype = "undotree" }
        )
        bind_keys(undo_buf_id)
    end
    render_tree(undo_buf_id, target_buf_id)
    return undo_buf_id
end

function M.setup()
    geul.off("geul.undotree")
    geul.on("BufDelete", function(ev)
        undo_panes[ev.buffer] = nil
        for id, st in pairs(undo_panes) do
            if st.target_buf == ev.buffer then
                undo_panes[id] = nil
            end
        end
    end, { group = "geul.undotree" })
    for _, id in ipairs(geul.buf.list()) do
        if geul.buf.kind(id) == "virtual:undotree" then
            bind_keys(id)
        end
    end
    geul.cmd.ex("UndoTree", function() M.open() end, { desc = "Open branching UndoTree pane" })
    geul.keymap.set("n", "<leader>u", function()
        local current = geul.buf.current()
        if geul.buf.kind(current) == "virtual:undotree" then
            close(current)
            return
        end
        local pane, buf = find_pane()
        if pane then
            geul.pane.focus(pane)
            close(buf)
        else
            M.open()
        end
    end, { desc = "Toggle UndoTree" })
end

return M
