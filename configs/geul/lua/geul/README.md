# `runtime/lua/geul/`

First-party Geul features live here as hot-reloadable Lua modules rather than
hardcoded Rust logic. None of these are loaded when launching `geul --clean`.

Modules (user documentation in `runtime/doc/`, `:help <topic>` in the editor):
- `syntax.lua` — filetype detection, external Tree-sitter `.so`/`.scm` loading (incl. private grammars), sticky context, AST-aware `TexFormatExpr`
- `vim.lua` — leader/keymaps, `gc`/`gcc` comments, auto-indent/auto-pairs policy per filetype (the Vim engine types them), `vim-sleuth`, multi-cursor bindings, `which-key`
- `icons.lua` — devicons-style Nerd Font file icons colored by theme groups (`IconBlue`, ...), plain-text fallback
- `oil.lua` — editable directory buffer (`<leader>e`, `:w` applies FS edits, `Enter` opens files or PDF pane) with permission/size/mtime/icon columns drawn as decorations
- `picker.lua` — telescope-style file, grep, buffer (incl. terminals and PDFs), help, keymap, command, and picker-of-pickers lists
- `git.lua` — live gitsigns-style signs (staged and unstaged), cached inline blame, hunk preview/stage/reset, fugitive-style `:Git` status/commit/log/blame and `:Gdiffsplit`
- `undotree.lua` — branching undo tree viewer (`<leader>u`)
- `ui.lua` — indent guides, inline color swatches, `TODO` highlights
- `markview.lua` — native GUI Markdown rendering using styled inline spans and virtual lines
- `lsp.lua` — server definitions, completion menu & snippet jumps, external format-on-save
- `autocomplete.lua` — completion popup as you type: buffer words at once, language-server items in the background (`geul.lsp.complete_async`)
- `latex.lua` — auto-build, `Ctrl+Shift+P` paper workspace, SyncTeX hooks, VimTeX text objects, PDF pane keys
- `korean_ime.lua` — built-in 2-beolsik Hangul automaton + Hanja table (`<F12>` / `<F9>`)
- `config_mode.lua` — `Ctrl+,` live config editing & hot-reload, `Ctrl+Shift+O` workspace picker
