-- The Tests view. On a function, the tests that call it, by their titles,
-- then those that reach it through other functions. On a file, the same
-- for each function of it, those no test reaches first. On a test file,
-- its tests, and on a folder of the changes to read that has only test files
-- those of each. With the diff on, the tests the range changed, and first the
-- changed code that no test reaches. A test is its titles, whole; opened
-- (seam.views.testkeys) its code is under it, its own diff when it changed.
-- seam.tested says what reached means.
local changed = require 'seam.views.changed'
local changes = require 'seam.changes'
local diff = require 'seam.diff'
local draw = require 'seam.draw'
local index = require 'seam.index'
local signs = require 'seam.signs'
local st = require 'seam.state'
local tested = require 'seam.tested'
local wrap_text = require('seam.review.draw').wrap_text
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

--- Is the row tests and nothing else: a test file, or a folder of the changes to read with only
--- those? Then what there is to read of it first is what its tests say.
---@param x seam.ORow
---@return boolean
function M.only(x)
  if x.kind == 'dir' then
    return x.files ~= nil and #x.files > 0 and vim.iter(x.files):all(index.is_test)
  end
  return (x.kind == 'file' or (x.kind == 'gone' and x.file ~= nil)) and index.is_test(x.path)
end

---@param x seam.ORow
---@return boolean
function M.has(x)
  return x.kind == 'file' or x.kind == 'fn' or M.only(x)
end

local function on()
  return changed.on() and changes.get() or nil
end

--- The ways to show it: with the diff on, the changed tests alone or all of them.
function M.displays()
  return on() and M.DISPLAYS or { 'all' }
end

---------------------------------------------------------------- open and closed

--- What the view keeps for the session: the tests opened (true) and closed
--- (false) by hand, by the `test` their rows' meta has; `all`, every other
--- one open.
---@return { open: table<string, boolean>, all: boolean }
function M.kept()
  st.tests = st.tests or { open = {}, all = false }
  return st.tests
end

--- Is the test open?
---@param key string
---@return boolean
function M.is_open(key)
  local s = M.kept()
  if s.open[key] == nil then
    return s.all
  end
  return s.open[key]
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

---------------------------------------------------------------- a test in the view

-- what the range did to a test there is now, whether the diff is on or not
local function change_of(C, t)
  C.test_change = C.test_change or {}
  local c = C.test_change[t]
  if c == nil then
    c = false
    for _, x in ipairs(tested.changed(C)[t.path] or {}) do
      if x.to == t and x.state then
        c = x
      end
    end
    C.test_change[t] = c
  end
  return c or nil
end

-- a test's lines as they are
local function written(out, t)
  local items = {}
  for l = t.s, t.e do
    items[#items + 1] = { kind = 'same', b = l - t.s + 1 }
  end
  changed.lines(out, items, nil, t.path, t.path, 0, t.s - 1)
end

-- what is said after a test's titles
local function after_title(t, c, x)
  local out = {}
  local function put(s, hl)
    out[#out + 1] = { '  ' .. s, hl }
  end
  if c and on() then
    if c.add > 0 then
      put('+' .. c.add, 'SeamSignAdd')
    end
    if c.del > 0 then
      put('-' .. c.del, 'SeamSignDelete')
    end
    if why(c) then
      put(trunc(why(c), 48), M.note_hl(c.note))
    end
    if c.moved then
      put('moved from ' .. c.moved:match '[^/]+$', 'SeamLabel')
    end
  end
  if t.off and not (c and on() and c.note) then
    put(t.off == 'todo' and 'todo' or 'skipped', 'SeamSignChange')
  end
  if x and x.set_up then
    put('in its set-up', 'SeamLabel')
  elseif x and x.helper then
    put('by ' .. x.helper .. '()', 'SeamLabel')
  end
  return out
end

---@class seam.TestShown
---@field t seam.Test
---@field c seam.TestChange|nil what the range did to it
---@field x seam.TestOf|nil how it gets to the function it is listed for
---@field group string|nil what it is listed for, a test being there once for each
---@field indent integer|nil
---@field calls string|nil what it calls, said when it is open

-- `text` after what `r` has, on as many rows as it needs, each under the first; the last of them
local function add_whole(out, r, text, hl, width)
  local under, meta = r.w, { at = r.meta.at, test = r.meta.test }
  for i, line in ipairs(wrap_text(text, width - under - 1)) do
    r = i == 1 and r or row(vim.deepcopy(meta)):add(string.rep(' ', under))
    out[#out + 1] = r:add(line, hl)
  end
  return r
end

-- a test: its sign, its titles, and what else there is to say of it; open,
-- its lines under that
---@param o seam.TestShown
local function test_rows(out, o, width)
  local t, C = o.t, changes.get()
  local c = o.c or C and change_of(C, t)
  local now = not c or c.to ~= nil
  local key = (o.group or '') .. '\n' .. t.path .. '\n' .. (now and '' or '-') .. t.id
  local open = M.is_open(key)
  local at = { path = t.path, line = now and t.line or 1 }
  -- closed, `]c` stops at it; open, at the changes in it
  local r = row { at = at, test = key, head = true, open = open, change = (c and on() and not open) or nil }
  local s = c and SIGN[c.state]
  r:add(s or ' ', s and signs.HL[s]):add(string.rep(' ', o.indent or 1)):add(open and '▾ ' or '▸ ', 'SeamText')
  local under = r.w
  r = add_whole(out, r, t.title, not now and 'SeamGone' or t.off and 'SeamLabel' or 'SeamText', width)
  local after, w = after_title(t, c, o.x), 0
  for _, a in ipairs(after) do
    w = w + vim.api.nvim_strwidth(a[1])
  end
  if w > 0 and r.w + w > width then
    r = row({ at = at, test = key }):add(string.rep(' ', under - 2))
    out[#out + 1] = r
  end
  for _, a in ipairs(after) do
    r:add(a[1], a[2])
  end
  if not open then
    return
  end
  local first = #out + 1
  if o.calls then
    out[#out + 1] = row({ at = at }):add('          ' .. trunc('calls  ' .. o.calls, width - 11), 'SeamDim')
  end
  if c and on() then
    M.diff(out, C, c, true)
  else
    written(out, t)
  end
  out[#out + 1] = row()
  for i = first, #out do
    out[i].meta.test = key
  end
end

-- the suites a test is in, over it when the one above is not in them
local function suite_row(out, t, last, width)
  if t.suite ~= '' and t.suite ~= last then
    add_whole(out, row():add '  ', t.suite, 'SeamLabel', width)
  end
  return t.suite
end

local function file_row(path, n)
  local r = row({ kind = 'file', path = path }):add(' ' .. path:match '[^/]+$', 'SeamText')
  return r:add('  ' .. (path:match '^(.*)/' or ''), 'SeamDim'):add(n and '  ' .. n or '', 'SeamLabel')
end

-- the changed tests, under the file each is in
local function change_rows(out, list, width)
  list = vim.list_slice(list)
  table.sort(list, function(a, b)
    if a.path ~= b.path then
      return a.path < b.path
    end
    return (a.to or a.from).line < (b.to or b.from).line
  end)
  local last, suite
  for _, c in ipairs(list) do
    if c.path ~= last then
      last, suite = c.path, nil
      out[#out + 1] = row()
      out[#out + 1] = file_row(last)
    end
    suite = suite_row(out, c.to or c.from, suite, width)
    test_rows(out, { t = c.to or c.from, c = c }, width)
  end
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
  local last, suite
  local through, order = {}, {}
  local shared = {}
  for _, x in ipairs(list) do
    if x.hops == 0 and x.shared then
      shared[#shared + 1] = x
    elseif x.hops == 0 then
      if x.test.path ~= last then
        last, suite = x.test.path, nil
        out[#out + 1] = row()
        out[#out + 1] = file_row(last)
      end
      suite = suite_row(out, x.test, suite, width)
      test_rows(out, { t = x.test, x = x, group = 'by' }, width)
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
      test_rows(out, { t = g[k].test, x = g[k], group = id, indent = 3 }, width)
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
  change_rows(out, ch, ctx.width)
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
    change_rows(out, ch, ctx.width)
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
          test_rows(out, { t = x.test, x = x, group = n.id }, ctx.width)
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
      out[#out + 1] = row()
      local suite
      for _, c in ipairs(ch) do
        suite = suite_row(out, c.to or c.from, suite, ctx.width)
        test_rows(out, { t = c.to or c.from, c = c }, ctx.width)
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
        add_whole(out, row():add ' ', suite, 'SeamSection', ctx.width)
      end
    end
    local names, seen = {}, {}
    for l = t.line, t.e do
      for _, c in ipairs(by[l] or {}) do
        if not seen[c.name] then
          seen[c.name] = true
          names[#names + 1] = c.name
        end
      end
    end
    test_rows(out, { t = t, calls = #names > 0 and table.concat(names, '  ') or nil }, ctx.width)
  end
end

---------------------------------------------------------------- a folder of test files

local function draw_test_files(out, m, x, all, ctx)
  local C = on()
  if C and not all then
    local ch, around = {}, {}
    for _, path in ipairs(x.files) do
      local got = tested.changed_in(C, path)
      vim.list_extend(ch, got)
      if #got == 0 then
        around[#around + 1] = path
      end
    end
    if #ch > 0 then
      out[#out + 1] = row():add(' ' .. tally(ch), 'SeamBold')
      change_rows(out, ch, ctx.width)
    end
    if #around > 0 then
      if #out > 0 then
        out[#out + 1] = row()
      end
      out[#out + 1] = row():add(' no test in them changed, what changed is around the tests', 'SeamLabel')
      for _, path in ipairs(around) do
        out[#out + 1] = file_row(path)
      end
    end
    return
  end
  for _, path in ipairs(x.files) do
    if #out > 0 then
      out[#out + 1] = row()
    end
    out[#out + 1] = file_row(path)
    draw_test_file(out, m, path, true, ctx)
  end
end

--- A test's titles whole, over its lines: the suites it is in, then its own.
---@param out table[]
---@param c seam.TestChange
---@param width integer
function M.titles(out, c, width)
  local t = c.to or c.from
  suite_row(out, t, nil, width)
  add_whole(out, row():add '  ', t.title, c.to and 'SeamBold' or 'SeamGone', width)
  out[#out + 1] = row()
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
  elseif x.kind == 'dir' then
    draw_test_files(out, m, x, all, ctx)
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
