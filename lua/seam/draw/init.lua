-- Rows: a line of text built from pieces with their highlights, put into a
-- scratch buffer as lines and marks; and the pieces both screens draw.
local api = vim.api
local code = require 'seam.code'
local cut = require 'seam.cut'
local index = require 'seam.index'
local theme = require 'seam.theme'
local M = {}

M.ns = api.nvim_create_namespace 'seam'
local ns_cursor = api.nvim_create_namespace 'seam.cursor'
-- buffer -> the meta of each row put in it, for what `at` reads
local metas = {}

local function width(s)
  if s:find '[\128-\255]' then
    return api.nvim_strwidth(s)
  end
  return #s
end

local Row = {}
Row.__index = Row

--- A row; `meta` says what it stands for, to the code that moves over it.
---@param meta? table
---@return table
function M.row(meta)
  return setmetatable({ t = {}, h = {}, b = 0, w = 0, meta = meta or {} }, Row)
end

function Row:add(s, hl, prio)
  if not s or s == '' then
    return self
  end
  self.t[#self.t + 1] = s
  if hl then
    self.h[#self.h + 1] = { self.b, self.b + #s, hl, prio }
  end
  self.b = self.b + #s
  self.w = self.w + width(s)
  return self
end

--- Pad to display column `col`.
function Row:to(col)
  local n = col - self.w
  if n > 0 then
    self.t[#self.t + 1] = string.rep(' ', n)
    self.b, self.w = self.b + n, col
  end
  return self
end

function Row:text()
  return table.concat(self.t)
end

---@param n integer
---@param word string
---@return string
function M.plural(n, word)
  return n .. ' ' .. word .. (n == 1 and '' or 's')
end

--- `s` cut to `w` display columns, ending in … when cut.
---@param s string
---@param w integer
---@return string
function M.trunc(s, w)
  if w <= 1 then
    return ''
  end
  if width(s) <= w then
    return s
  end
  return cut.first(s, w - 1) .. '…'
end

--- A contract's name in the shape of its kind: `fn()`, `<Component>`, `Type`.
---@param c table
---@return string
function M.shape(c)
  if c.kind == 'function' then
    return c.name .. '()'
  elseif c.kind == 'component' then
    return '<' .. c.name .. '>'
  end
  return c.name
end

---@param name string
---@return integer
function M.scratch(name)
  local b = api.nvim_create_buf(false, true)
  vim.bo[b].bufhidden = 'hide'
  vim.bo[b].buftype = 'nofile'
  vim.bo[b].swapfile = false
  vim.bo[b].modifiable = false
  vim.bo[b].tabstop = 2
  pcall(api.nvim_buf_set_name, b, 'seam://' .. name .. '/' .. b)
  return b
end

-- the marks of row `r` that only colour it, on 0-based row `row0` of `buf`
local function colour(buf, row0, r)
  -- those it left for now, `r.late`, a function that gives them
  if r.late then
    vim.list_extend(r.h, r.late())
    r.late = nil
  end
  for _, h in ipairs(r.h) do
    local e = math.min(h[2], r.b)
    if e > h[1] then
      api.nvim_buf_set_extmark(buf, M.ns, row0, h[1], { end_col = e, hl_group = h[3], priority = h[4] or 150 })
    end
  end
  if r.line_hl then
    api.nvim_buf_set_extmark(buf, M.ns, row0, 0, { line_hl_group = r.line_hl, priority = 90 })
  end
  -- a background to the window's edge that marks on the row draw over, as a diff's lines want
  if r.bg then
    api.nvim_buf_set_extmark(buf, M.ns, row0, 0, { end_row = row0 + 1, end_col = 0, hl_group = r.bg, hl_eol = true, priority = 90 })
  end
end

-- The first rows are coloured as they are put, the others as they come into view (code.paint_win):
-- a file of thousands of lines has tens of thousands of marks, and is put again on each key.
local AT_ONCE = 200

-- `rows` as the lines of `buf` from 0-based line `from` to its end, with their metas and the marks
-- that say where the lines are on the screen; the rows of copied code, and those not coloured yet,
-- by 0-based row
local function set(buf, from, rows)
  local lines = {}
  for i, r in ipairs(rows) do
    lines[i] = r:text()
  end
  vim.bo[buf].modifiable = true
  api.nvim_buf_set_lines(buf, from, -1, false, lines)
  vim.bo[buf].modifiable = false
  for _, ns in ipairs { M.ns, code.ns, ns_cursor } do
    api.nvim_buf_clear_namespace(buf, ns, from, -1)
  end
  local codes, bare = {}, {}
  for i, r in ipairs(rows) do
    local row0 = from + i - 1
    metas[buf][row0 + 1] = r.meta
    if i <= AT_ONCE then
      colour(buf, row0, r)
    else
      bare[row0] = r
    end
    for _, v in ipairs(r.virt or {}) do
      if v[1] <= #lines[i] then
        local opts = { virt_text = type(v[2]) == 'table' and v[2] or { { v[2], v[3] or 'SeamVirt' } }, virt_text_pos = v[4] or 'inline' }
        if v[5] then
          opts.priority = v[5]
        end
        -- a type after a name in the code is on the ground of its line, a diff's green too
        opts.hl_mode = v[6] or opts.virt_text_pos == 'inline' and 'combine' or nil
        api.nvim_buf_set_extmark(buf, M.ns, row0, v[1], opts)
      end
    end
    -- rows under this one that are no line of the buffer: a note shown in place under its code
    if r.virt_lines then
      api.nvim_buf_set_extmark(buf, M.ns, row0, 0, { virt_lines = r.virt_lines })
    end
    -- a row over it that is no line of the buffer either: who uses what it declares
    if r.over then
      api.nvim_buf_set_extmark(buf, M.ns, row0, 0, { virt_lines = { r.over }, virt_lines_above = true })
    end
    if r.code then
      codes[row0] = r.code
    end
  end
  return codes, bare
end

--- Replace `buf`'s lines and marks with `rows`.
---@param buf integer
---@param rows table[]
function M.put(buf, rows)
  metas[buf] = {}
  local codes, bare = set(buf, 0, rows)
  code.track(buf, codes, bare, colour)
end

--- `rows` in `buf` from 0-based line `at` to its end, what is above it left
--- as it is, painted and all.
---@param buf integer
---@param at integer
---@param rows table[]
function M.append(buf, at, rows)
  local m = metas[buf]
  for i = #m, at + 1, -1 do
    m[i] = nil
  end
  local codes, bare = set(buf, at, rows)
  code.track_more(buf, at, codes, bare)
end

--- The meta row `lnum` of `buf` was drawn with.
---@param buf integer
---@param lnum integer 1-based
---@return table
function M.meta(buf, lnum)
  return (metas[buf] or {})[lnum] or {}
end

-- a span of copied code as a place: a line copied, its byte under `cur`
-- (the start of the copy when the cursor is left of it); a name, its
-- declaration
local function span_place(c, cur)
  if type(c[3]) == 'string' then
    return { path = c[1], line = c[2], name = c[3] }
  end
  return { path = c[1], line = c[2], col = c[3] + math.max(0, math.min((cur or c[4]) - c[4], c[5])) }
end

--- Where row `lnum` of `buf` is in the code, the cursor on byte `col`: the
--- place its row was drawn with; else the source line copied there, or the
--- declaration of the name under the cursor; else the file a row stands for;
--- else the first line or name copied onto it. Nil for a folder, a blank,
--- a title.
---@param buf integer
---@param lnum integer 1-based
---@param col integer 0-based
---@return seam.Place|nil
function M.at(buf, lnum, col)
  local meta = (metas[buf] or {})[lnum] or {}
  if meta.refs and #meta.refs > 0 then
    for _, rf in ipairs(meta.refs) do
      if col >= rf.s and col < rf.e then
        local t = rf.targets and rf.targets[1]
        if t and t.path then
          return { path = t.path, line = t.line or 1, name = t.name }
        end
      end
    end
  end
  if meta.at ~= nil then
    return meta.at or nil
  end
  local spans = code.spans(buf, lnum - 1)
  for _, c in ipairs(spans) do
    if col >= c[4] and col < c[4] + c[5] then
      return span_place(c, col)
    end
  end
  if meta.refs and #meta.refs > 0 then
    local best, best_d = nil, math.huge
    for _, rf in ipairs(meta.refs) do
      local d = col < rf.s and (rf.s - col) or (col - (rf.e - 1))
      if d < best_d then
        best, best_d = rf, d
      end
    end
    local t = best and best.targets and best.targets[1]
    if t and t.path then
      return { path = t.path, line = t.line or 1, name = t.name }
    end
  end
  if meta.kind == 'file' and meta.path then
    return { path = meta.path, line = 1 }
  elseif meta.kind == 'dir' then
    return nil
  end
  for _, c in ipairs(spans) do
    if type(c[3]) ~= 'string' then
      return span_place(c, col)
    end
  end
  return spans[1] and span_place(spans[1])
end

--- Light the line the cursor is on in `win`, every row it wraps to.
--- 'cursorline' leaves the indent of a wrapped row dark. `hl_eol` past its text too: the ground of a
--- diff's line, drawn to the edge the same way, would else be over it there.
---@param win integer
function M.cursor_line(win)
  local buf = api.nvim_win_get_buf(win)
  api.nvim_buf_clear_namespace(buf, ns_cursor, 0, -1)
  local r = api.nvim_win_get_cursor(win)[1] - 1
  api.nvim_buf_set_extmark(buf, ns_cursor, r, 0, { line_hl_group = 'CursorLine', priority = 95 })
  -- apart from the one before, whose highlight would be on every line it reaches, the next one too
  api.nvim_buf_set_extmark(buf, ns_cursor, r, 0, { end_row = r + 1, hl_group = 'CursorLine', hl_eol = true, strict = false, priority = 95 })
end

--- The line lit by cursor_line in `buf` no longer lit.
---@param buf integer
function M.cursor_clear(buf)
  if api.nvim_buf_is_valid(buf) then
    api.nvim_buf_clear_namespace(buf, ns_cursor, 0, -1)
  end
end

--- A path with its package in the package's hue, and `:line` when given.
---@param r table
---@param path string
---@param line? integer
---@param room? integer the columns it has: past them its first folders are `…`, the file and its line kept
function M.path(r, path, line, room)
  local tail = line and (':' .. line) or ''
  if room and api.nvim_strwidth(path .. tail) > room then
    local short = path
    while short:find('/.', 1) and api.nvim_strwidth('…/' .. short .. tail) > room do
      short = short:gsub('^[^/]*/', '', 1)
    end
    r:add('…/' .. short .. tail, 'SeamPath')
    return
  end
  local pkg = index.pkg_of(index.model(), path)
  if pkg ~= '.' then
    local prefix = pkg:match '^(.*/)' or ''
    r:add(prefix, 'SeamPath')
    r:add(pkg:match '[^/]+$', theme.hue(pkg).name)
    r:add(path:sub(#pkg + 1) .. tail, 'SeamPath')
  else
    r:add(path .. tail, 'SeamPath')
  end
end

--- What the filter keeps out of a column, said on a line already there: `n`
--- in red, `+n hidden`, and the key that shows why.
--- Nothing when it hides nothing.
---@param r table
---@param n integer
---@return table
function M.hidden(r, n)
  if n > 0 then
    r:add('   '):add('+' .. n .. ' hidden', 'SeamFilterHidden'):add('  F filter', 'SeamLabel')
  end
  return r
end

--- Tabs on row `r`: each name, the one shown lit.
---@param r table
---@param names string[]
---@param lit string|nil
---@return table r
function M.tabs(r, names, lit)
  for i, n in ipairs(names) do
    if i > 1 then
      r:add '   '
    end
    r:add(' ' .. n .. ' ', n == lit and 'SeamTab' or 'SeamLabel')
  end
  return r
end

return M
