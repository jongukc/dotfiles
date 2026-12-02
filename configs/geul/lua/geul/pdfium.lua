-- PDFium is the library that renders PDFs. Geul does not build it; packages
-- bundle it, and otherwise this offers to download the pinned, checksum-verified
-- build (`geul --install-pdfium`, the same as `:PdfiumInstall`) the first time a
-- PDF cannot open without it.
local M = {}

local downloading = false

--- True when `err` (from `geul.pdf.open`) means PDFium is not installed.
function M.is_missing(err)
    return type(err) == "string" and err:find("PDFium shared library unavailable", 1, true) ~= nil
end

local function install(on_ready)
    local exe = geul.host.exe_path()
    if not exe then
        geul.notify("PDFium: cannot find the geul executable; run :PdfiumInstall", "error")
        return
    end
    downloading = true
    geul.notify("Downloading PDFium (about 4 MB)...")
    local id, err = geul.host.spawn(exe, { "--install-pdfium" }, {
        on_exit = function(res)
            downloading = false
            if res.status == 0 and geul.pdf.retry_pdfium() then
                geul.notify("PDFium installed")
                if on_ready then
                    on_ready()
                end
            else
                local why = (res.stderr or ""):gsub("%s+$", "")
                geul.notify("PDFium install failed: " .. why, "error")
            end
        end,
    })
    if not id then
        downloading = false
        geul.notify("PDFium install failed: " .. tostring(err), "error")
    end
end

--- Asks to download PDFium, then calls `on_ready()` once it works.
function M.offer_install(on_ready)
    if downloading then
        geul.notify("PDFium is already downloading")
        return
    end
    geul.ui.picker({
        title = "PDFium, the PDF renderer, is not installed",
        prompt = "PDFium > ",
        items = {
            { id = "yes", label = "Download it (about 4 MB from github.com/bblanchon/pdfium-binaries, checksum-verified)" },
            { id = "no", label = "Not now" },
        },
        on_select = function(item)
            if item and item.id == "yes" then
                install(on_ready)
            end
        end,
    })
end

--- `geul.pdf.open` that offers to install PDFium when it is missing and then
--- retries. Returns what `geul.pdf.open` returned.
function M.open(path, opts, after_open)
    local id, err = geul.pdf.open(path, opts)
    if not id and M.is_missing(err) then
        M.offer_install(function()
            local again = geul.pdf.open(path, opts)
            if again and after_open then
                after_open(again)
            end
        end)
    elseif id and after_open then
        after_open(id)
    end
    return id, err
end

return M
