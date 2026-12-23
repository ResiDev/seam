-- The reading list, `gc`: every file the range changed, once, in parts: the
-- code, then tests, the files that are not TypeScript, those a tool writes,
-- and those where only comments or blank lines changed. A part's files are in
-- their folders, as in the tree, or on `s` one after another, the most
-- changed and used first. `f` `t` `v` `e` of the tree's bar say what a file
-- opens to; fewer than all of it, the files of code with none of those
-- changed are left out, and counted. Nothing else git names is left out but
-- what the filter hides, and that is counted too. `x` ticks a file off as
-- read: kept on disk by what the file was and is, so a tick holds from one
-- session to the next and is gone once either end changes.
local bare = require 'seam.bare'
local changes = require 'seam.changes'
local code = require 'seam.code'
local graph = require 'seam.graph'
local index = require 'seam.index'
local outline = require 'seam.outline'
local signs = require 'seam.signs'
local st = require 'seam.state'
local tested = require 'seam.tested'
local tree = require 'seam.tree'
local M = {}

--- The list's parts, in its order; the first needs no title.
M.GROUPS = {
  { key = 'code', title = 'Code' },
  { key = 'tests', title = 'Tests' },
  { key = 'other', title = 'Not TypeScript' },
  { key = 'generated', title = 'Written by a tool' },
  { key = 'comments', title = 'Only comments or blank lines' },
}

-- how long working out the order may hold the screen at a time, in ms, and how long keys have between
M.BUDGET, M.REST = 12, 1
-- how long the key that opens a list waits for it, when no more than MANY files are still to be looked
-- at and it is most often there by then
M.MANY, M.WAIT = 60, 60

---------------------------------------------------------------- what a file's change is

local LOCKS = {
  ['pnpm-lock.yaml'] = true,
  ['package-lock.json'] = true,
  ['yarn.lock'] = true,
  ['bun.lock'] = true,
  ['bun.lockb'] = true,
  ['Cargo.lock'] = true,
}

--- Does a tool write this file?
---@param path string
---@return boolean
function M.generated(path)
  return LOCKS[path:match '[^/]+$'] == true or path:match '%.gen%.[cm]?[jt]sx?$' ~= nil or ('/' .. path):find('/_generated/', 1, true) ~= nil
end

---@class seam.Reading one changed file of the list
---@field path string
---@field group string its part, a key of GROUPS
---@field state 'new'|'changed'|'gone'
---@field lines integer the lines of code added and removed, comments and blank lines left out
---@field add integer
---@field del integer
---@field used integer the functions outside it that call into it
---@field tests seam.TestWord|nil how the change is tested, or what became of its tests; false when there is nothing to say, nil while not yet worked out

---@param m table
---@param C seam.Changes
---@param path string
---@return seam.Reading
local function entry(m, C, path)
  local other = C.others[path]
  if other then
    local group = M.generated(path) and 'generated' or 'other'
    return { path = path, group = group, state = other.state, lines = other.add + other.del, add = other.add, del = other.del, used = 0 }
  end
  local add, del = changes.stat(C, path)
  local e = { path = path, state = C.files[path], add = add, del = del, used = (outline.count(outline.fan(m), 'f:' .. path)) }
  if M.generated(path) then
    e.group, e.lines = 'generated', add + del
    return e
  end
  local a, d = changes.counted(bare.text(changes.key(C, path, 'from')), bare.text(changes.key(C, path, 'to')))
  e.lines = a + d
  -- a file new or gone is that, whatever is in it
  e.group = e.lines == 0 and e.state == 'changed' and 'comments' or index.is_test(path) and 'tests' or 'code'
  return e
end

--- How much there is to check in a file: the lines of code changed, times
--- the functions that call into it and itself.
---@param e seam.Reading
---@return integer
function M.weight(e)
  return e.lines * (1 + e.used)
end

---------------------------------------------------------------- the list

-- the paths of the range the filter lets through, and how many it hides
local function paths(m, C)
  local top, out, hidden = graph.visible(m, 'top'), {}, 0
  for _, list in ipairs { C.list, vim.tbl_keys(C.others) } do
    for _, p in ipairs(list) do
      if top(p) then
        out[#out + 1] = p
      else
        hidden = hidden + 1
      end
    end
  end
  table.sort(out)
  return out, hidden
end

---@class seam.TestWord
---@field text string
---@field look boolean|nil it is one to look at
---@field gone boolean|nil

-- of the code changed, what to look at first: that no test reaches it, else
-- how many tests changed with it, else that those there are stayed the same
---@param t seam.Tested
---@return seam.TestWord|false
local function word(t)
  if t.of == 0 then
    return false
  elseif t.none > 0 then
    return { text = t.none == t.of and 'none' or 'none for ' .. t.none, look = true }
  elseif t.changed > 0 then
    -- what every test is set up with counts them all: how many says nothing past this
    return { text = (t.changed > 99 and '99+' or t.changed) .. (t.new == t.changed and ' new' or ' changed') }
  end
  return { text = 'same' }
end

-- of a test file, the same: its tests gone, no longer run, checking less, else changed
local function test_word(C, path)
  local list, n = tested.changed_in(C, path), {}
  for _, c in ipairs(list) do
    local k = c.note == 'gone' and 'gone'
      or (c.note == 'skipped' or c.note == 'todo' or c.note == 'only') and 'skipped'
      or c.note == 'fewer checks' and 'fewer'
      or c.state
    n[k] = (n[k] or 0) + 1
  end
  if n.gone then
    return { text = n.gone .. ' gone', look = true, gone = true }
  elseif n.skipped then
    return { text = n.skipped .. ' skipped', look = true }
  elseif n.fewer then
    return { text = 'fewer checks', look = true }
  elseif n.changed then
    return { text = n.changed .. ' changed' }
  elseif n.new then
    return { text = n.new .. ' new' }
  end
  for _, c in ipairs(tested.changed(C)[path] or {}) do
    if c.moved then
      return { text = 'moved' }
    end
  end
  return C.files[path] == 'gone' and { text = 'moved' } or false
end

---@param m table
---@param C seam.Changes
---@param e seam.Reading
local function tests_of(m, C, e)
  if index.is_test(e.path) and C.files[e.path] then
    return test_word(C, e.path)
  elseif e.group == 'code' and e.state ~= 'gone' then
    return word(tested.say(m, C, e.path))
  end
  return false
end

--- How the change to one function is tested, its row in the list; that only
--- its comment changed instead.
---@param m table
---@param C seam.Changes
---@param id string
---@return seam.TestWord|false
function M.of_fn(m, C, id)
  local n = m.graph.nodes[id]
  local d = changes.decl(C, n.path, n.name)
  if index.is_test(n.path) or not d then
    return false
  elseif bare.only_said(C, n.path, d) then
    return { text = 'comment' }
  elseif n.kind == 'value' and not vim.tbl_contains(tested.subjects(m, n.path), n) then
    return false
  end
  return word(tested.say(m, C, n.path, id))
end

-- How each file is tested, the next of them for `ms` milliseconds; has every one been said?
local function test_more(m, C, L, ms)
  local t0 = vim.uv.hrtime()
  while L.tested < #L.out and (vim.uv.hrtime() - t0) / 1e6 < ms do
    L.tested = L.tested + 1
    L.out[L.tested].tests = tests_of(m, C, L.out[L.tested])
  end
  return L.tested == #L.out
end

-- the list is there to read without it: how each file is tested, worked out
-- after, a piece at a time, `done` called as the last is
local function test_them(m, C, L, done)
  if L.testing or L.tested == #L.out then
    return
  end
  L.testing = true
  local last = vim.uv.hrtime()
  local function on()
    if changes.get() ~= C or C.reading ~= L then
      return
    end
    local all = test_more(m, C, L, M.BUDGET)
    -- those worked out so far shown now and then, not a redraw a piece
    if done and (all or (vim.uv.hrtime() - last) / 1e6 > 700) then
      last = vim.uv.hrtime()
      done()
    end
    if not all then
      vim.defer_fn(on, M.REST)
    end
  end
  vim.defer_fn(on, M.REST)
end

-- the list as it is now: of the filter's leave, and how far it is worked out
local function list_of(m, C)
  local L = C.reading
  if not (L and L.m == m and L.visible == m.visible) then
    L = { m = m, visible = m.visible, out = {}, at = 0, step = 0, tested = 0 }
    L.paths, L.hidden = paths(m, C)
    C.reading = L
  end
  return L
end

-- the files in their order, once every one has been looked at
local function put_in_order(C, L)
  local rank = {}
  for i, g in ipairs(M.GROUPS) do
    rank[g.key] = i
  end
  -- a test file that lost something before those that only changed
  local function lost(e)
    return e.group == 'tests' and e.tests and e.tests.look and 0 or 1
  end
  for _, e in ipairs(L.out) do
    if e.group == 'tests' then
      e.tests = test_word(C, e.path)
    end
  end
  table.sort(L.out, function(a, b)
    if a.group ~= b.group then
      return rank[a.group] < rank[b.group]
    elseif lost(a) ~= lost(b) then
      return lost(a) < lost(b)
    end
    local wa, wb = M.weight(a), M.weight(b)
    if wa ~= wb then
      return wa > wb
    end
    return a.path < b.path
  end)
end

-- What is read of one changed file: what its entry is made of, then what the rows and the order ask of
-- every file at once. A step runs whole, and one version of a file of thousands of lines is a tenth of a second
local STEPS = {}
for _, side in ipairs { 'from', 'to' } do
  STEPS[#STEPS + 1] = function(C, p)
    local k = changes.key(C, p, side)
    if k then
      code.tree(k)
    end
  end
  STEPS[#STEPS + 1] = function(C, p)
    bare.lines(changes.key(C, p, side))
  end
end
vim.list_extend(STEPS, {
  changes.changed,
  function(C, p)
    if index.is_test(p) then
      tested.both(C, p)
    end
  end,
})

-- the next files of the list looked at, for `ms` milliseconds; is it whole?
local function more(m, C, L, ms)
  local t0 = vim.uv.hrtime()
  while not L.whole and (vim.uv.hrtime() - t0) / 1e6 < ms do
    local p = L.paths[L.at + 1]
    if not L.used then
      -- who uses what, of the whole repo, made once a model
      outline.fan(m)
      L.used = true
    elseif not p then
      put_in_order(C, L)
      L.whole = true
    elseif C.files[p] and L.step < #STEPS then
      L.step = L.step + 1
      STEPS[L.step](C, p)
    else
      L.at, L.step = L.at + 1, 0
      L.out[L.at] = entry(m, C, p)
    end
  end
  return L.whole
end

--- Some of the list worked out before it is asked for, then how its files are tested, `ms`
--- milliseconds of it and what one file takes; false when there is none left.
---@param m table
---@param C seam.Changes
---@param ms number
---@return boolean
function M.ahead(m, C, ms)
  local L = list_of(m, C)
  if not L.whole then
    more(m, C, L, ms)
    return true
  end
  return not test_more(m, C, L, ms)
end

--- The files changed, by part, the most changed and used first; nil with how many are worked
--- out of how many while it is being made, a piece at a time, `done` called
--- once it is whole.
---@param m table
---@param C seam.Changes
---@param done? fun()
---@return seam.Reading[]|nil, integer, integer
function M.list(m, C, done)
  local L = list_of(m, C)
  -- a list there soon is waited for rather than said to be on its way
  if not L.whole and not L.going and #L.paths - L.at <= M.MANY then
    more(m, C, L, M.WAIT)
  end
  if L.whole then
    test_them(m, C, L, done)
    return L.out, #L.paths, #L.paths
  end
  if not L.going then
    L.going = true
    local function on()
      -- another range, or the model made again: its own list then
      if changes.get() ~= C or C.reading ~= L then
        return
      end
      if more(m, C, L, M.BUDGET) then
        test_them(m, C, L, done)
        if done then
          done()
        end
      else
        vim.defer_fn(on, M.REST)
      end
    end
    vim.defer_fn(on, M.REST)
  end
  return nil, L.at, #L.paths
end

--- How many changed files the filter hides from the list.
---@return integer
function M.hidden()
  local C = changes.get()
  return C and C.reading and C.reading.hidden or 0
end

local SIGN = { new = '+', changed = '~', gone = '_' }

-- a changed test's row, under the row `over` is the key of; `named`, its file in its key
local function test_row(c, over, depth, named)
  local t = c.to or c.from
  return {
    key = over .. '\ntest:' .. (named and c.path .. ' ' or '') .. (c.to and '' or '-') .. t.id,
    kind = 'test',
    path = c.path,
    name = t.title,
    change = c,
    line = c.to and t.line or nil,
    end_line = c.to and t.e or nil,
    depth = depth,
    can_open = false,
    open = false,
    seen = false,
    sign = SIGN[c.state],
    add = c.add,
    del = c.del,
    tests = c.note and { text = c.note, look = c.note ~= 'renamed', gone = c.note == 'gone' } or c.moved and { text = 'moved' } or nil,
  }
end

--- The declarations of the file that changed, those of the kinds `o` lists.
---@param C seam.Changes
---@param o seam.Outline
---@param path string
---@return seam.DeclChange[]
function M.decls(C, o, path)
  local sh = o.shows or { f = true, t = true, v = true }
  local out = {}
  for _, d in ipairs(changes.changed(C, path)) do
    -- its line is only looked at for `e`
    if outline.takes(sh, d.kind, sh.e and changes.lines(changes.key(C, path, d.to and 'to' or 'from'))[(d.to or d.from).line] or nil) then
      out[#out + 1] = d
    end
  end
  return out
end

-- Do `f` `t` `v` `e` leave any kind out? Then the files with a change of those kinds are listed, a
-- test being of none of them, and the others of each part are in one row, closed (rest_row).
local function narrowed(o)
  return o.shows ~= nil and outline.shows_word(o) ~= nil
end

-- a changed file's rows opened: its declarations that changed, in its
-- order, one opened to the tests that changed with it; a test file's tests
-- that did, those to look at first on top; `depth` theirs
local function decl_rows(m, C, o, path, depth)
  local out, fns, types = {}, {}, {}
  for _, n in ipairs(m.graph and outline.by_file(m.graph)[path] or {}) do
    if n.kind ~= 'module' then
      fns[n.name] = fns[n.name] or n
    end
  end
  for _, t in ipairs(require('seam.written').types(path) or {}) do
    types[t.name] = t
  end
  if index.is_test(path) and not narrowed(o) then
    for _, c in ipairs(tested.changed_in(C, path)) do
      out[#out + 1] = test_row(c, 'f:' .. path, depth)
    end
  end
  for _, d in ipairs(M.decls(C, o, path)) do
    local n, t = fns[d.name], types[d.name]
    local r
    if d.state == 'gone' then
      r = { key = 'f:' .. path .. '\n-' .. d.name, kind = 'gone', path = path, name = d.name, decl = d.from }
    elseif n then
      r = { key = 'f:' .. path .. '\n' .. n.id, kind = 'fn', path = path, id = n.id }
    elseif t then
      r = { key = 'f:' .. path .. '\ntype:' .. t.name, kind = 'type', path = path, name = t.name, line = t.line, end_line = t.end_line, decl_kind = t.kind }
    end
    if r then
      r.depth, r.can_open, r.open, r.seen = depth, false, false, false
      r.sign = signs.of(m, r, C)
      r.add, r.del = signs.stat(m, r, C)
      r.tests = r.kind == 'fn' and M.of_fn(m, C, r.id) or nil
      out[#out + 1] = r
      local with = r.kind == 'fn' and r.tests and r.tests.text ~= 'comment' and tested.changed_of(m, C, r.id) or {}
      r.can_open = #with > 0
      r.open = r.can_open and o.open[r.key] == true
      for _, c in ipairs(r.open and with or {}) do
        out[#out + 1] = test_row(c, r.key, depth + 1, true)
      end
    end
  end
  return out
end

--- Has the file rows to open to: the tests changed in a test file, one gone
--- with it too, or the declarations new or changed in another.
---@param C seam.Changes
---@param o seam.Outline
---@param e seam.Reading
---@return boolean
function M.opens(C, o, e)
  return (index.is_test(e.path) and not narrowed(o) and #tested.changed_in(C, e.path) > 0) or (e.state ~= 'gone' and #M.decls(C, o, e.path) > 0)
end

-- the row of a changed file, and those it is open to; `whole`, see seam.ORow
local function file_row(out, m, C, o, e, depth, whole)
  local key = 'f:' .. e.path
  local gone, other = e.state == 'gone', C.others[e.path] ~= nil
  local r = {
    key = key,
    kind = gone and not other and 'gone' or other and 'other' or 'file',
    file = gone and not other or nil,
    name = e.path:match '[^/]+$',
    depth = depth,
    path = e.path,
    sign = SIGN[e.state],
    add = e.add,
    del = e.del,
    whole = whole,
    -- of a file gone nothing is left to count
    used = not other and not gone and e.group ~= 'tests' and e.used or nil,
    tests = e.tests or nil,
    seen = false,
    can_open = not other and e.group ~= 'comments' and M.opens(C, o, e),
  }
  r.open = r.can_open and o.open[key] == true
  out[#out + 1] = r
  if r.open then
    vim.list_extend(out, decl_rows(m, C, o, e.path, depth + 1))
  end
end

-- a folder is in each part that has a file of it, a row of its own in each
local function dir_key(group, path)
  return 'd:' .. (group == 'code' and '' or group .. ':') .. path
end

-- a part's files in their folders (seam.tree), the packages with no file here left out; the last of
-- each group is kept, for the keys that change what is open in it and not what is there
local function walked(m, C, part, group)
  local L = C.reading
  L.walked = L.walked or {}
  local had = L.walked[group]
  if had and vim.deep_equal(had.part, part) then
    return had.items
  end
  local entries = {}
  for _, e in ipairs(part) do
    entries[e.path] = e
  end
  local items = tree.walk({ ispkg = m.ispkg, pkgsorted = {} }, entries)
  L.walked[group] = { part = part, items = items }
  return items
end

-- a part's files in their folders, as the tree has them, a folder with the lines of those in it;
-- `under` how deep they start
local function in_folders(out, m, C, o, part, group, under, whole)
  local over, shut = {}, nil
  for _, it in ipairs(walked(m, C, part, group)) do
    if shut and it.depth <= shut then
      shut = nil
    end
    for d = #over, it.depth + 1, -1 do
      over[d] = nil
    end
    local e = it.payload
    if e then
      for _, dir in ipairs(over) do
        dir.files[#dir.files + 1] = e.path
        dir.add, dir.del = dir.add + e.add, dir.del + e.del
        dir.sign = (not dir.sign or dir.sign == '+') and e.state == 'new' and '+' or '~'
      end
      if not shut then
        file_row(out, m, C, o, e, under + it.depth, whole)
      end
    else
      local key = dir_key(group, it.path)
      local r = {
        key = key,
        kind = 'dir',
        depth = under + it.depth,
        path = it.path,
        item = it,
        seen = false,
        can_open = true,
        add = 0,
        del = 0,
        files = {},
        whole = whole,
      }
      r.open = o.open[key] ~= false
      over[it.depth + 1] = r
      if not shut then
        out[#out + 1] = r
        shut = not r.open and it.depth or nil
      end
    end
  end
end

-- where the files of a part that `f` `t` `v` `e` leave out are, as a part of their own
local function rest_of(group)
  return 'rest-' .. group
end

local function files_of(out, m, C, o, part, group, under, whole)
  if not o.flat then
    return in_folders(out, m, C, o, part, group, under, whole)
  end
  for _, e in ipairs(part) do
    file_row(out, m, C, o, e, under, whole)
  end
end

-- The files of a part with no change of the kinds that are on, `rest`, as one row, closed until it
-- is opened: so the list says where they are, the tests among them, and why they are not in it.
-- Opened for what they are, they have every kind.
local function rest_row(out, m, C, o, rest, group, more)
  local r = {
    key = dir_key(rest_of(group), ''),
    kind = 'dir',
    depth = 0,
    path = '',
    seen = false,
    can_open = true,
    sign = '~',
    -- its lines are not counted: what it says needs their room
    add = 0,
    del = 0,
    files = {},
    whole = true,
  }
  for _, e in ipairs(rest) do
    r.files[#r.files + 1] = e.path
  end
  local kinds = outline.shows_word(o) ~= 'nothing' and group ~= 'other' and outline.kinds_said(o.shows)
  r.rest = #rest .. (more and ' more' or '') .. (#rest == 1 and ' file' or ' files') .. (kinds and ', no ' .. kinds .. ' changed' or '')
  r.open = o.open[r.key] == true
  out[#out + 1] = r
  if r.open then
    local every = setmetatable({ shows = { f = true, t = true, v = true } }, { __index = o })
    files_of(out, m, C, every, rest, rest_of(group), 1, true)
  end
end

--- The list as the tree's rows; nil with how far it is while it is made.
---@param m table
---@param o seam.Outline
---@param done? fun()
---@return seam.ORow[]|nil, integer|nil, integer|nil
function M.rows(m, o, done)
  local C = changes.get()
  if not C then
    return {}
  end
  local list, at, n = M.list(m, C, done)
  if not list then
    return nil, at, n
  end
  local out = {}
  local narrow = narrowed(o)
  for _, g in ipairs(M.GROUPS) do
    local part, rest = {}, {}
    for _, e in ipairs(list) do
      if e.group == g.key then
        table.insert(narrow and #M.decls(C, o, e.path) == 0 and rest or part, e)
      end
    end
    local first = #out + 1
    files_of(out, m, C, o, part, g.key, 0)
    if #rest > 0 then
      rest_row(out, m, C, o, rest, g.key, #part > 0)
    end
    if out[first] then
      out[first].group = g.key ~= 'code' and g.key or nil
      out[first].in_group = #part + #rest
    end
  end
  return out
end

--- Every folder and file of the list, by the key it is opened by: a folder open until closed,
--- a file closed until opened. `opening`, without the rows of files left out for their kinds.
---@param m table
---@param o seam.Outline
---@param opening boolean
---@return string[]
function M.keys(m, o, opening)
  local out = {}
  for _, x in ipairs(M.rows(m, { order = 'read', flat = o.flat, shows = o.shows, open = {} }) or {}) do
    if x.can_open and not (opening and x.rest) then
      out[#out + 1] = x.key
    end
  end
  return out
end

--- The cursor on the file `path`, the folders over it open, and the row of those that the kinds on
--- leave out when it is one; false when the list has it not.
---@param o seam.Outline
---@param path string
---@return boolean
function M.reveal(o, path)
  local C = changes.get()
  for _, e in ipairs(C and C.reading and C.reading.out or {}) do
    if e.path == path then
      local group = e.group
      if narrowed(o) and #M.decls(C, o, path) == 0 then
        group = rest_of(group)
        o.open[dir_key(group, '')] = true
      end
      for dir in vim.fs.parents(path) do
        o.open[dir_key(group, dir)] = nil
      end
      o.cursor = 'f:' .. path
      return true
    end
  end
  return false
end

---------------------------------------------------------------- ticks

local kept = {} ---@type table<string, table<string, integer>> by repo, what was read and when

local function store(root)
  return vim.fn.stdpath 'state' .. '/seam/read/' .. root:gsub('^/', ''):gsub('/', '%%') .. '.json'
end

local function load(root)
  local ok, t = pcall(function()
    return vim.json.decode(table.concat(vim.fn.readfile(store(root)), '\n'))
  end)
  return ok and type(t) == 'table' and t or {}
end

local function ticks(root)
  kept[root] = kept[root] or load(root)
  return kept[root]
end

-- ticks older than this are dropped as the next is made
local KEEP = 90 * 24 * 3600

-- what a file was and is: git's blob at the range's start, and its text at the end, git's name for
-- that too when the end is a commit
local function mark(C, path)
  C.read_marks = C.read_marks or {}
  local k = C.read_marks[path]
  if not k then
    local now = 'gone'
    if C.range.to then
      now = C.ends[path] or 'gone'
    elseif (C.files[path] or (C.others[path] or {}).state) ~= 'gone' then
      local s = vim.uv.fs_stat(C.root .. '/' .. path)
      -- a submodule is a folder: opened as a file is, and then not read
      local f = s and s.type == 'file' and s.size < 2e6 and io.open(C.root .. '/' .. path, 'rb')
      if f then
        now = vim.fn.sha256(f:read '*a')
        f:close()
      else
        now = s and (s.size .. ':' .. s.mtime.sec) or 'gone'
      end
    end
    k = path .. '\n' .. (C.blobs[path] or 'new') .. ':' .. now
    C.read_marks[path] = k
  end
  return k
end

--- Has the file been ticked off, as it was and as it is?
---@param path string
---@return boolean
function M.is_read(path)
  local C = changes.get()
  if not (C and (C.files[path] or C.others[path])) then
    return false
  end
  local t = ticks(C.root)
  return next(t) ~= nil and t[mark(C, path)] ~= nil
end

--- Tick the file off, or with `on` false take the tick away; what another
--- Neovim ticked meanwhile is kept.
---@param path string
---@param on boolean
function M.tick(path, on)
  local C = changes.get()
  if not C then
    return
  end
  -- its text now, not as it was when the list was made
  C.read_marks = C.read_marks or {}
  C.read_marks[path] = nil
  local t, now = load(C.root), os.time()
  for k, at in pairs(t) do
    if now - at > KEEP then
      t[k] = nil
    end
  end
  t[mark(C, path)] = on and now or nil
  kept[C.root] = t
  local file = store(C.root)
  vim.fn.mkdir(vim.fs.dirname(file), 'p')
  local part = file .. '.' .. vim.uv.os_getpid()
  vim.fn.writefile({ next(t) and vim.json.encode(t) or '{}' }, part)
  vim.uv.fs_rename(part, file)
end

--- How many files of the list are read, of how many.
---@return integer read, integer all
function M.progress()
  local C = changes.get()
  local L = C and C.reading
  local n = 0
  for _, e in ipairs(L and L.whole and L.out or {}) do
    n = n + (M.is_read(e.path) and 1 or 0)
  end
  return n, L and #L.paths or 0
end

--- The path of the changed file row `x` stands for or is in.
---@param x seam.ORow|nil
---@return string|nil
function M.path_of(x)
  local C = changes.get()
  local p = x and x.kind ~= 'dir' and x.key:match '^f:([^\n]*)'
  return p and C and (C.files[p] or C.others[p]) and p or nil
end

--- Is every file of the folder row `x` read?
---@param x seam.ORow
---@return boolean
function M.all_read(x)
  for _, p in ipairs(x.files) do
    if not M.is_read(p) then
      return false
    end
  end
  return true
end

--- Is the reading list on the tree?
---@return boolean
function M.on()
  return st.outline ~= nil and st.outline.order == 'read'
end

return M
