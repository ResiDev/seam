-- The tree's screen: the head over everything, the tree on the left, the
-- pane on the right with its head and tabs over the view shown; the keys in
-- each, the status line's hints, and `?`. The windows and helpers it shares
-- are seam.screen's.
local api = vim.api
local active = require 'seam.review.active'
local arrange = require 'seam.arrange'
local changes = require 'seam.changes'
local graph = require 'seam.graph'
local hints = require 'seam.hints'
local index = require 'seam.index'
local lit = require 'seam.review.lit'
local odraw = require 'seam.draw.outline'
local outline = require 'seam.outline'
local pane = require 'seam.pane'
local picker = require 'seam.picker'
local place = require 'seam.place'
local reading = require 'seam.reading'
local rindex = require 'seam.review.index'
local signs = require 'seam.signs'
local st = require 'seam.state'
local views = require 'seam.views'
local M = {}

-- seam.screen requires this module, so it is asked for when needed
local function S()
  return require 'seam.screen'
end

--- Are the tree's four windows there?
---@return boolean
function M.valid()
  local w = st.owin
  return w ~= nil and api.nvim_win_is_valid(w.head) and api.nvim_win_is_valid(w.tree) and api.nvim_win_is_valid(w.phead) and api.nvim_win_is_valid(w.pane)
end
local valid = M.valid

--- The row under the tree's cursor, and its index.
---@return seam.ORow|nil, integer|nil
function M.at()
  if not (valid() and st.orows) then
    return nil
  end
  local i = api.nvim_win_get_cursor(st.owin.tree)[1]
  return st.orows[i], i
end

--- What the pane shows: a type picked with `/` until the tree's cursor
--- moves, else the row under the tree's cursor.
---@return seam.ORow|nil
function M.subject()
  if st.ptype then
    return st.ptype.row
  end
  return (M.at())
end
local subject = M.subject

local function layout()
  if st.screen == 'tree' and valid() then
    return
  end
  local s = S()
  st.screen, st.owin = 'tree', nil
  local head = s.reset_tab()
  api.nvim_win_set_buf(head, st.obuf.head)
  local tree = s.split(st.obuf.tree, head, 'below', true)
  local phead = s.split(st.obuf.phead, tree, 'right')
  local pane = s.split(st.obuf.pane, phead, 'below')
  for _, w in ipairs { head, phead, pane } do
    s.winopts(w)
  end
  s.winopts(tree, true)
  s.wrap(pane)
  vim.wo[phead].winfixwidth = false
  vim.wo[pane].winfixwidth = false
  vim.wo[head].winfixheight = true
  vim.wo[phead].winfixheight = true
  -- a rule under the head, across
  for _, w in ipairs { head, tree, phead, pane } do
    vim.wo[w].fillchars = vim.wo[w].fillchars:gsub('horizdown:│', 'horizdown:─')
  end
  vim.wo[head].fillchars = vim.wo[head].fillchars:gsub('horiz: ', 'horiz:─')
  vim.wo[tree].winhighlight = vim.wo[tree].winhighlight .. ',WinBar:SeamLabel,WinBarNC:SeamLabel'
  api.nvim_win_set_width(tree, odraw.width(st.outline))
  api.nvim_win_set_height(head, 1)
  api.nvim_win_set_height(phead, 3)
  st.owin = { head = head, tree = tree, phead = phead, pane = pane }
  st.oshown = nil
  api.nvim_set_current_win(tree)
end

-- the cursor moved in the tree: the head and the pane follow the row
local function moved()
  if st.screen ~= 'tree' or st.drawing or not (valid() and st.orows) then
    return
  end
  local x = M.at()
  st.outline.cursor = x and x.key or st.outline.cursor
  st.outline.top = api.nvim_win_call(st.owin.tree, function()
    return vim.fn.line 'w0'
  end)
  if st.ptype and api.nvim_win_get_cursor(st.owin.tree)[1] ~= st.ptype.at then
    st.ptype = nil
  end
  -- a lit row hides 'cursorline': the cursor's line drawn over it, brighter on a lit row
  M.gns = M.gns or api.nvim_create_namespace 'seam.goalcursor'
  api.nvim_buf_clear_namespace(st.obuf.tree, M.gns, 0, -1)
  if lit.sel() and x then
    local gm = index.model()
    local on = lit.on(rindex.chunks(rindex.active(gm), gm, x)) and (x.kind ~= 'dir' or not x.open)
    local ln = api.nvim_win_get_cursor(st.owin.tree)[1] - 1
    pcall(api.nvim_buf_set_extmark, st.obuf.tree, M.gns, ln, 0, { line_hl_group = on and 'SeamGoalLitCur' or 'CursorLine', priority = 95 })
  end
  local key = st.ptype and st.ptype.row.key or x and x.key or ''
  if st.oshown ~= key then
    st.oshown = key
    odraw.head(st.obuf.head, index.model(), st.outline, subject())
    pane.follow(subject())
  end
  vim.cmd 'redrawstatus'
end

-- the cursor on the row with `key`, else the first
local function cursor_to(key)
  local i = outline.find(st.orows, key) or 1
  st.drawing = true
  api.nvim_win_set_cursor(st.owin.tree, { i, 0 })
  st.drawing = false
  moved()
end

--- The rows again, the cursor on the row it was on; `keep` the scroll too,
--- or with `at` that row as many lines down the window. With `still` only
--- the rows say more: the pane stays as it is while the row is the same.
---@param keep? boolean
---@param at? integer
---@param still? boolean
function M.redraw(keep, at, still)
  if not valid() then
    return
  end
  local m, o = index.model(), st.outline
  if o.since and require('seam.changes').get() then
    o.since = nil
    if o.order == 'read' then
      -- another range picked over the reading list: its own list, from the top
      o.cursor = nil
    elseif not o.only_changed then
      return M.only_changed()
    else
      o.open = {}
      M.fit()
    end
  end
  if o.order == 'read' then
    st.orows = reading.rows(m, o, function()
      if reading.on() then
        -- once the list is there it is its column filling, under a cursor that may be in the pane
        local there = #st.orows > 0
        M.redraw(there, nil, there)
      end
    end) or {}
    -- opened on no file of its own: the first not read
    if not o.cursor and #st.orows > 0 then
      local j = M.unread(#st.orows)
      o.cursor = st.orows[j or 1].key
    end
  else
    st.orows = signs.decorate(m, outline.rows(m, o), o.only_changed, o.shows)
  end
  -- only this goal: its rows and the folders over them
  local G, gsel = rindex.active(m), lit.sel()
  if G and gsel and gsel.only then
    local keep = {}
    for _, x in ipairs(st.orows) do
      if lit.within(rindex.chunks(G, m, x)) then
        keep[#keep + 1] = x
      end
    end
    st.orows = keep
  end
  local w = st.owin.tree
  st.drawing = true
  if api.nvim_win_get_width(w) ~= odraw.width(o) then
    api.nvim_win_set_width(w, odraw.width(o))
  end
  vim.wo[w].winbar = odraw.titles(o)
  odraw.rows(st.obuf.tree, m, o, st.orows)
  local i = outline.find(st.orows, o.cursor) or 1
  -- from the top while the row is in the first screen, else a third down
  local h = api.nvim_win_get_height(w)
  local top = keep and o.top or (i <= math.floor(h * 2 / 3) and 1 or i - math.floor(h / 3))
  if at then
    -- no further down than the last rows need
    top = math.max(1, math.min(i - at, #st.orows - h + 1))
  end
  api.nvim_win_call(w, function()
    vim.fn.winrestview { topline = top, lnum = i, col = 0 }
  end)
  st.drawing = false
  if not still then
    st.oshown = nil
  end
  moved()
  S().paint()
end

-- the reading list on `target`'s file when it holds it, else the tree again.
local function read_on(target)
  local o = st.outline
  if o.order ~= 'read' then
    return false
  end
  local path = target:match '^(.*):%d+:' or target
  for _, x in ipairs(st.orows or {}) do
    if x.path == path and x.depth == 0 then
      o.cursor = x.key
      return true
    end
  end
  M.leave_reading()
  return false
end

--- The tree's screen, as it was, or on `target` (a node id or a path)
--- shown where it lives.
---@param target? string
function M.show(target)
  st.outline = st.outline or outline.new()
  st.view = st.view or views.new()
  -- from a review's screen with a goal lit (`]g`): the goal lit is now the section left
  local b = st.review
  if lit.sel() and st.screen == 'review' and b and b.doc and lit.from_section(index.model(), b.sec_idx) then
    lit.open(index.model(), st.outline)
  end
  layout()
  local found = target and (read_on(target) or outline.reveal(index.model(), st.outline, target))
  M.redraw(not found)
end

--- Is the tree the arrangement in the left column (seam.arrange)?
---@return boolean
function M.shown()
  return st.screen == 'tree'
end

--- The row under the tree's cursor, as a place.
---@return seam.Place|nil
function M.place()
  return place.of(index.model(), (M.at()))
end

--- The tree as the arrangement shown, on the row of `p` where it lives: its function, else
--- its file. Its pane is drawn now.
---@param p seam.Place|nil
function M.show_place(p)
  if st.screen == 'tree' and not p then
    return
  end
  -- a goal is lit in the tree only when `]g` lit one: from a thread it is then the goal of
  -- the thread's section, and none when it has no section
  local b, clear = st.review, false
  if lit.sel() and b and b.doc and p and p.thread then
    clear = true
    for si, sec in ipairs(b.doc.sections) do
      if p.section and sec.id == p.section then
        b.sec_idx, clear = si, false
      end
    end
  end
  S().show(p and (p.id or p.path) or nil)
  if clear then
    lit.clear()
    M.redraw(true)
  end
  pane.flush()
end

--- Show `target`, a node id or a path, where it lives in the tree.
---@param target string
---@return boolean found
function M.reveal(target)
  if not (read_on(target) or outline.reveal(index.model(), st.outline, target)) then
    return false
  end
  M.redraw(false)
  return true
end

--- `gx`: the reading list (seam.reading), the diff on and Code in the
--- pane; again, the tree as it was.
function M.read()
  local o = st.outline
  if o.order == 'read' then
    M.leave_reading()
    return M.redraw(false)
  end
  local x = M.at()
  o.before = {
    order = o.order,
    open = o.open,
    open_tree = o.open_tree,
    opened = o.opened,
    only_changed = o.only_changed,
    cursor = o.cursor,
    diff = st.diff,
    at = st.view.at,
    aside = st.view.aside,
  }
  local path = reading.path_of(x)
  o.order, o.open, o.open_tree, o.opened, o.only_changed = 'read', {}, nil, nil, nil
  -- the file the cursor was on, else the first
  o.cursor = path and x.kind ~= 'dir' and ('f:' .. path) or nil
  st.diff, st.view.at, st.view.aside = true, 'Code', nil
  M.redraw(false)
end

--- The tree as it was before the reading list, not drawn yet.
function M.leave_reading()
  local o, b = st.outline, st.outline.before
  if o.order ~= 'read' then
    return
  end
  o.before = nil
  o.order = b and b.order or 'tree'
  if b then
    o.open, o.open_tree, o.opened, o.only_changed, o.cursor = b.open, b.open_tree, b.opened, b.only_changed, b.cursor
    st.diff, st.view.at, st.view.aside = b.diff, b.at, b.aside
  end
end

--- The next changed file's row after row `i` not read yet, round the ends.
---@param i integer
---@return integer|nil
function M.unread(i)
  local rows = st.orows or {}
  for k = 1, #rows do
    local j = (i - 1 + k) % #rows + 1
    local x = rows[j]
    if x.sign and (x.kind == 'file' or x.kind == 'other' or x.file) and not reading.is_read(x.path) then
      return j
    end
  end
end

local function to_unread(i)
  local j = M.unread(i)
  if j then
    if j < i then
      vim.notify('seam: round to the first not read', vim.log.levels.INFO)
    end
    cursor_to(st.orows[j].key)
  else
    vim.notify('seam: every changed file here is read', vim.log.levels.INFO)
  end
end

--- `x`: the row's changed file read, and on to the next that is not; on
--- one read, not read again.
function M.tick()
  local x, i = M.at()
  local path = reading.path_of(x)
  if not path then
    return vim.notify('seam: ' .. (x and x.kind == 'dir' and 'x ticks off a file, not a folder' or 'nothing changed here'), vim.log.levels.INFO)
  end
  local on = not reading.is_read(path)
  reading.tick(path, on)
  M.redraw(true)
  if on then
    to_unread(i)
  end
end

--- `n`: on through the diff: down the pane while it holds more, then the
--- next changed file not read.
function M.on()
  pane.flush()
  local w, _, i = pane.wins(), M.at()
  if not (w and i) then
    return
  end
  local function seen()
    return api.nvim_win_call(w.pane, function()
      return { vim.fn.line 'w0', vim.fn.line 'w$' }
    end)
  end
  local was = seen()
  if st.diff and was[2] < api.nvim_buf_line_count(api.nvim_win_get_buf(w.pane)) then
    pane.scroll '<C-d>'()
    -- one press always shows something new
    if not vim.deep_equal(seen(), was) then
      return
    end
  end
  to_unread(i)
end

local function press(k)
  return function()
    if k == 's' and reading.on() then
      M.leave_reading()
      return M.redraw(false)
    end
    local _, i = M.at()
    local a = outline.key(index.model(), st.outline, st.orows or {}, i or 1, k)
    if a == 'redraw' then
      M.redraw(k ~= 's')
    elseif a == 'move' then
      cursor_to(st.outline.cursor)
    end
  end
end

-- the layers folded and opened: the row under the cursor stays where it is in the window
local function fold(k)
  return function()
    local _, i = M.at()
    if not i then
      return
    end
    local at = i - api.nvim_win_call(st.owin.tree, function()
      return vim.fn.line 'w0'
    end)
    if outline.fold(index.model(), st.outline, st.orows, i, k) then
      M.redraw(false, at)
    elseif k == '+' and st.outline.order == 'tree' then
      vim.notify('seam: every folder and file is open, l opens what a function calls', vim.log.levels.INFO)
    elseif k == '-' then
      vim.notify('seam: everything is closed', vim.log.levels.INFO)
    end
  end
end

--- Show the repo type `name` in the pane, its Types view (or `view`), the
--- tree's cursor where it was; the next move of it shows its row again.
---@param name string
---@param view? string
---@return boolean found
function M.show_type(name, view)
  local m = index.model()
  local f = valid() and m.flows and m.flows[name]
  local e = f and f.decls[1]
  if not e then
    return false
  end
  st.ptype = {
    row = { kind = 'type', key = 'type:' .. name, name = name, path = e.path, line = e.line, end_line = e.end_line, decl_kind = e.kind },
    at = api.nvim_win_get_cursor(st.owin.tree)[1],
  }
  if view and require('seam.views').has(st.ptype.row, view) then
    st.view.aside = view
  else
    st.view.at, st.view.aside = view or 'Types', nil
  end
  moved()
  return true
end

--- Back from a type shown in the pane to the tree's row, drawn now:
--- false when none is shown.
---@return boolean
function M.back()
  if not st.ptype then
    return false
  end
  st.ptype = nil
  moved()
  pane.flush()
  return true
end

--- `gc`: only the rows that changed in the range, the folders and files
--- above them all open, whatever the tree had open; again, every row, the
--- tree opened as it was.
function M.only_changed()
  if reading.on() then
    M.leave_reading()
    -- from the list it is always the changed tree, not a toggle of what was there before
    if st.outline.only_changed then
      return M.redraw(false)
    end
  end
  local o, x = st.outline, M.at()
  o.only_changed = not o.only_changed or nil
  if o.only_changed then
    o.open_tree, o.open = o.open, {}
    o.opened = function(it)
      return signs.touched(index.model(), it) or nil
    end
    M.fit()
  else
    o.open, o.open_tree, o.opened = o.open_tree or o.open, nil, nil
    -- the row the cursor was on, where it lives in the tree
    local file = x and o.order == 'tree' and x.key:match '^f:([^\n]*)'
    local target = file or x and x.kind == 'dir' and outline.full(x.item)
    if target and outline.reveal(index.model(), o, target) and x.key ~= o.cursor then
      -- a call under a function, the function: what it had open is gc's
      o.open['f:' .. file] = true
      o.cursor = x.key:match '^[^\n]*\n[^\n]*'
    end
  end
  M.redraw(false)
end

--- With only what changed shown: as much of it open as the window holds.
function M.fit()
  local m, o = index.model(), st.outline
  outline.fit(m, o, function()
    return signs.decorate(m, outline.rows(m, o), true, o.shows)
  end, api.nvim_win_get_height(st.owin.tree) - 1)
end

--- `gC`: a commit, a branch or a tag picked, and only what changed since it shown.
function M.since()
  local o, was = st.outline, st.range
  require('seam.refs').pick(st.root, st.owin.tree, function(ref)
    -- once git has said: an answer not there yet has no rows
    o.since = true
    if was and was.from == ref and require('seam.changes').get() then
      return M.redraw(false)
    end
    S().set_range { from = ref }
  end, function()
    if valid() then
      api.nvim_set_current_win(st.owin.tree)
    end
  end, math.min(120, vim.o.columns - 6))
end

--- `]c` `[c`: the cursor on the next row that changed, or the one before.
---@param d integer
function M.next_change(d)
  local _, i = M.at()
  local j = i
  for _ = 1, vim.v.count1 do
    j = j and signs.next(st.orows or {}, j, d)
  end
  if j then
    st.outline.cursor = st.orows[j].key
    cursor_to(st.outline.cursor)
  end
end

--- `L` `H`: the next or previous file's row among those shown, round the ends; a count goes
--- that many.
---@param d integer
function M.next_file(d)
  local rows = st.orows or {}
  local _, i = M.at()
  local files = {}
  for k, r in ipairs(rows) do
    if r.kind == 'file' or (reading.on() and r.depth == 0) then
      files[#files + 1] = k
    end
  end
  if not i or #files == 0 then
    return
  end
  local j = i
  for _ = 1, vim.v.count1 do
    local pick
    for _, k in ipairs(files) do
      if d > 0 and k > j then
        pick = k
        break
      elseif d < 0 and k < j then
        pick = k
      end
    end
    j = pick or files[d > 0 and 1 or #files]
  end
  st.outline.cursor = rows[j].key
  cursor_to(st.outline.cursor)
end

--- `/`: a float over the tree of every function, file and type it holds,
--- the most used first; typing narrows it, fuzzily, and `<CR>` shows the
--- one picked where it lives, a type in the pane. `query` is typed already;
--- `on` puts it over another window, `pick` doing what it says with the
--- id picked (`type:Name`, `file:path`, a node's).
---@param query? string
---@param on? { over: integer, pick: fun(id: string) }
function M.search(query, on)
  if not (on or valid()) then
    return
  end
  local m = index.model()
  local g = m.graph
  local items, nodes = {}, {}
  local top, up = graph.visible(m, 'top'), graph.visible(m, 'up')
  for id, n in pairs(g and g.nodes or {}) do
    if n.kind ~= 'module' and not n.test and top(n.path) then
      local used = n.kind == 'value' and #outline.users(m, id, up) or outline.used_by(g, id, up)
      items[#items + 1] = { id = id, name = n.name, used_by = used }
      nodes[id] = n
    end
  end
  for path in pairs(outline.files(m)) do
    local id = 'file:' .. path
    local name = path:match '[^/]+$'
    items[#items + 1] = { id = id, name = name, used_by = 0 }
    nodes[id] = { kind = 'module', name = name, path = path, line = 1 }
  end
  for name, f in pairs(m.flows or {}) do
    local e = f.decls[1]
    if e and top(e.path) and not index.is_test(e.path) then
      local id = 'type:' .. name
      local tid = outline.type_id(m, e.path, name)
      items[#items + 1] = { id = id, name = name, used_by = tid and #outline.users(m, tid, up) or 0 }
      nodes[id] = { kind = 'type', name = name, path = e.path, line = e.line }
    end
  end
  picker.sort(items, nodes)
  picker.open {
    title = 'search',
    noun = 'names',
    keys = '<CR> show it   <C-n>/<C-p> next   <Esc> back',
    over = on and on.over or st.owin.tree,
    col = 1,
    width = picker.W,
    rows = api.nvim_win_get_height(on and on.over or st.owin.tree) + 1,
    items = items,
    query = type(query) == 'string' and query or nil,
    node = function(id)
      return nodes[id]
    end,
    column = 'used by',
    pick = function(p)
      if p and on then
        on.pick(p.id)
      elseif p and st.screen == 'tree' then
        local ty = p.id:match '^type:(.*)$'
        if ty then
          M.show_type(ty)
        else
          M.reveal(p.id:match '^file:(.*)$' or p.id)
        end
      end
    end,
    closed = function()
      local w = on and on.over or valid() and st.owin.tree
      if w and api.nvim_win_is_valid(w) then
        api.nvim_set_current_win(w)
      end
    end,
  }
end

-- the selection shown: its folders and files open, the cursor on its first row
local function goal_show()
  local m, o = index.model(), st.outline
  local G = rindex.active(m)
  lit.open(m, o)
  local rows = outline.rows(m, o)
  for i, x in ipairs(rows) do
    if x.kind ~= 'dir' and lit.on(rindex.chunks(G, m, x)) then
      local nx = rows[i + 1]
      -- a file's first function of the goal rather than the file
      if not (x.kind == 'file' and nx and nx.depth > x.depth and lit.on(rindex.chunks(G, m, nx))) then
        o.cursor = x.key
        break
      end
    end
  end
  M.redraw(false)
end

--- `]g` `[g`: the next goal, or the one before; `]G` `[G` (`sub`): the
--- next claim, on into the next goal.
function M.goal_step(d, sub)
  local G = rindex.active(index.model())
  if not (G and #G.goals > 0) then
    return
  end
  local cur = lit.sel()
  local ng = #G.goals
  if not cur then
    lit.select(1, sub and 1 or nil)
  elseif not sub then
    lit.select((cur.n - 1 + d) % ng + 1, nil)
  else
    local n, g = cur.n, cur.g and cur.g + d or (d > 0 and 1 or 0)
    if g < 1 then
      n = (n - 2) % ng + 1
      g = #G.goals[n].groups
    elseif g > #G.goals[n].groups then
      n = n % ng + 1
      g = 1
    end
    lit.select(n, g)
  end
  goal_show()
end

--- `<Esc>`: no goal selected, every row as it was.
function M.goal_clear()
  if lit.sel() then
    lit.clear()
    M.redraw(true)
  end
end

--- `go`: only the selected goal's rows, and back.
function M.goal_only()
  local cur = lit.sel()
  if not cur then
    M.goal_step(1)
    cur = lit.sel()
    if not cur then
      return
    end
  end
  cur.only = not cur.only or nil
  M.redraw(false)
end

--- `<CR>`: the review on this row's chunk, in its section.
function M.goal_review()
  local m = index.model()
  local es = rindex.chunks(rindex.active(m), m, (M.at()))
  local b = st.review
  if not (es and b) then
    return
  end
  local en = es[1]
  for _, e in ipairs(es) do
    if lit.on { e } then
      en = e
      break
    end
  end
  b.level = 'section'
  b.tab = 'changes'
  b.sec_idx = en.si
  b.want_key = en.key
  b.shown_key = nil
  require('seam.review.screen').show()
end

--- `gu`: walk the uses of the row's function, value or type on the code screen, `K` there
--- back to this row.
function M.uses()
  local x = st.ptype and st.ptype.row or M.at()
  local used
  if x and x.kind == 'fn' then
    used = { kind = 'fn', id = x.id }
  elseif x and x.kind == 'type' then
    used = { kind = 'type', name = x.name, path = x.path }
  end
  require('seam.walk').uses(used)
end

-- every key of the screen, grouped as KEYS.md is, for `?`
function M.all_keys()
  if pane.inside() then
    return pane.all_keys 'tree'
  end
  local seam = {
    { '1 2 3', 'with a review chosen: the tabs of the left column, Tree, Changes, Threads' },
    { 'gr', 'the reviews: choose the active one' },
    { 'gb', 'with a review chosen: back to it as you left it' },
    { 'F', 'the filter: what the tree shows' },
    { 'gf gd', 'that place in your own code' },
  }
  if #st.names > 1 then
    seam[#seam + 1] = { 'S', 'the next source' }
  end
  vim.list_extend(seam, { { 'R', 'read the index again' }, { 'q', 'close seam' } })
  return {
    {
      'This row',
      {
        { 'j k', 'move' },
        { 'l', 'open it: a folder, a file, the calls' },
        { 'h', 'close it, or up a level' },
        { 'L H', "the next or previous file's row, round the ends" },
        { 'J', 'the code screen on it: a function, a type or a file' },
        { 'gu', 'its uses, one after another on the code screen: a function, a value or a type' },
      },
    },
    {
      'Fold the tree',
      {
        { '- zm', 'close a layer everywhere: the files, then the folders, then the folders those are in' },
        { '+ = zr', 'open a layer everywhere: the folders, one level each press, then the files' },
        { 'zM zR', 'close every folder and file, or open them all' },
        { 'zC zO', 'the same for this row and all that is under it' },
      },
    },
    {
      'The pane',
      {
        { '<Tab>', 'the next tab: Code, Types, Map' },
        { 'gm', 'straight to the Map, and back' },
        { 'o <S-Tab>', 'the same view another way: the Map by folder, type or library' },
        { 'D', 'the diff on or off, here and on the code screen, for the session' },
        { 'zT', 'with a review chosen: its threads under the lines of code hidden, or shown again' },
        { 'T', 'the Map by folder: names only, or each signature' },
        { '<C-d> <C-u> <M-j> <M-k>', 'scroll it half a screen' },
        { '<C-e> <C-y>', 'scroll it a line' },
      },
    },
    {
      'The tree',
      {
        { 's', 'order: by folder, or every name most used, or built from most, first' },
        { '#', 'used by and built from on the tree, or off' },
        { 'C', 'with a review chosen: each row its Changes cover ends with the sections that do, §1·3, or off' },
        { 'f t v', 'what a file lists: its functions, types, values, each on or off' },
        { 'e', "a file's exports only, or all it declares" },
        { '/', 'search the names' },
        { 'gc', 'only what changed, and back' },
        { 'gC', 'what changed since a commit, a branch or a tag: pick it' },
        { 'gx', 'the diff as a list to read: most changed and used first, only comments last; and back' },
        { 'x', 'the changed file is read, on to the next that is not; again, not read' },
        { 'n', 'on through the diff: down the pane, then the next file not read' },
        { ']c [c', 'the next and previous change' },
      },
    },
    {
      'The review on the tree',
      {
        { ']g [g', 'the next and previous goal lit: its rows shown, the rest dim' },
        { ']G [G', 'the next and previous claim of the goals' },
        { 'go', "only the goal's rows, and back" },
        { '<Esc>', 'no goal lit' },
        { '<CR>', "the review on this row's chunk" },
      },
    },
    { 'Seam', seam },
  }
end

--- `<Esc>` in the pane: back to the tree.
function M.leave_pane()
  if valid() then
    api.nvim_set_current_win(st.owin.tree)
    vim.cmd 'redrawstatus'
  end
end

--- The status line on the tree: the row and its view, or the order, on the
--- left; the keys that act where the cursor is on the right.
---@return string
function M.status()
  local m = index.model()
  local x, i = M.at()
  local px = subject()
  local left = odraw.order_word(st.outline)
  if not left or st.ptype then
    left = odraw.name(m, px)
    local v, d = views.shown(px, st.view)
    if v then
      left = left
        .. '  '
        .. (v.label and v.label() or v.name:lower())
        .. (#views.displays(v, px) > 1 and ' · ' .. d or '')
        .. require('seam.map.keys').status(pane.inside())
    end
  end
  local shows = outline.shows_word(st.outline)
  if shows then
    left = shows .. '   ' .. left
  end
  if st.outline.only_changed then
    left = 'only what changed   ' .. left
  end
  local G, gsel = rindex.active(m), lit.sel()
  if G and gsel and gsel.only then
    left = 'only goal ' .. gsel.n .. '   ' .. left
  end
  left = pane.said(left)
  local rules = st.filter and #st.filter.rules or 0
  -- in a buffer held, its own keys: seam's are on the tree
  if pane.inside() and require('seam.views.held').shown(st.owin.pane) then
    return hints.status(left, { { { '<C-w>h', 'the tree' } } }, rules)
  elseif pane.inside() then
    return hints.status(left, { pane.hints 'tree' }, rules)
  end
  local row, pgroup = {}, pane.view_hints(px)
  -- the Map's types, from the tree too
  local ma = require('seam.map.keys').acts()
  if ma.T then
    pgroup[#pgroup + 1] = 'T'
  end
  if pane.can_scroll() then
    pgroup[#pgroup + 1] = '<M-j> <M-k>'
  end
  if pane.can_diff() then
    pgroup[#pgroup + 1] = 'D'
  end
  if x then
    if x.can_open and not x.open then
      row[#row + 1] = 'l'
    end
    if x.open or outline.parent(st.orows, i) then
      row[#row + 1] = 'h'
    end
    if x.kind == 'fn' or x.kind == 'type' or x.kind == 'file' or (x.kind == 'test' and x.line) then
      row[#row + 1] = 'J'
    end
    if st.outline.order == 'tree' then
      row[#row + 1] = { '- +', 'fold' }
    end
  end
  local seam = { 's', '/', 'F', 'q' }
  -- the change keys take the room of the ones every tree has, still in ?
  if changes.any() then
    row = vim.list_extend(
      reading.on() and { 'x', 'n', { 'gx', 'the tree' } } or gsel and { ']c [c', 'gc' } or { ']c [c', 'H L', 'gx', 'gc' },
      vim.tbl_filter(function(k)
        return k ~= 'h'
      end, row)
    )
    seam = { 'F', 'q' }
  end
  if active.doc() then
    table.insert(seam, #seam, { '2 3', 'tabs' })
  end
  table.insert(seam, #seam, { 'gr', 'reviews' })
  if G and #G.goals > 0 then
    local gk = { { ']g [g', 'goal' } }
    if gsel then
      gk[#gk + 1] = { ']G [G', 'claim' }
      gk[#gk + 1] = { 'go', gsel.only and 'all rows' or 'only goal' }
      gk[#gk + 1] = { '<Esc>', 'no goal' }
    end
    if rindex.chunks(G, m, x) then
      gk[#gk + 1] = { '<CR>', 'review' }
    end
    return hints.status(left, { gk, row, pgroup, seam }, rules)
  end
  return hints.status(left, { row, pgroup, seam }, rules)
end

local function o(buf)
  return { buffer = buf, nowait = true, silent = true }
end

local function tree_keys(buf)
  vim.keymap.set('n', '<Tab>', pane.step(1), o(buf))
  vim.keymap.set('n', '<S-Tab>', pane.step(1, true), o(buf))
  pane.view_keys(buf)
  hints.keys(buf, M.all_keys)
  vim.keymap.set('n', 'q', function()
    S().close()
  end, o(buf))
  S().goto_keys(buf)
  for _, k in ipairs { 'l', 'h', 's', '#', 'f', 't', 'v', 'e' } do
    vim.keymap.set('n', k, press(k), o(buf))
  end
  for _, k in ipairs { { '-', '-' }, { '+', '+' }, { '=', '+' }, { 'zm', '-' }, { 'zr', '+' }, { 'zM', 'zM' }, { 'zR', 'zR' }, { 'zC', 'zC' }, { 'zO', 'zO' } } do
    vim.keymap.set('n', k[1], fold(k[2]), o(buf))
  end
  for _, k in ipairs { '<C-d>', '<C-u>', '<C-e>', '<C-y>' } do
    vim.keymap.set('n', k, pane.scroll(k), o(buf))
  end
  vim.keymap.set('n', '<M-j>', pane.scroll '<C-d>', o(buf))
  vim.keymap.set('n', '<M-k>', pane.scroll '<C-u>', o(buf))
  vim.keymap.set('n', '/', function()
    M.search()
  end, o(buf))
  vim.keymap.set('n', 'F', function()
    S().open_filter()
  end, o(buf))
  vim.keymap.set('n', 'C', function()
    if not active.doc() then
      vim.notify('seam: no review chosen, gr picks one', vim.log.levels.INFO)
      return
    end
    st.outline.covered = not st.outline.covered or nil
    M.redraw(true)
  end, o(buf))
  vim.keymap.set('n', 'L', function()
    M.next_file(1)
  end, o(buf))
  vim.keymap.set('n', 'H', function()
    M.next_file(-1)
  end, o(buf))
  vim.keymap.set('n', 'S', function()
    S().switch()
  end, o(buf))
  vim.keymap.set('n', 'R', function()
    index.load()
    M.redraw(true)
    S().ask_changes()
  end, o(buf))
  arrange.keys(buf)
  vim.keymap.set('n', 'gc', M.only_changed, o(buf))
  vim.keymap.set('n', 'gC', M.since, o(buf))
  vim.keymap.set('n', 'gx', M.read, o(buf))
  vim.keymap.set('n', 'x', M.tick, o(buf))
  vim.keymap.set('n', 'n', M.on, o(buf))
  vim.keymap.set('n', 'zT', function()
    require('seam.review.folds').toggle_threads()
  end, o(buf))
  vim.keymap.set('n', 'gb', function()
    require('seam.review.screen').resume()
  end, o(buf))
  vim.keymap.set('n', 'T', function()
    require('seam.map.keys').key 'T'
  end, o(buf))
  vim.keymap.set('n', ']g', function()
    M.goal_step(1)
  end, o(buf))
  vim.keymap.set('n', '[g', function()
    M.goal_step(-1)
  end, o(buf))
  vim.keymap.set('n', ']G', function()
    M.goal_step(1, true)
  end, o(buf))
  vim.keymap.set('n', '[G', function()
    M.goal_step(-1, true)
  end, o(buf))
  vim.keymap.set('n', 'go', M.goal_only, o(buf))
  vim.keymap.set('n', '<Esc>', M.goal_clear, o(buf))
  vim.keymap.set('n', '<CR>', M.goal_review, o(buf))
  vim.keymap.set('n', ']c', function()
    M.next_change(1)
  end, o(buf))
  vim.keymap.set('n', '[c', function()
    M.next_change(-1)
  end, o(buf))
  vim.keymap.set('n', 'J', function()
    local x = st.ptype and st.ptype.row or M.at()
    if x and x.kind == 'fn' then
      require('seam.screen_code').open { kind = 'fn', id = x.id }
    elseif x and x.kind == 'type' then
      local sc = require 'seam.screen_code'
      sc.open(sc.type_at { name = x.name, path = x.path, line = x.line, end_line = x.end_line, kind = x.decl_kind })
    elseif x and x.kind == 'test' and x.line then
      require('seam.screen_code').open { kind = 'file', path = x.path, line = x.line }
    elseif x and x.kind == 'file' then
      require('seam.screen_code').open { kind = 'file', path = x.path }
    elseif x and x.kind == 'other' then
      vim.notify('seam: not TypeScript, nothing for J to show: gf opens it', vim.log.levels.INFO)
    end
  end, o(buf))
  vim.keymap.set('n', 'gu', M.uses, o(buf))
  -- nothing above the tree, and no hover from another plugin's K
  vim.keymap.set('n', 'K', '<Nop>', o(buf))
end

--- The tree's buffers, made once, with their keys.
function M.init()
  local s = S()
  st.obuf = {
    head = require('seam.draw').scratch 'seams',
    tree = require('seam.draw').scratch 'tree',
    phead = require('seam.draw').scratch 'pane-head',
    pane = require('seam.draw').scratch 'pane',
  }
  tree_keys(st.obuf.tree)
  pane.keys(st.obuf.phead)
  pane.keys(st.obuf.pane)
  vim.keymap.set('n', 'q', function()
    s.close()
  end, o(st.obuf.head))
  s.goto_keys(st.obuf.head)
  api.nvim_create_autocmd('CursorMoved', { group = s.aug, buffer = st.obuf.tree, callback = moved })
  -- nothing to do in the head: the cursor goes back to the tree, or the code
  api.nvim_create_autocmd('WinEnter', {
    group = s.aug,
    buffer = st.obuf.head,
    callback = function()
      if st.screen == 'tree' and valid() then
        api.nvim_set_current_win(st.owin.tree)
      elseif st.screen == 'code' then
        require('seam.screen_code').to_code()
      end
    end,
  })
  pane.autocmds(s.aug)
  api.nvim_create_autocmd('WinEnter', {
    group = s.aug,
    buffer = st.obuf.tree,
    callback = function()
      vim.cmd 'redrawstatus'
    end,
  })
end

return M
