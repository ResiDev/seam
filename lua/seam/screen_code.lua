-- The code screen: a function's or a file's code on the left, seam's copied
-- lines with their numbers, each value's type after its name, the names
-- from another file underlined, or its types; the pane on the right for the
-- name under the cursor told in full; the
-- trail of J's in the head, K back along it.
local api = vim.api
local code = require 'seam.code'
local code_view = require 'seam.views.code'
local draw = require 'seam.draw'
local hints = require 'seam.hints'
local index = require 'seam.index'
local names = require 'seam.names'
local opening = require 'seam.opening'
local pane = require 'seam.pane'
local st = require 'seam.state'
local M = {}

local row = draw.row
local ns = api.nvim_create_namespace 'seam.uses'
-- the code's widest and narrowest, and the least the pane keeps
-- the code's width at most, at least, and its share of the screen: the pane has 40% or more
M.W, M.MIN, M.SHARE = 112, 60, 0.6
M.DISPLAYS = { 'code', 'types' }

local function S()
  return require 'seam.screen'
end

---@class seam.CodeAt one place on the trail
---@field kind 'fn'|'file'
---@field id string|nil a function's node
---@field path string
---@field cursor integer[]|nil where the cursor was in the code when it was left: line, col, top

--- Are the code screen's five windows there?
---@return boolean
function M.valid()
  local w = st.cwin
  if not w then
    return false
  end
  for _, k in ipairs { 'head', 'chead', 'code', 'phead', 'pane' } do
    if not (w[k] and api.nvim_win_is_valid(w[k])) then
      return false
    end
  end
  return true
end
local valid = M.valid

local function top()
  return st.code and st.code.trail[#st.code.trail]
end

local function label(m, e)
  if e.kind == 'fn' then
    return draw.shape(m.graph.nodes[e.id])
  elseif e.kind == 'type' then
    return e.name
  end
  return e.path:match '[^/]+$'
end

local function type_row(d)
  return { kind = 'type', key = 'type:' .. d.name, name = d.name, path = d.path, line = d.line, end_line = d.end_line, decl_kind = d.kind }
end

-- what the pane shows off a name: the function, type or file itself
local function entry_row(e)
  if e.kind == 'fn' then
    return { kind = 'fn', id = e.id, path = e.path, key = 'f:' .. e.path .. '\n' .. e.id }
  elseif e.kind == 'type' then
    return type_row(e.decl)
  end
  return { kind = 'file', path = e.path, key = 'f:' .. e.path }
end

-- what the pane shows for a name in the code
local function name_row(m, e, n)
  if n.kind == 'call' then
    local node = m.graph.nodes[n.id]
    return {
      kind = 'fn',
      id = n.id,
      path = node.path,
      key = 'f:' .. node.path .. '\n' .. n.id,
      note = not n.declares and ((node.kind == 'value' and 'used' or 'called') .. ' at line ' .. n.line) or nil,
    }
  elseif n.kind == 'type' then
    return type_row(n.decl)
  elseif n.kind == 'file' then
    return { kind = 'file', path = n.path, key = 'f:' .. n.path }
  end
  local at = n.at or n
  return {
    kind = 'name',
    key = ('name:%s:%d:%d:%s'):format(e.path, at.line, at.col, n.name),
    n = n,
    from = e.path,
    path = e.path,
    as_type = n.decl and type_row(n.decl) or nil,
  }
end

--- What the pane shows: the name under the cursor in the code, else the
--- function or file shown.
---@return seam.ORow|nil
function M.subject()
  local e = top()
  return e and (st.code.subject or entry_row(e)) or nil
end

---------------------------------------------------------------- drawing

-- the code's rows for the display shown
local function rows_of(m, e, display, width, include_threads)
  local path, s, l, nodes = code_view.span(entry_row(e), m)
  st.code.s = s
  local out = {}
  if display == 'types' then
    require('seam.views.codetypes').draw(out, m, e, width)
  else
    local batch = include_threads and st.batch and st.batch.tour and require 'seam.batch' or nil
    local fo = batch and require('seam.screen_batch').fold_opts() or nil
    if batch then
      for _, pr in ipairs(batch.prose_banner_rows(st.batch.tour, path, { s, l }, width, fo.notes_folded)) do
        out[#out + 1] = pr
      end
    end
    local code_start = #out + 1
    code_view.lines(out, m, path, s, l, nodes, true)
    if batch then
      batch.splice_code_rows(out, code_start, path, st.batch.tour, {
        width = width,
        indent = '      ',
        range = { s, l },
        show_notes = true,
        notes = batch.notes_for_file(st.batch.tour, path, { s, l }),
        notes_folded = fo.notes_folded,
        fold_level = fo.fold_level,
        folded = fo.folded,
      })
    end
  end
  return out
end

-- the code's width: what its lines take with their types, between the narrowest and the widest, the pane keeping 40% of the screen
local function width_of(rows)
  local w = 0
  for _, r in ipairs(rows) do
    local x = r.w
    for _, v in ipairs(r.virt or {}) do
      x = x + api.nvim_strwidth(v[2])
    end
    w = math.max(w, x)
  end
  return math.min(math.max(M.MIN, w + 2), M.W, math.floor(vim.o.columns * M.SHARE))
end

-- opened from a review that is still active: L and H step through its parts
local function in_review()
  return st.code and st.code.from == 'batch' and require('seam.screen_batch').active_tour() ~= nil
end

-- the review's part the code screen is on: the one it was opened on, else
-- the chunk holding the first place on the trail
local function cur_stop()
  if st.code.stop then
    return st.code.stop
  end
  local e = st.code.trail[1]
  return e and require('seam.screen_batch').stop_at(e.path, e.line) or nil
end

local function heads(m, e)
  local h = row():add(' Seams', 'SeamLabel')
  for i, x in ipairs(st.code.trail) do
    h:add(' › ', 'SeamLabel'):add(label(m, x), i == #st.code.trail and 'SeamBold' or 'SeamText')
  end
  if in_review() then
    local w = st.cwin and st.cwin.head and api.nvim_win_is_valid(st.cwin.head) and api.nvim_win_get_width(st.cwin.head) or vim.o.columns
    require('seam.screen_batch').head_place(h, cur_stop(), w)
  else
    require('seam.screen_batch').head_badge(h)
  end
  draw.put(st.obuf.head, { h })
  local c = row():add ' '
  if e.kind == 'fn' then
    local node = m.graph.nodes[e.id]
    local s0 = c.b
    code.add_name(c, node.path, node.line, node.name, 'SeamName', 60)
    c:add(node.kind == 'value' and '' or '()', 'SeamPunct')
    c.h[#c.h + 1] = { s0, c.b, 'SeamBold', 80 }
    c:add('   ' .. node.kind .. ' in ', 'SeamLabel')
    draw.path(c, node.path, math.max(1, node.line))
  elseif e.kind == 'type' then
    local s0 = c.b
    code.add_name(c, e.path, e.decl.line, e.name, 'SeamType', 60)
    c.h[#c.h + 1] = { s0, c.b, 'SeamBold', 80 }
    c:add('   ' .. e.decl.kind .. ' in ', 'SeamLabel')
    draw.path(c, e.path, e.decl.line)
  else
    c:add(label(m, e), 'SeamBold'):add('   file in ', 'SeamLabel')
    draw.path(c, e.path:match '^(.*/)' or '')
  end
  if st.code.display ~= 'code' then
    c:add('   ' .. st.code.display, 'SeamText')
  end
  draw.put(st.cbuf.chead, { c })
end

---------------------------------------------------------------- the cursor

-- the name under the code's cursor
local function answer()
  local e = top()
  local cur = api.nvim_win_get_cursor(st.cwin.code)
  local meta = draw.meta(st.cbuf.code, cur[1])
  local m = index.model()
  if st.code.display == 'types' then
    return meta.name and names.at(m, e.path, meta.name.line, meta.name.col) or nil
  end
  if meta.kind ~= 'code' or not meta.start then
    return nil
  end
  -- the name under the cursor, else the nearest on its line
  return names.near(m, e.path, meta.lnum, math.max(cur[2] - meta.start, -1))
end

--- The code's row of source line `l`, removed lines drawn between them
--- with the diff on; nil when it is not drawn.
---@param l integer
---@return integer|nil
function M.row_of(l)
  local i = l - st.code.s + 1
  if draw.meta(st.cbuf.code, i).lnum == l then
    return i
  end
  for k = 1, api.nvim_buf_line_count(st.cbuf.code) do
    if draw.meta(st.cbuf.code, k).lnum == l then
      return k
    end
  end
end

-- the later uses of the value under the cursor lit, their lines and the names on them
local function light(n)
  local buf = st.cbuf.code
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  if not (n and n.uses and #n.uses > 0) or st.code.display ~= 'code' then
    return
  end
  local function mark(l, c, e)
    local i = M.row_of(l)
    if not i then
      return nil
    end
    local meta = draw.meta(buf, i)
    pcall(api.nvim_buf_set_extmark, buf, ns, i - 1, meta.start + c, { end_col = meta.start + e, hl_group = 'SeamUseName', priority = 330 })
    return i - 1
  end
  mark(n.line, n.col, n.e)
  for _, u in ipairs(n.uses) do
    local i = mark(u.line, u.col, u.e)
    if i then
      api.nvim_buf_set_extmark(buf, ns, i, 0, { line_hl_group = 'SeamUseLine', priority = 85 })
    end
  end
end

-- the underlined `ref` in a review's prose the cursor sits on, nil off one
local function ref_under()
  local cur = api.nvim_win_get_cursor(st.cwin.code)
  for _, rf in ipairs(draw.meta(st.cbuf.code, cur[1]).refs or {}) do
    if cur[2] >= rf.s and cur[2] < rf.e then
      return rf
    end
  end
end

-- what the pane shows for a ref: the function, type or file it found
local function ref_row(m, rf)
  local t = rf and rf.targets and rf.targets[1]
  if not t then
    return nil
  end
  local note = #rf.targets > 1 and ('1 of ' .. #rf.targets) or nil
  if t.kind == 'fn' and t.id and m.graph.nodes[t.id] then
    local path = m.graph.nodes[t.id].path
    return { kind = 'fn', id = t.id, path = path, key = 'f:' .. path .. '\n' .. t.id, note = note }
  elseif t.kind == 'type' and t.decl then
    local d = t.decl
    local x = type_row { name = d.name or t.name, path = d.path or t.path, line = d.line or t.line, end_line = d.end_line, kind = d.kind or 'type' }
    x.note = note
    return x
  elseif t.path then
    return { kind = 'file', path = t.path, key = 'f:' .. t.path, note = note }
  end
end

local function moved()
  if st.screen ~= 'code' or st.drawing or not valid() or api.nvim_get_current_win() ~= st.cwin.code then
    return
  end
  draw.cursor_line(st.cwin.code)
  local e = top()
  local m = index.model()
  local n = answer()
  local rf = not n and ref_under() or nil
  local x = n and name_row(m, e, n) or ref_row(m, rf) or entry_row(e)
  st.code.n = n
  st.code.ref = x.kind ~= 'name' and rf or nil
  light(n)
  local key = x.key .. (x.note or '')
  if st.code.shown ~= key then
    st.code.shown = key
    st.code.subject = x
    pane.follow(x)
  end
  vim.cmd 'redrawstatus'
end

---------------------------------------------------------------- the screen

local function layout()
  if st.screen == 'code' and valid() then
    return
  end
  local s = S()
  st.screen, st.cwin = 'code', nil
  local head = s.reset_tab()
  api.nvim_win_set_buf(head, st.obuf.head)
  local cw = s.split(st.cbuf.code, head, 'below', true)
  local pw = s.split(st.obuf.pane, cw, 'right')
  local chead = s.split(st.cbuf.chead, cw, 'above')
  local phead = s.split(st.obuf.phead, pw, 'above')
  for _, w in ipairs { head, chead, phead, cw, pw } do
    s.winopts(w)
  end
  s.wrap(cw)
  s.wrap(pw)
  vim.wo[pw].winfixwidth = false
  vim.wo[phead].winfixwidth = false
  for _, w in ipairs { head, chead, phead } do
    vim.wo[w].winfixheight = true
  end
  for _, w in ipairs { head, chead, cw, phead, pw } do
    vim.wo[w].fillchars = vim.wo[w].fillchars:gsub('horizdown:│', 'horizdown:─')
  end
  vim.wo[head].fillchars = vim.wo[head].fillchars:gsub('horiz: ', 'horiz:─')
  api.nvim_win_set_height(head, 1)
  api.nvim_win_set_height(chead, 1)
  api.nvim_win_set_height(phead, 3)
  st.cwin = { head = head, chead = chead, code = cw, phead = phead, pane = pw }
  api.nvim_set_current_win(cw)
end

-- the code for the place on top of the trail, the cursor where it was
-- left, else on the function's name
local function show()
  local m = index.model()
  local e = top()
  layout()
  local base_rows = rows_of(m, e, 'code', M.W, false)
  local width = width_of(base_rows)
  local rows
  if st.code.display == 'code' then
    rows = rows_of(m, e, 'code', width, true)
    if #rows > #base_rows then
      local wide = math.max(width, math.min(M.W, math.floor(vim.o.columns * M.SHARE)))
      if wide > width then
        width = wide
        rows = rows_of(m, e, 'code', width, true)
      end
    end
  else
    rows = rows_of(m, e, st.code.display, width, false)
  end
  heads(m, e)
  st.drawing = true
  draw.put(st.cbuf.code, rows)
  api.nvim_win_set_width(st.cwin.code, width)
  local w = st.cwin.code
  local c = e.cursor
  if not c then
    local node = e.kind == 'fn' and m.graph.nodes[e.id] or e.kind == 'type' and e.decl
    local l = (e.line and M.row_of(e.line)) or (node and M.row_of(math.max(1, node.line))) or M.row_of(st.code.s) or 1
    local meta = draw.meta(st.cbuf.code, l)
    local src = node and code.file(e.path).lines[node.line] or ''
    local at = (not e.line) and node and src:find('%f[%w_$]' .. vim.pesc(node.name) .. '%f[^%w_$]')
    local top_line = (not e.line or l <= 20) and 1 or math.max(1, l - 5)
    c = { l, meta.start and (meta.start + (at and at - 1 or #src:match '^%s*')) or 0, top_line }
  end
  local n = api.nvim_buf_line_count(st.cbuf.code)
  api.nvim_win_call(w, function()
    vim.fn.winrestview { topline = math.max(1, math.min(c[3] or 1, n)), lnum = math.min(c[1], n), col = c[2] }
  end)
  st.drawing = false
  st.code.shown, st.code.subject = nil, nil
  api.nvim_set_current_win(w)
  moved()
  S().paint()
end

-- where the cursor is in the code: line, col, top
local function here()
  local w = st.cwin.code
  local cur = api.nvim_win_get_cursor(w)
  return { cur[1], cur[2], api.nvim_win_call(w, function()
    return vim.fn.line 'w0'
  end) }
end

--- The code screen on `e` (a function `{ kind = 'fn', id }` or a file
--- `{ kind = 'file', path }`), from the tree (or `opts.from == 'batch'`): a trail of one, `K` back.
---@param e seam.CodeAt
---@param opts? { from?: 'tree'|'batch' }
function M.open(e, opts)
  local m = index.model()
  if e.kind == 'fn' then
    e.path = m.graph.nodes[e.id].path
  end
  if not (st.cbuf and api.nvim_buf_is_valid(st.cbuf.code)) then
    M.init()
  end
  st.code = { trail = { e }, display = st.code and st.code.display or 'code', from = opts and opts.from or nil, stop = opts and opts.stop or nil }
  show()
end

--- A type's place on the code screen, from its declaration.
---@param d { name: string, path: string, line: integer, end_line?: integer, kind: string }
---@return seam.CodeAt
function M.type_at(d)
  return { kind = 'type', path = d.path, name = d.name, decl = d }
end

--- `J` on a name: its function, type or file on the code screen, on the trail.
---@param e seam.CodeAt
function M.go(e)
  local m = index.model()
  if e.kind == 'fn' then
    e.path = m.graph.nodes[e.id].path
  end
  top().cursor = here()
  table.insert(st.code.trail, e)
  show()
end

--- `K`: back `count` places along the trail, to the very name left from;
--- past the first, the tree on its row.
---@param count integer
function M.back(count)
  if not st.code then
    return
  end
  for _ = 1, count do
    table.remove(st.code.trail)
    if #st.code.trail == 0 then
      local from = st.code.from
      st.code = { trail = {}, display = st.code.display }
      if from == 'batch' and st.batch then
        return require('seam.screen_batch').show()
      end
      return require('seam.screen_tree').show()
    end
  end
  show()
end

--- Restore the code screen after temporarily opening a full-screen thread from it.
function M.resume()
  if not (st.code and st.code.trail and #st.code.trail > 0) then
    return
  end
  show()
end

--- The screen drawn again, the cursor kept (tracking source line across overlay changes).
function M.redraw()
  if st.screen ~= 'code' or not top() then
    return
  end
  local e = top()
  local keep_lnum, keep_col
  if valid() then
    local cur = api.nvim_win_get_cursor(st.cwin.code)
    local meta = draw.meta(st.cbuf.code, cur[1])
    if meta.kind == 'code' and meta.lnum then
      keep_lnum, keep_col = meta.lnum, cur[2]
      e.cursor = nil
    else
      e.cursor = here()
    end
  end
  show()
  if keep_lnum and valid() then
    local r = M.row_of(keep_lnum)
    if r then
      local line = api.nvim_buf_get_lines(st.cbuf.code, r - 1, r, false)[1] or ''
      api.nvim_win_set_cursor(st.cwin.code, { r, math.min(keep_col or 0, math.max(0, #line - 1)) })
      moved()
    end
  end
end

--- `gs` in the code: the code, or its types.
---@param d integer
function M.step_display(d)
  local i = vim.fn.index(M.DISPLAYS, st.code.display) + 1
  st.code.display = M.DISPLAYS[(i - 1 + d) % #M.DISPLAYS + 1]
  top().cursor = nil
  show()
end

-- the code's stops for n and N: each name from another file, in order
local function stops()
  local out = {}
  if st.code.display ~= 'code' then
    return out
  end
  for i = 1, api.nvim_buf_line_count(st.cbuf.code) do
    for _, c in ipairs(draw.meta(st.cbuf.code, i).stops or {}) do
      out[#out + 1] = { i, c }
    end
  end
  return out
end

--- `n` `N`: the next import in the code, or the one before, round the ends.
---@param d integer
function M.next_import(d)
  local list = stops()
  if #list == 0 then
    return
  end
  local cur = api.nvim_win_get_cursor(st.cwin.code)
  local function after(s)
    return s[1] > cur[1] or (s[1] == cur[1] and s[2] > cur[2])
  end
  local i
  if d > 0 then
    i = #list + 1
    for k, s in ipairs(list) do
      if after(s) then
        i = k
        break
      end
    end
    i = i + vim.v.count1 - 1
  else
    i = 0
    for k = #list, 1, -1 do
      if not after(list[k]) and not (list[k][1] == cur[1] and list[k][2] == cur[2]) then
        i = k
        break
      end
    end
    i = i - vim.v.count1 + 1
  end
  local s = list[(i - 1) % #list + 1]
  api.nvim_win_set_cursor(st.cwin.code, s)
end

-- what J would go to from the name under the cursor
local function j_target()
  local n = st.code and st.code.n
  if n and n.kind == 'call' then
    return { kind = 'fn', id = n.id }
  elseif n and n.kind == 'type' and n.decl then
    return M.type_at(n.decl)
  elseif n and n.kind == 'file' then
    return { kind = 'file', path = n.path }
  end
end

--- `<Esc>` in the pane: back to the code.
function M.leave_pane()
  M.to_code()
end

--- The cursor to the code.
function M.to_code()
  if valid() then
    api.nvim_set_current_win(st.cwin.code)
    vim.cmd 'redrawstatus'
  end
end

--- Every key of the screen, grouped as KEYS.md is, for `?`.
---@return seam.KeyGroup[]
function M.all_keys()
  if pane.inside() then
    return pane.all_keys 'code'
  end
  return {
    {
      'The code',
      {
        { 'n N', 'the next and previous import: a name from another file' },
        { ']c [c', 'the next and previous change' },
        { 'J', 'the code screen on the function or file the name under the cursor is' },
        { 'K', 'back to the very name you left from; 3K three back; from the first, the tree' },
        { '+ -', 'in its types, open and close the type under the cursor' },
        { 'gs', 'the code, or its types' },
        { 'D', 'the diff on or off, here and in the pane, for the session' },
      },
    },
    {
      'The pane',
      {
        { '<Tab>', 'Code or Types of the name under the cursor; from a view aside, back' },
        { 'gm', 'the Map, and back' },
        { '<S-Tab>', 'the next display of its view' },
        { '<M-j> <M-k>', 'scroll it half a screen, the cursor staying in the code' },
      },
    },
    {
      'Seam',
      {
        { 'gt', 'show this function or file in the tree' },
        { 'gr / gR', 'open review / switch or clear active review' },
        { '/', 'search the names: a function or file on the code screen, a type in the pane' },
        in_review() and { 'L H', 'the next and previous part of the review; from the pane, L the lens' }
          or { 'L', 'the lens: what seam shows, and the range of changes' },
        { 'gf gd', 'that place in your own code' },
        { 'q', 'close seam' },
      },
    },
  }
end

--- The status line on the code screen: what is shown, its display and the
--- name under the cursor with its type, then the keys that act there.
---@return string
function M.status()
  local m, e = index.model(), top()
  if not e then
    return ''
  end
  local left = pane.said(label(m, e) .. '  ' .. st.code.display)
  local n = st.code.n
  if n then
    left = left .. '   ' .. (n.object and (n.object .. '.') or '') .. n.name .. (n.kind == 'call' and '()' or '') .. (n.type and (': ' .. n.type) or '')
  elseif st.code.ref then
    left = left .. '   ' .. st.code.ref.text
  end
  local rules = st.lens and #st.lens.rules or 0
  if pane.inside() and require('seam.views.held').shown(st.cwin.pane) then
    return hints.status(left, { { { '<C-w>h', 'the code' } } }, rules)
  elseif pane.inside() then
    return hints.status(left, { pane.hints 'code' }, rules)
  end
  local rg = {}
  if #stops() > 0 then
    rg[#rg + 1] = { 'n N', 'import' }
  end
  local o, c = opening.keys()
  if o then
    rg[#rg + 1] = '+'
  end
  if c then
    rg[#rg + 1] = '-'
  end
  if #require('seam.codediff').line_stops(st.cwin.code, e.path) > 0 then
    rg[#rg + 1] = ']c [c'
  end
  if pane.can_diff() then
    rg[#rg + 1] = 'D'
  end
  local cur_meta = valid() and draw.meta(st.cbuf.code, api.nvim_win_get_cursor(st.cwin.code)[1]) or {}
  if cur_meta.kind == 'thread' and cur_meta.comment_id then
    return hints.status(left, {
      { { 'J / <CR>', 'open thread' }, { 'r', 'reply' }, { 'e/d', 'edit/del' }, { 'a', 'accept' }, { 't', 'label' }, { '<Tab>/za', 'fold' } },
      { { ']t [t', 'next thread' }, 'K', 'q' },
    }, rules)
  end
  if j_target() or st.code.ref then
    rg[#rg + 1] = 'J'
  end
  rg[#rg + 1] = { 'c', 'thread' }
  rg[#rg + 1] = 'K'
  rg[#rg + 1] = 'gs'
  local pg = pane.view_hints(M.subject())
  if pane.can_scroll() then
    pg[#pg + 1] = '<M-j> <M-k>'
  end
  local sb = require 'seam.screen_batch'
  local sg = { { 'gt', 'tree' }, '/', 'L', 'q' }
  if in_review() then
    table.remove(sg, 3)
    table.insert(rg, 1, { 'H L', 'part' })
  end
  if sb.active_tour() then
    table.insert(sg, 1, { 'gr/gR', 'review' })
  elseif sb.open_reviews_count() > 0 then
    table.insert(sg, 1, { 'gr', 'reviews' })
  end
  return hints.status(left, { rg, pg, sg }, rules)
end

local function o(buf)
  return { buffer = buf, nowait = true, silent = true }
end

local function follow_code_prose_ref()
  local cur = api.nvim_win_get_cursor(st.cwin.code)
  local meta = draw.meta(st.cbuf.code, cur[1])
  local refs = meta.refs
  if not (refs and #refs > 0) then
    return false
  end
  local col = cur[2]
  local best, best_d = nil, math.huge
  for _, rf in ipairs(refs) do
    if col >= rf.s and col < rf.e then
      best = rf
      break
    end
    local d = col < rf.s and (rf.s - col) or (col - (rf.e - 1))
    if d < best_d then
      best, best_d = rf, d
    end
  end
  local t = best and best.targets and best.targets[1]
  if not t then
    return false
  end
  if t.kind == 'fn' and t.id then
    M.go { kind = 'fn', id = t.id, line = t.line }
  elseif t.kind == 'type' and t.decl then
    M.go(M.type_at(t.decl))
  elseif t.path then
    M.go { kind = 'file', path = t.path, line = t.line or 1 }
  else
    return false
  end
  return true
end

local function code_keys(buf)
  vim.keymap.set('n', 'J', function()
    local cur = api.nvim_win_get_cursor(st.cwin.code)[1]
    local meta = draw.meta(st.cbuf.code, cur)
    if meta.kind == 'thread' and meta.comment_id then
      top().cursor = here()
      require('seam.screen_batch').open_thread(meta.comment_id, { return_to = 'code' })
      return
    end
    if (meta.kind == 'review_prose' or meta.kind == 'annotation') and follow_code_prose_ref() then
      return
    end
    local t = j_target()
    if t then
      M.go(t)
      return
    end
    if st.batch and st.batch.tour then
      local e = top()
      local line = meta.lnum or (meta.at and meta.at.line)
      if e and e.path and line then
        local cs = require('seam.batch').comments_at_line(st.batch.tour, e.path, line)
        if cs[1] then
          top().cursor = here()
          require('seam.screen_batch').open_thread(cs[1].id, { return_to = 'code' })
        end
      end
    end
  end, o(buf))
  vim.keymap.set('n', '<CR>', function()
    local cur = api.nvim_win_get_cursor(st.cwin.code)[1]
    local meta = draw.meta(st.cbuf.code, cur)
    if meta.kind == 'thread' and meta.comment_id then
      top().cursor = here()
      require('seam.screen_batch').open_thread(meta.comment_id, { return_to = 'code' })
      return
    end
    if (meta.kind == 'review_prose' or meta.kind == 'annotation') and follow_code_prose_ref() then
      return
    end
    if st.batch and st.batch.tour then
      local e = top()
      local line = meta.lnum or (meta.at and meta.at.line)
      if e and e.path and line then
        local cs = require('seam.batch').comments_at_line(st.batch.tour, e.path, line)
        if cs[1] then
          top().cursor = here()
          require('seam.screen_batch').open_thread(cs[1].id, { return_to = 'code' })
        end
      end
    end
  end, o(buf))
  vim.keymap.set('n', 'K', function()
    M.back(vim.v.count1)
  end, o(buf))
  vim.keymap.set('n', 'n', function()
    M.next_import(1)
  end, o(buf))
  vim.keymap.set('n', 'N', function()
    M.next_import(-1)
  end, o(buf))
  for _, k in ipairs { { ']c', 1 }, { '[c', -1 } } do
    vim.keymap.set('n', k[1], function()
      require('seam.codediff').next_line(st.cwin.code, top().path, k[2])
    end, o(buf))
  end
  -- gs the left side, the code or its types; <Tab> and <S-Tab> the pane's
  vim.keymap.set('n', 'gs', function()
    M.step_display(1)
  end, o(buf))
  vim.keymap.set('n', '<Tab>', function()
    local sb = require 'seam.screen_batch'
    local e = top()
    if sb.active_tour() and sb.toggle_fold_at(st.cwin.code, st.cbuf.code, e and e.path or nil) then
      return
    end
    pane.step(1)()
  end, o(buf))
  vim.keymap.set('n', '<S-Tab>', pane.step(1, true), o(buf))
  pane.view_keys(buf)
  vim.keymap.set('n', '<M-j>', pane.scroll '<C-d>', o(buf))
  vim.keymap.set('n', '<M-k>', pane.scroll '<C-u>', o(buf))
  vim.keymap.set('n', '+', function()
    opening.plus(M.redraw)
  end, o(buf))
  vim.keymap.set('n', '-', function()
    opening.minus(M.redraw)
  end, o(buf))
  vim.keymap.set('n', '/', function()
    require('seam.screen_tree').search(nil, {
      over = st.cwin.code,
      pick = function(id)
        local ty = id:match '^type:(.*)$'
        local f = id:match '^file:(.*)$'
        if ty then
          local d = names.type_decl(index.model(), ty, top().path)
          if d then
            st.code.subject, st.code.shown = type_row(d), nil
            pane.show(st.code.subject)
            S().paint()
          end
        else
          M.go(f and { kind = 'file', path = f } or { kind = 'fn', id = id })
        end
      end,
    })
  end, o(buf))
  vim.keymap.set('n', 'L', function()
    if in_review() then
      require('seam.screen_batch').step_stop(vim.v.count1, cur_stop())
    else
      S().open_lens()
    end
  end, o(buf))
  vim.keymap.set('n', 'H', function()
    if in_review() then
      require('seam.screen_batch').step_stop(-vim.v.count1, cur_stop())
    else
      vim.cmd('normal! ' .. vim.v.count1 .. 'H')
    end
  end, o(buf))
  vim.keymap.set('n', '?', function()
    hints.open(M.all_keys())
  end, o(buf))
  vim.keymap.set('n', 'q', function()
    S().close()
  end, o(buf))
  -- RX: Folder | Changes | Threads from the code screen too, on what it shows
  local function rx_digit(d, f)
    vim.keymap.set('n', d, function()
      if vim.v.count == 0 and st.batch and st.batch.tour then
        f(top() or {})
      else
        api.nvim_feedkeys(d, 'n', false)
      end
    end, o(buf))
  end
  rx_digit('1', function(e)
    S().show(e.kind == 'fn' and e.id or e.path)
    pcall(function()
      require('seam.pane').flush()
    end)
  end)
  rx_digit('2', function(e)
    require('seam.screen_batch').rx_tab('changes', { kind = e.kind, id = e.id, path = e.path })
  end)
  rx_digit('3', function(e)
    require('seam.screen_batch').rx_tab('threads', { kind = e.kind, id = e.id, path = e.path })
  end)
  vim.keymap.set('n', 'gt', function()
    local e = top()
    if e and e.kind == 'fn' and e.id then
      S().show(e.id)
    elseif e and e.path then
      S().show(e.path)
    else
      S().show()
    end
  end, o(buf))
  vim.keymap.set('n', 'gr', function()
    require('seam.screen_batch').open_from_seam 'code'
  end, o(buf))
  vim.keymap.set('n', 'gR', function()
    require('seam.screen_batch').reviews_dialog()
  end, o(buf))
  vim.keymap.set('n', 'gb', function()
    if st.batch and st.batch.tour then
      require('seam.screen_batch').show()
    end
  end, o(buf))
  local function active_batch()
    return require('seam.screen_batch').active_tour()
  end

  local function code_target()
    local tour = active_batch()
    local e = top()
    if not (tour and e and e.path) then
      return nil, nil, nil
    end
    local sb = require 'seam.screen_batch'
    local c, anchor, cur = sb.target_at(st.cwin.code, st.cbuf.code, e.path)
    return c, anchor, cur
  end

  vim.keymap.set('n', 'c', function()
    local e = top()
    if not (e and e.path) then
      return
    end
    local sb = require 'seam.screen_batch'
    sb.ensure_active_review(function()
      local _, anchor, cur = sb.target_at(st.cwin.code, st.cbuf.code, e.path)
      if not anchor then
        vim.notify('seam: move cursor onto a code line to start a thread', vim.log.levels.INFO)
        return
      end
      sb.compose_inline(st.cwin.code, st.cbuf.code, {
        force_new = true,
        anchor = anchor,
        anchor_row = cur,
      })
    end)
  end, o(buf))
  vim.keymap.set('n', 'r', function()
    local c, anchor, cur = code_target()
    if not c then
      vim.notify('seam: no thread here to reply to (press c to start one)', vim.log.levels.INFO)
      return
    end
    require('seam.screen_batch').compose_inline(st.cwin.code, st.cbuf.code, {
      force_new = false,
      comment = c,
      anchor = anchor,
      anchor_row = cur,
    })
  end, o(buf))
  vim.keymap.set('x', 'c', function()
    local e = top()
    if not (e and e.path) then
      return
    end
    local v1 = vim.fn.line 'v'
    local v2 = vim.fn.line '.'
    local r_start, r_end = math.min(v1, v2), math.max(v1, v2)
    api.nvim_feedkeys(api.nvim_replace_termcodes('<Esc>', true, false, true), 'nx', false)
    local sb = require 'seam.screen_batch'
    sb.ensure_active_review(function()
      local file, min_l, max_l, buf_from, buf_to
      for l = r_start, r_end do
        local m = draw.meta(st.cbuf.code, l)
        if m.kind == 'code' and m.lnum then
          local p = (m.at and m.at.path) or e.path
          if p and (not file or file == p) then
            file = p
            min_l = min_l and math.min(min_l, m.lnum) or m.lnum
            max_l = max_l and math.max(max_l, m.lnum) or m.lnum
            buf_from = buf_from or l
            buf_to = l
          end
        end
      end
      if not (file and min_l and max_l) then
        vim.notify('seam: select one or more code lines to anchor a range thread', vim.log.levels.INFO)
        return
      end
      local fl = code.file(file).lines
      sb.compose_inline(st.cwin.code, st.cbuf.code, {
        force_new = true,
        anchor = {
          file = file,
          lines = { min_l, max_l },
          from = fl[min_l] and vim.trim(fl[min_l]) or nil,
          to = fl[max_l] and vim.trim(fl[max_l]) or nil,
        },
        anchor_row = buf_to,
        highlight_rows = { buf_from, buf_to },
      })
    end)
  end, o(buf))
  vim.keymap.set('n', 'e', function()
    if not active_batch() then
      return
    end
    require('seam.screen_batch').edit_at(st.cwin.code, st.cbuf.code)
  end, o(buf))
  vim.keymap.set('n', 'd', function()
    if not active_batch() then
      return
    end
    require('seam.screen_batch').delete_at(st.cwin.code, st.cbuf.code)
  end, o(buf))
  vim.keymap.set('n', 'a', function()
    local c = code_target()
    if not c then
      vim.notify('seam: no thread on this line', vim.log.levels.INFO)
      return
    end
    require('seam.screen_batch').resolve_thread(c.id)
  end, o(buf))
  vim.keymap.set('n', 't', function()
    local c = code_target()
    if not c then
      vim.notify('seam: no thread on this line', vim.log.levels.INFO)
      return
    end
    require('seam.screen_batch').pick_label(c.id)
  end, o(buf))
  vim.keymap.set('n', 'za', function()
    if not active_batch() then
      return
    end
    local e = top()
    require('seam.screen_batch').toggle_fold_at(st.cwin.code, st.cbuf.code, e and e.path or nil)
  end, o(buf))
  vim.keymap.set('n', 'zm', function()
    if active_batch() then
      require('seam.screen_batch').step_fold_level(1)
    end
  end, o(buf))
  vim.keymap.set('n', 'zr', function()
    if active_batch() then
      require('seam.screen_batch').step_fold_level(-1)
    end
  end, o(buf))
  vim.keymap.set('n', 'zM', function()
    if active_batch() then
      require('seam.screen_batch').set_fold_level(3)
    end
  end, o(buf))
  vim.keymap.set('n', 'zR', function()
    if active_batch() then
      require('seam.screen_batch').set_fold_level(0)
    end
  end, o(buf))
  vim.keymap.set('n', 'zn', function()
    if active_batch() then
      require('seam.screen_batch').toggle_notes_fold()
    end
  end, o(buf))
  for _, k in ipairs { { ']t', 1 }, { '[t', -1 } } do
    vim.keymap.set('n', k[1], function()
      local b = st.cbuf.code
      local n = api.nvim_buf_line_count(b)
      local cur = api.nvim_win_get_cursor(st.cwin.code)[1]
      local cur_cid = draw.meta(b, cur).comment_id
      local i = cur + k[2]
      while i >= 1 and i <= n do
        local m = draw.meta(b, i)
        if m.kind == 'thread' and m.comment_id ~= cur_cid then
          while i > 1 and draw.meta(b, i - 1).comment_id == m.comment_id do
            i = i - 1
          end
          api.nvim_win_set_cursor(st.cwin.code, { i, 0 })
          vim.cmd 'normal! zz'
          return
        end
        i = i + k[2]
      end
    end, o(buf))
  end
  S().goto_keys(buf)
end

--- The code screen's buffers, made once, with their keys.
function M.init()
  local s = S()
  st.cbuf = { chead = draw.scratch 'code-head', code = draw.scratch 'code' }
  code_keys(st.cbuf.code)
  vim.keymap.set('n', 'q', function()
    s.close()
  end, o(st.cbuf.chead))
  s.goto_keys(st.cbuf.chead)
  api.nvim_create_autocmd('CursorMoved', { group = s.aug, buffer = st.cbuf.code, callback = moved })
  api.nvim_create_autocmd('WinEnter', {
    group = s.aug,
    buffer = st.cbuf.code,
    callback = function()
      if valid() and api.nvim_get_current_win() == st.cwin.code then
        draw.cursor_line(st.cwin.code)
      end
      vim.cmd 'redrawstatus'
    end,
  })
  api.nvim_create_autocmd('WinLeave', {
    group = s.aug,
    buffer = st.cbuf.code,
    callback = function()
      draw.cursor_clear(st.cbuf.code)
    end,
  })
  -- nothing to do in the code's head: the cursor goes back to the code
  api.nvim_create_autocmd('WinEnter', { group = s.aug, buffer = st.cbuf.chead, callback = M.to_code })
  api.nvim_create_autocmd('VimResized', {
    group = s.aug,
    callback = function()
      if st.screen == 'code' and api.nvim_get_current_tabpage() == st.tab then
        M.redraw()
      end
    end,
  })
end

return M
