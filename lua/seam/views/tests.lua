-- The Tests view. On a function, the tests that call it, by their titles,
-- then those that reach it through other functions. On a file, the same
-- for each function of it, those no test reaches first. On a test file,
-- its tests and what each calls. With the diff on, the tests the range
-- changed, each with its own diff, and first the changed code that no test
-- reaches. seam.tested says what reached means.
local changed = require 'seam.views.changed'
local changes = require 'seam.changes'
local diff = require 'seam.diff'
local draw = require 'seam.draw'
local index = require 'seam.index'
local signs = require 'seam.signs'
local tested = require 'seam.tested'
local M = {}

local row, plural, trunc = draw.row, draw.plural, draw.trunc

-- the functions between a test and the row that are listed, and the tests listed under each
local THROUGH, UNDER = 12, 4

M.DISPLAYS = { 'changed', 'all' }

local SIGN = { new = '+', changed = '~', gone = '_' }
M.NOTE_HL = { gone = 'SeamSignDelete', renamed = 'SeamLabel' }

--- The highlight of a test's note: red gone, plain renamed, else the changed sign's.
---@param note string
---@return string
function M.note_hl(note)
  return M.NOTE_HL[note] or 'SeamSignChange'
end

---@param row seam.ORow
---@return boolean
function M.has(row)
  if row.kind == 'file' then
    return true
  end
  return row.kind == 'fn'
end

local function on()
  return changed.on() and changes.get() or nil
end

--- The ways to show it: with the diff on, the changed tests alone or all of them.
function M.displays()
  return on() and M.DISPLAYS or { 'all' }
end

---------------------------------------------------------------- a changed test

--- A test's lines as the range changed them.
---@param out table[]
---@param C seam.Changes
---@param c seam.TestChange
---@param fold? boolean
function M.diff(out, C, c, fold)
  local ka = c.from and changes.key(C, c.from.path, 'from')
  local kb = c.to and changes.key(C, c.to.path, 'to')
  local A = c.from and vim.list_slice(changes.lines(ka), c.from.s, c.from.e) or {}
  local B = c.to and vim.list_slice(changes.lines(kb), c.to.s, c.to.e) or {}
  changed.lines(out, diff.items(A, B, { fold = fold }), ka, kb, c.path, c.from and c.from.s - 1 or 0, (c.to or c.from).s - 1)
end

-- `2 tests gone, 1 changed, 3 new`
local function tally(list)
  local n, parts = {}, {}
  for _, c in ipairs(list) do
    n[c.state] = (n[c.state] or 0) + 1
  end
  for _, s in ipairs { 'gone', 'changed', 'new' } do
    if n[s] then
      parts[#parts + 1] = (#parts == 0 and plural(n[s], 'test') or n[s]) .. ' ' .. s
    end
  end
  return table.concat(parts, ', ')
end

-- why a changed test is one to look at, in words
local function why(c)
  if c.note == 'fewer checks' then
    return ('%s, it had %d'):format(plural(c.to.expects, 'check'), c.from.expects)
  elseif c.note == 'skipped' or c.note == 'todo' then
    return c.note == 'todo' and 'now a todo, it does not run' or 'skipped, it does not run'
  elseif c.note == 'only' then
    return 'only this one runs in its file'
  elseif c.note == 'renamed' then
    return "was '" .. c.from.title .. "'"
  end
  return c.note
end

-- a changed test: its sign and title, where it is, then its lines
local function change_rows(out, C, c, ctx)
  local t = c.to or c.from
  local at = { path = c.path, line = c.to and t.line or 1 }
  out[#out + 1] = row()
  local r = row { at = at }
  r:add(SIGN[c.state] or ' ', signs.HL[SIGN[c.state]]):add ' '
  r:add(trunc(t.title, math.max(20, ctx.width - 4)), c.to and 'SeamBold' or 'SeamGone')
  out[#out + 1] = r
  local w = row({ at = at }):add('  ' .. c.path:match '[^/]+$' .. (c.to and ':' .. t.line or ''), 'SeamLabel')
  if t.suite ~= '' then
    w:add('  ' .. trunc(t.suite, 60), 'SeamLabel')
  end
  if c.moved then
    w:add('  moved from ' .. c.moved, 'SeamLabel')
  end
  local note = why(c)
  if note then
    w:add('   ' .. note, M.note_hl(c.note))
  end
  out[#out + 1] = w
  M.diff(out, C, c, true)
end

---------------------------------------------------------------- tests listed

-- a test's sign in the range, whether the diff is on or not
local function sign_of(C, t)
  C.test_sign = C.test_sign or {}
  local s = C.test_sign[t]
  if s == nil then
    s = false
    for _, c in ipairs(tested.changed(C)[t.path] or {}) do
      if c.to == t then
        s = SIGN[c.state] or false
      end
    end
    C.test_sign[t] = s
  end
  return s or nil
end

-- a test in a list: its sign, line, titles, and what else there is to say of it
local function test_row(t, indent, width, x, suite)
  local C = changes.get()
  local s = C and sign_of(C, t)
  local r = row { at = { path = t.path, line = t.line } }
  r:add(s or ' ', s and signs.HL[s]):add(string.rep(' ', indent))
  r:add(('%4d  '):format(t.line), 'SeamGutter')
  local after = {}
  if t.off then
    after[#after + 1] = { '  ' .. (t.off == 'todo' and 'todo' or 'skipped'), 'SeamSignChange' }
  end
  if x and x.set_up then
    after[#after + 1] = { '  in its set-up', 'SeamLabel' }
  elseif x and x.helper then
    after[#after + 1] = { '  by ' .. x.helper .. '()', 'SeamLabel' }
  end
  local w = 0
  for _, a in ipairs(after) do
    w = w + #a[1]
  end
  local room = math.max(24, width - r.w - w - 1)
  local title = t.title
  if suite and t.suite ~= '' then
    local lead = trunc(t.suite, math.max(12, math.floor(room / 3))) .. ' › '
    r:add(lead, 'SeamLabel')
    room = room - vim.api.nvim_strwidth(lead)
  end
  r:add(trunc(title, room), t.off and 'SeamLabel' or 'SeamText')
  for _, a in ipairs(after) do
    r:add(a[1], a[2])
  end
  return r
end

local function file_row(path, n)
  local r = row({ kind = 'file', path = path }):add(' ' .. path:match '[^/]+$', 'SeamText')
  return r:add('  ' .. (path:match '^(.*)/' or ''), 'SeamDim'):add(n and '  ' .. n or '', 'SeamLabel')
end

-- the tests set up with it by what many share, a row for each such function
local function shared_rows(out, list)
  local by, order = {}, {}
  for _, x in ipairs(list) do
    if not by[x.helper] then
      by[x.helper] = { n = 0, path = x.shared }
      order[#order + 1] = x.helper
    end
    by[x.helper].n = by[x.helper].n + 1
  end
  for _, h in ipairs(order) do
    out[#out + 1] = row({ at = { path = by[h].path, line = 1, name = h } })
      :add(('  %s set up with it, by '):format(plural(by[h].n, 'test')), 'SeamLabel')
      :add(h .. '()', 'SeamText')
      :add('  ' .. by[h].path:match '[^/]+$', 'SeamDim')
  end
end

-- the tests that call it, by file; then those through others, by the one they call
local function listed(out, m, list, width)
  local last
  local through, order = {}, {}
  local shared = {}
  for _, x in ipairs(list) do
    if x.hops == 0 and x.shared then
      shared[#shared + 1] = x
    elseif x.hops == 0 then
      if x.test.path ~= last then
        last = x.test.path
        out[#out + 1] = row()
        out[#out + 1] = file_row(last)
      end
      out[#out + 1] = test_row(x.test, 1, width, x, true)
    else
      local g = through[x.top]
      if not g then
        g = {}
        through[x.top] = g
        order[#order + 1] = x.top
      end
      g[#g + 1] = x
    end
  end
  shared_rows(out, shared)
  if #order == 0 then
    return
  end
  out[#out + 1] = row()
  out[#out + 1] = row():add(' through other functions', 'SeamSection')
  for i, id in ipairs(order) do
    if i > THROUGH then
      out[#out + 1] = row():add(('  and %s more'):format(plural(#order - THROUGH, 'function')), 'SeamLabel')
      break
    end
    local n, g = m.graph.nodes[id], through[id]
    local r = row { at = { path = n.path, line = math.max(1, n.line), name = n.name } }
    out[#out + 1] = r:add('  ' .. draw.shape(n), 'SeamName'):add('   ' .. plural(#g, 'test') .. '   ' .. n.path:match '[^/]+$', 'SeamLabel')
    for k = 1, math.min(#g, #g == UNDER + 1 and #g or UNDER) do
      out[#out + 1] = test_row(g[k].test, 3, width, g[k])
    end
    if #g > UNDER + 1 then
      out[#out + 1] = row():add(('           %d more'):format(#g - UNDER), 'SeamLabel')
    end
  end
end

-- how many of `list` call it themselves, how many come through others, and
-- how many are only set up with it
local function counts(list)
  local n, set = 0, 0
  for _, x in ipairs(list) do
    n = n + (x.hops == 0 and not x.shared and 1 or 0)
    set = set + (x.hops == 0 and x.shared and 1 or 0)
  end
  return n, #list - n - set, set
end

-- how many test files call it
local function own_files(list)
  local seen, n = {}, 0
  for _, x in ipairs(list) do
    if x.hops == 0 and not x.shared and not seen[x.test.path] then
      seen[x.test.path] = true
      n = n + 1
    end
  end
  return n
end

local function said(list)
  local own, far, set = counts(list)
  if own + far == 0 and set > 0 then
    return 'no test calls it, ' .. plural(set, 'test') .. (set == 1 and ' is' or ' are') .. ' set up with it', 'SeamLabel'
  elseif own + far == 0 then
    return 'no test reaches it', 'SeamSignChange'
  elseif own == 0 then
    return 'no test calls it, ' .. far .. (far == 1 and ' reaches' or ' reach') .. ' it through other functions', 'SeamLabel'
  end
  return own .. (own == 1 and ' test calls it' or ' tests call it') .. (far > 0 and (', %d more through other functions'):format(far) or ''), 'SeamLabel'
end

---------------------------------------------------------------- a function

local function draw_fn(out, m, id, all, ctx)
  local C = on()
  local list = tested.of(m, id)
  if not C then
    out[#out + 1] = row():add(' ' .. said(list), select(2, said(list)))
    return listed(out, m, list, ctx.width)
  end
  local ch = tested.changed_of(m, C, id)
  if #ch == 0 then
    local text, hl = said(list)
    out[#out + 1] = row():add(' ' .. text .. (#list > 0 and ', none of them changed' or ''), hl)
    return listed(out, m, list, ctx.width)
  end
  out[#out + 1] = row():add(' ' .. tally(ch), 'SeamBold'):add('   ' .. said(list), 'SeamLabel')
  for _, c in ipairs(ch) do
    change_rows(out, C, c, ctx)
  end
  if all then
    listed(out, m, list, ctx.width)
  end
end

---------------------------------------------------------------- a file

-- `name()  name()` on as many rows as they need
local function names_rows(out, ns, width)
  local r = row():add '  '
  for _, n in ipairs(ns) do
    local s = draw.shape(n)
    if r.w + #s + 2 > width and r.w > 2 then
      out[#out + 1] = r
      r = row():add '  '
    end
    -- the row goes to the first on it
    r.meta.at = r.meta.at or { path = n.path, line = math.max(1, n.line), name = n.name }
    r:add(s, 'SeamName'):add '  '
  end
  out[#out + 1] = r
end

local function draw_file(out, m, path, all, ctx)
  local C = on()
  local subjects = tested.subjects(m, path)
  if #subjects == 0 then
    out[#out + 1] = row():add(' no functions here to test', 'SeamLabel')
    return
  end
  local f = C and changes.file(C, path)
  local none = {}
  for _, n in ipairs(subjects) do
    local d = f and f.by[n.name]
    local count = not C or (d and d.state and not require('seam.bare').only_said(C, path, d))
    if count and #tested.reach(m, n.id) == 0 then
      none[#none + 1] = n
    end
  end
  if #none > 0 then
    out[#out + 1] = row():add(C and ' changed, and no test reaches' or ' no test reaches', 'SeamSignChange')
    names_rows(out, none, ctx.width)
  end
  if C then
    local seen, ch = {}, {}
    for _, n in ipairs(subjects) do
      for _, c in ipairs(tested.changed_of(m, C, n.id)) do
        if not seen[c] then
          seen[c] = true
          ch[#ch + 1] = c
        end
      end
    end
    if #out > 0 then
      out[#out + 1] = row()
    end
    out[#out + 1] = row():add(#ch > 0 and ' ' .. tally(ch) or ' no test that reaches it changed', #ch > 0 and 'SeamBold' or 'SeamLabel')
    for _, c in ipairs(ch) do
      change_rows(out, C, c, ctx)
    end
    if #ch > 0 and not all then
      return
    end
  end
  local where = nil
  for _, n in ipairs(subjects) do
    local list = tested.of(m, n.id)
    if #list > 0 then
      if #out > 0 then
        out[#out + 1] = row()
      end
      local own, far = counts(list)
      local r = row({ at = { path = path, line = math.max(1, n.line), name = n.name } }):add(' ' .. draw.shape(n), 'SeamName')
      r:add('   ' .. (own > 0 and plural(own, 'test') or 'no test of its own') .. (far > 0 and (', %d through others'):format(far) or ''), 'SeamLabel')
      out[#out + 1] = r
      local last
      for _, x in ipairs(list) do
        if x.hops == 0 and not x.shared then
          -- the file said where it is not the one said above
          if x.test.path ~= last then
            last = x.test.path
            if last ~= where then
              where = last
              out[#out + 1] = file_row(last)
            elseif own_files(list) > 1 then
              out[#out + 1] = file_row(last)
            end
          end
          out[#out + 1] = test_row(x.test, 1, ctx.width, x)
        end
      end
      shared_rows(
        out,
        vim.tbl_filter(function(x)
          return x.hops == 0 and x.shared ~= nil
        end, list)
      )
    end
  end
end

---------------------------------------------------------------- a test file

-- what each line of a test file calls that is not a test's: the names, by line
local function calls_at(m, path)
  m.test_calls = m.test_calls or {}
  if not m.test_calls[path] then
    local by = {}
    m.test_calls[path] = by
    for _, e in ipairs(m.exports or {}) do
      if not index.is_test(e.path) and e.kind ~= 'type' and e.kind ~= 'interface' then
        for _, u in ipairs(e.uses or {}) do
          if u.path == path and u.role ~= 'type' then
            by[u.line] = by[u.line] or {}
            table.insert(by[u.line], { name = draw.shape(e), col = u.col })
          end
        end
      end
    end
  end
  return m.test_calls[path]
end

local function draw_test_file(out, m, path, all, ctx)
  local C = on()
  local tests = tested.read(path, path).tests
  if C and not all then
    local ch = tested.changed_in(C, path)
    if #ch > 0 then
      out[#out + 1] = row():add(' ' .. tally(ch), 'SeamBold'):add('   ' .. plural(#tests, 'test') .. ' in the file now', 'SeamLabel')
      for _, c in ipairs(ch) do
        change_rows(out, C, c, ctx)
      end
      return
    end
    out[#out + 1] = row():add(' none of its tests changed, what changed is around them', 'SeamLabel')
  end
  if #tests == 0 then
    out[#out + 1] = row():add(' no tests written here', 'SeamLabel')
    return
  end
  local by, suite = calls_at(m, path), nil
  for _, t in ipairs(tests) do
    if t.suite ~= suite then
      suite = t.suite
      if #out > 0 then
        out[#out + 1] = row()
      end
      if suite ~= '' then
        out[#out + 1] = row():add(' ' .. trunc(suite, ctx.width - 2), 'SeamSection')
      end
    end
    local r = test_row(t, 1, ctx.width)
    out[#out + 1] = r
    local names, seen = {}, {}
    for l = t.line, t.e do
      for _, c in ipairs(by[l] or {}) do
        if not seen[c.name] then
          seen[c.name] = true
          names[#names + 1] = c.name
        end
      end
    end
    if #names > 0 then
      out[#out + 1] = row({ at = r.meta.at }):add('          ' .. trunc(table.concat(names, '  '), ctx.width - 11), 'SeamDim')
    end
  end
end

---@param out table[]
---@param x seam.ORow
---@param m table
---@param display string
---@param ctx seam.ViewCtx
function M.draw(out, x, m, display, ctx)
  local all = display ~= 'changed'
  if x.kind == 'fn' then
    draw_fn(out, m, x.id, all, ctx)
  elseif index.is_test(x.path) then
    draw_test_file(out, m, x.path, all, ctx)
  else
    draw_file(out, m, x.path, all, ctx)
  end
  -- `J` goes to what a row is of
  for _, r in ipairs(out) do
    local at = r.meta.at
    r.meta.go = at and { kind = 'file', path = at.path, line = at.line } or nil
  end
end

return M
