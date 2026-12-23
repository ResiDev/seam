-- Code panes: source files and their treesitter trees, lines copied into
-- rows with their highlight captures painted on as they come into view, and
-- the function a position sits in.
local api = vim.api
local M = {}

local site = vim.fn.expand '~/.local/share/nvim/site'
pcall(vim.treesitter.language.add, 'tsx', { path = site .. '/parser/tsx.so' })
pcall(vim.treesitter.language.add, 'typescript', { path = site .. '/parser/typescript.so' })
-- the queries live beside the parsers; --clean leaves site off the rtp
if not vim.o.runtimepath:find(site, 1, true) then
  vim.opt.runtimepath:append(site)
end

M.root = nil
M.ns = api.nvim_create_namespace 'seam_code'
local files = {}
-- buffer -> { rows = row0 -> code, painted = row0 -> true, bare = row0 -> draw row, colour }: the
-- rows of copied code, those painted, and those whose own marks `colour` has yet to set
local shown = {}

function M.reset()
  files = {}
end

local function lang_of(path)
  if path:match '%.tsx$' or path:match '%.jsx?$' then
    return 'tsx'
  elseif path:match '%.[mc]?ts$' then
    return 'typescript'
  end
end

---@return { lines: string[], lang: string|nil, caps: table, text: string|nil, root: any }
function M.file(path)
  local P = files[path]
  if P then
    return P
  end
  local ok, lines = pcall(vim.fn.readfile, M.root .. '/' .. path)
  P = { lines = ok and lines or {}, lang = lang_of(path), caps = {} }
  files[path] = P
  return P
end

--- Another version of a file, git's say, read as files are under `key`:
--- its lines, coloured as `path` is.
---@param key string
---@param path string
---@param lines string[]
function M.virtual(key, path, lines)
  files[key] = { lines = lines, lang = lang_of(path), caps = {} }
end

--- Is `key` read already, a file or another version of one?
---@param key string
---@return boolean
function M.has(key)
  return files[key] ~= nil
end

local function tree(P)
  if P.root == nil then
    P.root = false
    if P.lang then
      P.text = table.concat(P.lines, '\n')
      local ok, parser = pcall(vim.treesitter.get_string_parser, P.text, P.lang, { injections = { [P.lang] = '' } })
      if ok then
        local okp, trees = pcall(parser.parse, parser)
        if okp and trees[1] then
          P.root = trees[1]:root()
        end
      end
    end
  end
  return P.root or nil
end

--- A file's treesitter tree and the text it parsed, nil when it does not.
---@param path string
---@return any|nil root, string|nil text
function M.tree(path)
  local P = M.file(path)
  local root = tree(P)
  return root, P.text
end

-- the captures of rows r0..r1 (0-based), cached per row
local function captures(P, r0, r1)
  local root = tree(P)
  -- asked for here, not where the file is parsed: the first of a session is compiled, a tenth
  -- of a second, and a screen with no code on it has no use for it
  local q = root and vim.treesitter.query.get(P.lang, 'highlights')
  if not q then
    return
  end
  local s, e
  for r = r0, r1 do
    if not P.caps[r] then
      s = s or r
      e = r
    end
  end
  if not s then
    return
  end
  for r = s, e do
    P.caps[r] = {}
  end
  for id, node, meta in q:iter_captures(root, P.text, s, e + 1) do
    local name = q.captures[id]
    if name ~= 'spell' and name ~= 'nospell' and name:sub(1, 1) ~= '_' and name ~= 'conceal' then
      local sr, sc, er, ec = node:range()
      local prio = tonumber(meta and (meta.priority or (meta[id] and meta[id].priority))) or 100
      for r = math.max(sr, s), math.min(er, e) do
        local a = r == sr and sc or 0
        local b = r == er and ec or #(P.lines[r + 1] or '')
        if b > a then
          local list = P.caps[r]
          list[#list + 1] = { a, b, '@' .. name .. '.' .. P.lang, prio }
        end
      end
    end
  end
  -- the later pattern wins a range, as in the highlighter; two marks of one
  -- priority on one range are drawn in no promised order
  for r = s, e do
    local list, seen, keep = P.caps[r], {}, {}
    for i = #list, 1, -1 do
      local c = list[i]
      local k = c[1] .. ':' .. c[2] .. ':' .. c[4]
      if not seen[k] then
        seen[k] = true
        table.insert(keep, 1, c)
      end
    end
    P.caps[r] = keep
  end
end

-- Copy the captures of source line `lnum` (1-based) from byte `from` onto
-- buffer row `row` at byte column `dst`, its comments as `comment` when given.
local function paint(buf, row, path, lnum, from, dst, len, comment)
  local P = M.file(path)
  if type(from) == 'string' then
    -- a name: where its line names it, looked for only once it is in view
    local at = (P.lines[lnum] or ''):find('%f[%w_$]' .. vim.pesc(from) .. '%f[^%w_$]')
    if not at then
      return
    end
    from = at - 1
  end
  captures(P, lnum - 1, lnum - 1)
  local list = P.caps[lnum - 1]
  if not list then
    return
  end
  for _, c in ipairs(list) do
    local a, b = math.max(c[1], from), math.min(c[2], from + len)
    if b > a then
      local hl = comment and c[3]:find '^@comment' and comment or c[3]
      pcall(api.nvim_buf_set_extmark, buf, M.ns, row, dst + a - from, { end_col = dst + b - from, hl_group = hl, priority = c[4] })
    end
  end
end

--- Append source line `lnum` of `path` to row `r`, from its first non-blank
--- when `trim`, or from byte `trim` when it is a number; its captures are
--- painted when it comes into view.
---@param r table a draw row
---@param path string
---@param lnum integer
---@param trim? boolean|integer
---@param maxw? integer
---@return table r
function M.add(r, path, lnum, trim, maxw)
  local src = M.file(path).lines[lnum] or ''
  local from = type(trim) == 'number' and trim or trim and #(src:match '^%s*') or 0
  local text = src:sub(from + 1)
  if maxw and #text > maxw then
    text = text:sub(1, maxw)
  end
  r.code = r.code or {}
  r.code[#r.code + 1] = { path, lnum, from, r.b, #text }
  r:add(text)
  return r
end

--- The comments in the source lines on row `r` drawn as `hl`, whatever the colour scheme has them as.
---@param r table a draw row
---@param hl string
function M.comments_as(r, hl)
  for _, c in ipairs(r.code or {}) do
    c[6] = hl
  end
end

--- Add `name` to row `r` coloured as its declaration on line `lnum` of `path`
--- is, from that line's captures, once in view; as `hl` until then, and where
--- the line does not name it. Cut to `maxw` it is plain `hl`.
---@param r table a draw row
---@param path string|nil
---@param lnum integer|nil
---@param name string
---@param hl string
---@param maxw integer
---@return table r
function M.add_name(r, path, lnum, name, hl, maxw)
  local w = api.nvim_strwidth(name)
  if not (path and lnum) or w > maxw then
    return r:add(w <= maxw and name or vim.fn.strcharpart(name, 0, maxw - 1) .. '…', hl)
  end
  r.code = r.code or {}
  r.code[#r.code + 1] = { path, lnum, name, r.b, #name }
  -- under the captures, for what they leave uncoloured
  return r:add(name, hl, 90)
end

--- The spans of copied code now in `buf`, by 0-based row, none painted yet; `bare`, the draw rows
--- that `colour` sets the marks of once they are in view.
---@param buf integer
---@param rows table<integer, table>
---@param bare table<integer, table>
---@param colour fun(buf: integer, row0: integer, r: table)
function M.track(buf, rows, bare, colour)
  shown[buf] = { rows = rows, painted = {}, bare = bare, colour = colour }
end

--- More of them, `rows` in place of what `buf` had from 0-based row `at` on.
---@param buf integer
---@param at integer
---@param rows table<integer, table>
---@param bare table<integer, table>
function M.track_more(buf, at, rows, bare)
  local C = shown[buf]
  for _, t in ipairs { C.rows, C.painted, C.bare } do
    for r in pairs(t) do
      if r >= at then
        t[r] = nil
      end
    end
  end
  for r, c in pairs(rows) do
    C.rows[r] = c
  end
  for r, x in pairs(bare) do
    C.bare[r] = x
  end
end

--- The spans of copied code on 0-based row `row0` of `buf`: each
--- `{ path, lnum, from, at, len }`, `from` the source byte the copy starts
--- at, or the name it copies, and `at` where it sits in the row.
---@param buf integer
---@param row0 integer
---@return table[]
function M.spans(buf, row0)
  local C = shown[buf]
  return C and C.rows[row0] or {}
end

--- `topfill` for `winrestview` with line `lnum` of `buf` first in view: 1 when a row that is no line
--- is drawn over it (seam.draw's `over`), which Vim leaves out of view otherwise. Asked for where
--- there is none, Vim draws a diff's filler.
---@param buf integer
---@param lnum integer
---@return integer
function M.fill(buf, lnum)
  for _, mark in ipairs(api.nvim_buf_get_extmarks(buf, -1, { lnum - 1, 0 }, { lnum - 1, -1 }, { details = true, type = 'virt_lines' })) do
    if mark[4].virt_lines_above then
      return 1
    end
  end
  return 0
end

-- lines out of view that cost less to read than another run of the query does
local GAP = 20

-- the line first in each window when it was last painted
local tops = {}

--- Colour the rows in view in `win`, copied code as its file is, and a screen above and below.
---@param win integer
function M.paint_win(win)
  if not api.nvim_win_is_valid(win) then
    return
  end
  local buf = api.nvim_win_get_buf(win)
  local C = shown[buf]
  if not C or (next(C.rows) == nil and next(C.bare) == nil) then
    return
  end
  local tb = api.nvim_win_call(win, function()
    return { vim.fn.line 'w0', vim.fn.line 'w$' }
  end)
  local top, bot = tb[1], tb[2]
  -- come back to the top, as with gg, Vim leaves out what is drawn over the first line; a scroll
  -- of one row down from there leaves it out too, and is not to be undone
  if top == 1 and (tops[win] or 1) > 1 and M.fill(buf, 1) == 1 then
    api.nvim_win_call(win, function()
      vim.fn.winrestview { topline = 1, topfill = 1 }
    end)
  end
  tops[win] = top
  local h = api.nvim_win_get_height(win)
  for r0 = math.max(top - 1 - h, 0), bot - 1 + h do
    if C.bare[r0] then
      C.colour(buf, r0, C.bare[r0])
      C.bare[r0] = nil
    end
  end
  -- each file's lines in view, read in as few runs of the query as have no long gap in them: a diff
  -- folded has lines from both ends of its file side by side
  local wanted = {}
  for r0 = math.max(top - 1 - h, 0), bot - 1 + h do
    if C.rows[r0] and not C.painted[r0] then
      for _, c in ipairs(C.rows[r0]) do
        local W = wanted[c[1]] or {}
        wanted[c[1]] = W
        W[#W + 1] = c[2] - 1
      end
    end
  end
  for path, W in pairs(wanted) do
    local P = M.file(path)
    table.sort(W)
    local s = 1
    for i = 1, #W do
      if not W[i + 1] or W[i + 1] - W[i] > GAP then
        captures(P, W[s], W[i])
        s = i + 1
      end
    end
  end
  for r0 = math.max(top - 1 - h, 0), bot - 1 + h do
    if C.rows[r0] and not C.painted[r0] then
      C.painted[r0] = true
      for _, c in ipairs(C.rows[r0]) do
        paint(buf, r0, c[1], c[2], c[3], c[4], c[5], c[6])
      end
    end
  end
end

local FN = {
  function_declaration = true,
  generator_function_declaration = true,
  method_definition = true,
  class_declaration = false,
}

--- The function a position sits in: nearest function, method, or arrow /
--- function expression assigned to a name; else the top-level statement.
--- Returns 1-based start and end lines.
function M.enclosing(path, line, col)
  local P = M.file(path)
  local root = tree(P)
  if not root then
    return line, line
  end
  local node = root:named_descendant_for_range(line - 1, math.max(col - 1, 0), line - 1, math.max(col - 1, 0))
  local top
  while node do
    local t = node:type()
    if FN[t] then
      break
    end
    if t == 'arrow_function' or t == 'function_expression' or t == 'function' then
      local p = node:parent()
      if p and (p:type() == 'variable_declarator' or p:type() == 'public_field_definition' or p:type() == 'pair') then
        if p:type() == 'variable_declarator' and p:parent() then
          node = p:parent()
          if node:parent() and node:parent():type() == 'export_statement' then
            node = node:parent()
          end
        else
          node = p
        end
        break
      end
    end
    local parent = node:parent()
    if parent and parent:type() == 'program' then
      top = node
      break
    end
    node = parent
  end
  node = node or top
  if not node then
    return line, line
  end
  local sr, _, er, ec = node:range()
  if ec == 0 and er > sr then
    er = er - 1
  end
  return sr + 1, er + 1
end

--- Underline `name` on a row of code: at byte `col` of its source line
--- `src` when it is there, else its first match on the line, else the name
--- written at `col`.
---@param r table a draw row
---@param text_start integer the byte the source line starts at in the row
---@param src string
---@param name string
---@param col? integer
---@param hl? string SeamUse unless given
function M.underline(r, text_start, src, name, col, hl)
  local at
  if col then
    if src:sub(col, col + #name - 1) == name then
      at = col
    elseif src:sub(col + 1, col + #name) == name then
      at = col + 1
    end
  end
  if not at then
    at = src:find('%f[%w_$]' .. vim.pesc(name) .. '%f[^%w_$]')
  end
  if not at and col then
    -- imported under another name: the name written at `col`
    for _, c in ipairs { col, col + 1 } do
      local w = src:match('^[%a_$][%w_$]*', c)
      if w and (c == 1 or not src:sub(c - 1, c - 1):match '[%w_$]') then
        at, name = c, w
        break
      end
    end
  end
  if at then
    r.h[#r.h + 1] = { text_start + at - 1, text_start + at - 1 + #name, hl or 'SeamUse', 320 }
  end
end

--- Line `lnum` of `win` under the cursor, `top` the first line in view.
---@param win integer|nil
---@param lnum integer
---@param top? integer
function M.scroll_to(win, lnum, top)
  if not (win and api.nvim_win_is_valid(win)) then
    return
  end
  local n = api.nvim_buf_line_count(api.nvim_win_get_buf(win))
  lnum = math.max(1, math.min(lnum, n))
  api.nvim_win_call(win, function()
    top = math.max(1, top or lnum)
    vim.fn.winrestview { topline = top, topfill = M.fill(0, top), lnum = lnum }
  end)
end

--- The lines of s..e to show, 20 at most, keeping `uselines` in view.
---@param s integer
---@param e integer
---@param uselines table<integer, true>
---@return table<integer, true>
function M.pick_rows(s, e, uselines)
  local set = {}
  if e - s + 1 <= 20 then
    for l = s, e do
      set[l] = true
    end
    return set
  end
  local ls = vim.tbl_keys(uselines)
  table.sort(ls)
  for radius = 4, 0, -1 do
    set = { [s] = true }
    local n = 1
    for _, ul in ipairs(ls) do
      for l = math.max(s, ul - radius), math.min(e, ul + radius) do
        if not set[l] then
          set[l] = true
          n = n + 1
        end
      end
    end
    if n <= 20 then
      return set
    end
  end
  set = { [s] = true }
  for i = 1, math.min(19, #ls) do
    set[ls[i]] = true
  end
  return set
end

--- Where a doc comment above `line` starts.
function M.doc_start(path, line)
  local P = M.file(path)
  local l = line
  local prev = P.lines[l - 1]
  if prev and prev:match '%*/%s*$' then
    local k = l - 1
    while k >= 1 and not P.lines[k]:match '^%s*/%*' do
      k = k - 1
    end
    if k >= 1 and l - k < 40 then
      return k
    end
  end
  return line
end

return M
