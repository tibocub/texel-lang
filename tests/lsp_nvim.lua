-- Neovim as a real LSP client against `texelc lsp` (tests/lsp.sh runs this when nvim is installed):
--   nvim --headless -u NONE -l tests/lsp_nvim.lua TEXELC PROJECT_DIR
local texelc, proj = arg[1], arg[2]
local fails = 0
local function check(name, cond, detail)
  if cond then print("lsp (nvim): " .. name .. " ok") else fails = fails + 1; print("FAIL lsp (nvim): " .. name .. " " .. tostring(detail or "")) end
end
vim.filetype.add({ extension = { texel = "texel" } })
vim.cmd("edit " .. proj .. "/main.texel")
local buf = vim.api.nvim_get_current_buf()
vim.lsp.start({ name = "texelc", cmd = { texelc, "lsp" }, root_dir = proj })
vim.wait(5000, function() local c = vim.lsp.get_clients({ bufnr = buf })[1]; return c ~= nil and c.initialized end, 50)
local c = vim.lsp.get_clients({ bufnr = buf })[1]
check("the client attaches", c ~= nil)
if not c then os.exit(1) end
check("Neovim and the server agree on UTF-8 columns", c.offset_encoding == "utf-8", c.offset_encoding)
local function req(method, params)
  local res = vim.lsp.buf_request_sync(buf, method, params, 5000)
  if not res then return nil end
  for _, r in pairs(res) do return r.result end
end
local text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
local function find(needle, plus)
  local lnum = 0
  for line in (text .. "\n"):gmatch("(.-)\n") do
    local s = line:find(needle, 1, true)
    if s then return { line = lnum, character = s - 1 + (plus or 0) } end
    lnum = lnum + 1
  end
end
local td = { uri = vim.uri_from_bufnr(buf) }
local h = req("textDocument/hover", { textDocument = td, position = find("add(p.x", 1) })
check("hover shows the signature and the doc", h and h.contents.value:find("fn add(a: int, b: int): int", 1, true) and h.contents.value:find("Adds two numbers.", 1, true), vim.inspect(h))
local d = req("textDocument/definition", { textDocument = td, position = find("add(p.x", 1) })
check("definition", d and d[1].range.start.line == 7, vim.inspect(d))
local s = req("textDocument/documentSymbol", { textDocument = td })
local names = {}
for _, x in ipairs(s or {}) do table.insert(names, x.name) end
check("outline", table.concat(names, ",") == "add,Point,main", table.concat(names, ","))
local comp = req("textDocument/completion", { textDocument = td, position = find("p.total()", 2) })
local labels = {}
for _, i in ipairs(comp or {}) do table.insert(labels, i.label) end
table.sort(labels)
check("members after a dot", table.concat(labels, ",") == "total,x,y", table.concat(labels, ","))
local row = find("let n = add").line
vim.api.nvim_buf_set_lines(buf, row, row + 1, false, { "  let n: str = add(p.x, 3)" })
vim.wait(5000, function() return #vim.diagnostic.get(buf) > 0 end, 50)
local diags = vim.diagnostic.get(buf)
check("a type error shows as a diagnostic on its line", #diags == 1 and diags[1].lnum == row and diags[1].col == 15, vim.inspect(diags))
vim.api.nvim_buf_set_lines(buf, row, row + 1, false, { "  let n = add(p.x, 3)" })
vim.wait(5000, function() return #vim.diagnostic.get(buf) == 0 end, 50)
check("fixing it clears the diagnostic", #vim.diagnostic.get(buf) == 0)
vim.api.nvim_buf_set_lines(buf, row, row + 1, false, { "  let n = add(p.x, 3)   " })
vim.lsp.buf.format({ bufnr = buf, async = false })
check("formatting removes trailing spaces", vim.api.nvim_buf_get_lines(buf, row, row + 1, false)[1] == "  let n = add(p.x, 3)")
vim.cmd("silent! %bwipeout!")
os.exit(fails == 0 and 0 or 1)
