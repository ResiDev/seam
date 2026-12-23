-- The pane on the right of every screen: its head with the tabs over the
-- view shown, for what the screen says it is about; the keys in it, and
-- those that reach it from the left: the other tab, a view aside, the next
-- display, the diff, scrolling it, ]c [c from change to change, + and -,
-- and the foot following the cursor.
local api = vim.api
local active = require 'seam.review.active'
local arrange = require 'seam.arrange'
local draw = require 'seam.draw'
local rdraw = require 'seam.review.draw'
local folds = require 'seam.review.folds'
local held = require 'seam.views.held'
local index = require 'seam.index'
local inline = require 'seam.review.inline'
local odraw = require 'seam.draw.outline'
local opening = require 'seam.opening'
local st = require 'seam.state'
local tail = require 'seam.tail'
local views = require 'seam.views'
local M = {}

local function screen()
  if st.screen == 'review' then
    return require 'seam.review.side'
  end
  return st.screen == 'code' and require 'seam.screen_code' or require 'seam.screen_tree'
end

--- The windows of the screen shown: its head, its pane's head and its pane. On a review, the
--- pane beside a thread while it is there (seam.review.side).
---@return table|nil
function M.wins()
  local w
  if st.screen == 'review' then
    w = st.rwin and st.rwin.info
  else
    w = st.screen == 'code' and st.cwin or st.owin
  end
  if w and w.pane and api.nvim_win_is_valid(w.pane) and api.nvim_win_is_valid(w.phead) then
    return w
  end
end

--- Is the cursor in the pane, its head or its view?
---@return boolean
function M.inside()
  local w, cur = M.wins(), api.nvim_get_current_win()
  return w ~= nil and (cur == w.pane or cur == w.phead)
end

--- What the pane shows: what the screen shown is about.
---@return seam.ORow|nil
function M.subject()
  return screen().subject()
end

-- what the view is drawn with: the types opened in place for the row, kept
-- by its key as long as seam is open, and the pane's width
local function ctx(x, w)
  st.opens = st.opens or {}
  local k = x and x.key or ''
  st.opens[k] = st.opens[k] or {}
  st.pctx = {
    open = st.opens[k],
    width = api.nvim_win_get_width(w.pane),
    height = api.nvim_win_get_height(w.pane),
    head = x and x.kind == 'type' and x.name or nil,
  }
  return st.pctx
end

--- The pane for `x`: its head and tabs, and the view shown; `keep` where
--- the pane was scrolled.
---@param x seam.ORow|nil
---@param keep? boolean
function M.show(x, keep)
  M.cancel()
  tail.stop()
  local w = M.wins()
  if not w then
    return
  end
  if M.quiet(x) then
    held.hide(w.pane)
    draw.put(st.obuf.phead, {})
    draw.put(st.obuf.pane, {})
    require('seam.foot').update()
    return
  end
  local m = index.model()
  odraw.pane_head(st.obuf.phead, m, st.outline, x, st.view)
  local v = views.shown(x, st.view)
  if v and v.holds then
    held.show(w.pane)
  else
    held.hide(w.pane)
    odraw.pane(st.obuf.pane, w.pane, m, x, st.view, ctx(x, w), keep)
    if st.screen == 'review' and not keep then
      require('seam.review.side').placed(w.pane)
    end
  end
  require('seam.foot').update()
end

--- Is the pane left empty: hidden on the code screen (`gp`), where the code has the screen;
--- beside a thread, with no code to be on.
---@param x seam.ORow|nil
---@return boolean
function M.quiet(x)
  if st.screen == 'review' then
    return x == nil
  end
  return st.screen == 'code' and st.pane_off == true
end

-- The pane following the cursor, drawn once it rests: moving over rows draws
-- nothing until the cursor stops, so a row slow to draw (a big file's diff,
-- a file seen for the first time) never holds the cursor up. 0 draws at once,
-- for the checks.
M.DELAY = 50
local timer, pending

--- The pane for `x` once the cursor has rested `M.DELAY` ms, the screen
--- painted after.
---@param x seam.ORow|nil
---@param keep? boolean its scroll stays
function M.follow(x, keep)
  pending = { x = x, keep = keep }
  if M.DELAY <= 0 then
    return M.flush()
  end
  timer = timer or vim.uv.new_timer()
  timer:stop()
  timer:start(M.DELAY, 0, vim.schedule_wrap(M.flush))
end

--- A pane waiting on the cursor drawn now, before a key acts on it.
function M.flush()
  local p = pending
  if not p then
    return
  end
  pending = nil
  if timer then
    timer:stop()
  end
  M.show(p.x, p.keep)
  require('seam.screen').paint()
  vim.cmd 'redrawstatus'
end

--- Nothing waiting: the pane is being drawn now.
function M.cancel()
  pending = nil
  if timer then
    timer:stop()
  end
end

--- The pane drawn again for what it shows, where it was scrolled.
function M.redraw()
  M.show(M.subject(), true)
  require('seam.screen').paint()
  vim.cmd 'redrawstatus'
end

local function shown_again(x)
  M.show(x)
  require('seam.screen').paint()
  vim.cmd 'redrawstatus'
end

--- `<Tab>`: the pane's next tab, or from a view aside back to the tab;
--- with `display`, `o` and `<S-Tab>`: its next display.
---@param d integer
---@param display? boolean
---@return fun()
function M.step(d, display)
  return function()
    local x = M.subject()
    local ok
    if display then
      ok = views.step_display(x, st.view, d)
    else
      ok = views.step(x, st.view, d)
    end
    if ok then
      shown_again(x)
    end
  end
end

-- The line of code the pane is read at, to be found again when `D` draws it another way: the
-- first change in the window, else its first line, and how far down the window that is. Nil at
-- the top of code with no diff on it: the diff then opens on its first change.
---@return { path: string|nil, line: integer, down: integer, top: boolean }|nil `path` where the rows say it, `top` with the first row in the window
local function reading_at()
  local w = M.wins()
  if not w or held.shown(w.pane) then
    return nil
  end
  local top, bottom = vim.fn.line('w0', w.pane), vim.fn.line('w$', w.pane)
  if top == 1 and not st.diff then
    return nil
  end
  local first
  for i = top, bottom do
    local m = draw.meta(st.obuf.pane, i)
    if m.lnum or m.removed then
      local here = { path = m.at and m.at.path, line = m.lnum or m.at.line, down = i - top, top = top == 1 }
      if m.change then
        return here
      end
      first = first or here
    end
  end
  return first
end

-- The pane on that line again, or on the nearest after it that is drawn, as far down the window.
-- From the top it stays at the top while the line is in the window: old lines drawn above the line
-- would else push the first rows out, and a file's name is one of them.
local function read_at(at)
  local w = M.wins()
  if not at or not w or held.shown(w.pane) then
    return
  end
  for i = 1, api.nvim_buf_line_count(st.obuf.pane) do
    local m = draw.meta(st.obuf.pane, i)
    local other = m.at and at.path and m.at.path ~= at.path
    if m.lnum and not other and m.lnum >= at.line then
      api.nvim_win_call(w.pane, function()
        local stays = at.top and i <= api.nvim_win_get_height(w.pane)
        local first = stays and 1 or math.max(1, i - at.down)
        vim.fn.winrestview { lnum = i, col = 0, topline = first, topfill = require('seam.code').fill(0, first) }
      end)
      return
    end
  end
end

-- the diff changed by `change`, both sides drawn again on the line they were read at
local function rediff(change)
  local at = reading_at()
  change()
  local why = st.diff and M.diff_empty()
  if why then
    vim.notify('seam: diff on, ' .. why, vim.log.levels.INFO)
  end
  if st.screen == 'code' then
    require('seam.screen_code').redraw(true)
  else
    M.show(M.subject())
    read_at(at)
    require('seam.screen').paint()
    vim.cmd 'redrawstatus'
  end
end

--- `D`: only what changed, the whole code with it lit, or the diff off, for the session.
function M.toggle_diff()
  rediff(require('seam.views.changed').toggle)
end

-- the views that draw the diff, with the old lines or without
local DIFFED = { Code = true, Outline = true, Types = true }

--- Is `o` the old lines here: the diff on, and what the cursor's side shows drawn with it?
---@return boolean
function M.can_old()
  if not require('seam.views.changed').on() or M.diff_empty() then
    return false
  elseif st.screen == 'code' and not M.inside() then
    return true
  end
  local v = views.shown(M.subject(), st.view)
  return v ~= nil and DIFFED[v.name] == true
end

--- `o`: the same view another way. With the diff on, the old lines with the new ones, or without;
--- else the view's next display.
function M.another()
  if not M.can_old() then
    return M.step(1, true)()
  end
  local changed = require 'seam.views.changed'
  rediff(function()
    changed.show_removed(not changed.removed())
  end)
end

--- `<S-Tab>`: the view's next display, and what `o` does where it has one alone.
function M.display()
  local x = M.subject()
  local v = views.shown(x, st.view)
  if v and #views.displays(v, x) > 1 then
    return M.step(1, true)()
  end
  M.another()
end

--- Whether the pane holds more than it shows, for `<M-j>` `<M-k>`'s hint.
---@return boolean
function M.can_scroll()
  local w = M.wins()
  if not w or not api.nvim_win_is_valid(w.pane) then
    return false
  end
  local h = api.nvim_win_get_height(w.pane)
  return api.nvim_win_text_height(w.pane, { max_height = h + 1 }).all > h
end

--- Does `D` act: has the range changes, or is the diff on to turn off?
---@return boolean
function M.can_diff()
  return st.diff == true or require('seam.changes').any()
end

--- The diff's keys where they act: `D`, with what it does next, and `o` for the old lines.
---@return string[][]
function M.diff_hints()
  local out = {}
  if M.can_diff() then
    out[1] = { 'D', (select(2, require('seam.views.changed').says())) }
  end
  if M.can_old() then
    out[#out + 1] = { 'o', st.removed and 'new lines alone' or 'old lines too' }
  end
  return out
end

--- The keys for the pane's views where they act on `x`: `<Tab>`, and `o` with more than one display.
---@param x seam.ORow|nil
---@return (string|string[])[]
function M.view_hints(x)
  local out = {}
  if views.can_step(x, st.view) then
    out[#out + 1] = '<Tab>'
  end
  local v = views.shown(x, st.view)
  if not M.can_old() and v and #views.displays(v, x) > 1 then
    out[#out + 1] = 'o'
  end
  return out
end

--- With the diff on and nothing to draw, why: git said no, or the range
--- holds no change. nil while there are changes or they are being asked.
---@return string|nil
function M.diff_empty()
  local ch = require 'seam.changes'
  local C = ch.get()
  if not C or C.pending then
    return nil
  end
  if C.err then
    return ch.refused()
  end
  if #C.list == 0 then
    local r = ch.range()
    return 'nothing changed from ' .. ch.name(r) .. ' to the working tree, F picks the range'
  end
end

--- The status line's left begun: `diff on` while it is, and why it draws
--- nothing when it does not.
---@param left string
---@return string
function M.said(left)
  if not st.diff then
    return left
  end
  local why = M.diff_empty()
  return require('seam.views.changed').says() .. (why and (' · ' .. why) or '') .. '   ' .. left
end

--- Scroll the pane from the left, as the key scrolls a window.
---@param k string
---@return fun()
function M.scroll(k)
  return function()
    M.flush()
    local w = M.wins()
    if not w then
      return
    end
    local keys = (vim.v.count > 0 and vim.v.count or '') .. vim.keycode(k)
    api.nvim_win_call(w.pane, function()
      vim.cmd('normal! ' .. keys)
    end)
    require('seam.screen').paint()
  end
end

--- The pane's stops: with `what` 'change', the changes the diff shows,
--- for ]c [c.
---@param what? 'place'|'change'
---@return integer[]
function M.stops(what)
  local out = {}
  local w = M.wins()
  if not w or held.shown(w.pane) then
    return out
  end
  for i = 1, api.nvim_buf_line_count(st.obuf.pane) do
    if draw.meta(st.obuf.pane, i)[what or 'place'] then
      out[#out + 1] = i
    end
  end
  return out
end

--- `n` `N`: the cursor to the next place in the pane, or the one before,
--- round the ends; from the left, into the pane. With `what` 'change',
--- `]c` `[c` in the pane: the next change in its diff.
---@param d integer
---@param what? 'place'|'change'
function M.next_place(d, what)
  M.flush()
  local list = M.stops(what)
  if #list == 0 then
    return
  end
  local w = M.wins().pane
  local cur = api.nvim_win_get_cursor(w)[1]
  -- from the left, the place the pane's cursor is on counts as the next
  if not M.inside() and d > 0 then
    cur = cur - 1
  end
  -- the next one may be past what is drawn: round to the first only after the last there is
  while d > 0 and (list[#list - vim.v.count1 + 1] or 0) <= cur and tail.more(st.obuf.pane) do
    list = M.stops(what)
  end
  if d < 0 and list[1] >= cur and tail.left(st.obuf.pane) then
    return vim.notify('seam: the first one here', vim.log.levels.INFO)
  end
  local i
  if d > 0 then
    i = #list + 1
    for k, l in ipairs(list) do
      if l > cur then
        i = k
        break
      end
    end
    i = i + vim.v.count1 - 1
  else
    i = 0
    for k = #list, 1, -1 do
      if list[k] < cur then
        i = k
        break
      end
    end
    i = i - vim.v.count1 + 1
  end
  api.nvim_set_current_win(w)
  api.nvim_win_set_cursor(w, { list[(i - 1) % #list + 1], 0 })
  draw.cursor_line(w)
  require('seam.screen').paint()
  vim.cmd 'redrawstatus'
end

--- The keys that act with the cursor in the pane, its three groups.
---@param back string the window `<Esc>` goes back to, its word
---@return table row, table pane, table seam
function M.hints(back)
  local w = M.wins()
  local cur_meta = (w and api.nvim_win_is_valid(w.pane)) and draw.meta(st.obuf.pane, api.nvim_win_get_cursor(w.pane)[1]) or {}
  if cur_meta.kind == 'thread' and cur_meta.thread_id then
    return { { 'J / <CR>', 'open thread' }, { 'r', 'reply' }, { 'e/d', 'edit/del' }, { 'a', 'accept' }, { 't', 'label' }, { '<Tab>/za', 'fold' } }, {
      { ']t [t', 'thread' },
      { 'gr', 'review' },
    }, { { '<Esc>', back }, 'q' }
  end
  local x = M.subject()
  local row = require('seam.map.keys').hints()
  vim.list_extend(row, require('seam.views.testkeys').hints())
  if cur_meta.envelope then
    table.insert(row, 1, { 'za', 'thread' })
  end
  if cur_meta.stop then
    row[#row + 1] = { 'J', 'this use' }
  elseif cur_meta.go then
    row[#row + 1] = { 'J', 'code' }
  end
  if cur_meta.kind == 'code' then
    row[#row + 1] = { 'c', 'thread' }
  end
  local lv = require('seam.foot').next_level()
  if lv then
    row[#row + 1] = { '=', lv }
  end
  local o, c = opening.keys()
  if o then
    row[#row + 1] = opening.is_more(o) and { '+', 'more' } or '+'
  end
  if c then
    row[#row + 1] = opening.is_more(c) and { '-', 'fewer' } or '-'
  end
  if #M.stops 'change' > 0 then
    row[#row + 1] = ']c [c'
  end
  if w and api.nvim_win_is_valid(w.pane) and #require('seam.review.said').stops(api.nvim_win_get_buf(w.pane)) > 0 then
    row[#row + 1] = { ']n [n', 'note' }
  end
  local pane = vim.list_extend(M.view_hints(x), M.diff_hints())
  local seam = { { '<Esc>', back } }
  if st.screen == 'code' then
    seam[#seam + 1] = 'K'
  end
  seam[#seam + 1] = 'F'
  seam[#seam + 1] = 'q'
  return row, pane, seam
end

--- The pane's keys in `?`.
---@param back string
---@return seam.KeyGroup[]
function M.all_keys(back)
  local seam = { { '<Esc>', 'back to the ' .. back } }
  if st.screen == 'code' then
    seam[#seam + 1] = { 'K', 'back where you were, a count for more' }
  end
  vim.list_extend(seam, { { 'F', 'the filter: what seam shows, and the range of changes' }, { 'gf gd', 'that place in your own code' }, { 'q', 'close seam' } })
  local own = {
    { '+', 'open the type under the cursor, or a function as written; on ⋯ N more, the rest' },
    { '-', 'close the one the cursor is in; on a place it showed, hide the rest again' },
    { '=', 'the type at the foot as written, flat, or in full; the choice stays' },
    { ']c [c', 'the next and previous change, with the diff on' },
    { '<Tab>', st.screen == 'code' and 'Code or Types; from a view aside, back' or 'the next tab' },
    { 'D', 'the diff: only what changed, the whole file with that lit, or off; for the session' },
    { 'o <S-Tab>', 'the same view another way: with the diff on, the old lines too; the Map by folder, type or library' },
    { 'gu', 'walk the uses of what the pane is on, as from the left' },
  }
  if require('seam.walk').listed() then
    own[#own + 1] = { 'J <CR>', 'in Uses, the code on the use under the cursor' }
  end
  if active.doc() then
    own[#own + 1] = { ']n [n', 'the next / previous line the review says something of, its note beside it' }
    own[#own + 1] = { 'zn', "the review's marks by the line numbers hidden, or shown again" }
    own[#own + 1] = { 'za', 'a thread, its envelope by the line, open under its code or folded' }
    own[#own + 1] = { 'zR zM', 'every thread open, or folded' }
  end
  return {
    { 'The pane', own },
    {
      'The Map',
      {
        { 'l', 'open a closed group, ▸; on a name, show it in the tree' },
        { 'h', "on a group's head, close it; on a type l showed, back" },
        { 'za', 'close the group the cursor is in, or open it' },
        { '-', 'close them all' },
        { '+', 'open them, as many as fit; again, all of them' },
        { 's', 'the order: most first, or A to Z' },
        { 'J', 'the code screen on the name under the cursor' },
      },
    },
    {
      'The Tests tab',
      {
        { 'l', 'open the test under the cursor: its code, or its diff' },
        { 'h', 'close the one the cursor is in' },
        { 'za', 'either' },
        { '- +', 'close them all, open them all, on every row' },
        { 'J', 'the code screen on the test' },
      },
    },
    { 'Seam', seam },
  }
end

local function o(buf)
  return { buffer = buf, nowait = true, silent = true }
end

--- `D` and `o` in `buf`, the same on every screen. `o` is `<S-Tab>`
--- on a plain key, some terminals keeping `<S-Tab>` for themselves, and with the diff on the old lines.
---@param buf integer
function M.view_keys(buf)
  vim.keymap.set('n', 'D', M.toggle_diff, o(buf))
  vim.keymap.set('n', 'o', M.another, o(buf))
end

--- The keys of the pane's head and view, on both screens.
---@param buf integer
function M.keys(buf)
  local function pane_file()
    local x = M.subject()
    if not x then
      return nil
    end
    if x.path then
      return x.path
    end
    if x.id then
      local g = index.model().graph
      return g and g.nodes[x.id] and g.nodes[x.id].path or nil
    end
    return nil
  end
  vim.keymap.set('n', '<Tab>', function()
    local w = M.wins()
    if w and active.doc() and folds.toggle_at(w.pane, st.obuf.pane, pane_file()) then
      return
    end
    M.step(1)()
  end, o(buf))
  vim.keymap.set('n', '<S-Tab>', M.display, o(buf))
  M.view_keys(buf)
  vim.keymap.set('n', '=', function()
    require('seam.foot').step_level()
  end, o(buf))
  vim.keymap.set('n', ']c', function()
    M.next_place(1, 'change')
  end, o(buf))
  vim.keymap.set('n', '[c', function()
    M.next_place(-1, 'change')
  end, o(buf))
  vim.keymap.set('n', '<Esc>', function()
    screen().leave_pane()
  end, o(buf))
  vim.keymap.set('n', 'K', function()
    if st.screen == 'code' then
      require('seam.screen_code').back(vim.v.count1)
    end
  end, o(buf))
  -- the Map's keys, those of them the Tests tab has, and what each does on the other views: h and l move as
  -- they do, + and - open and close a type, the folds are the threads'; J
  -- on a thread row opens it full-screen
  local mk = require 'seam.map.keys'
  local function threads(f, ...)
    local args = { ... }
    return function()
      if active.doc() then
        f(unpack(args))
      end
    end
  end
  local elsewhere = {
    ['+'] = function()
      opening.plus(M.redraw)
    end,
    ['-'] = function()
      opening.minus(M.redraw)
    end,
    za = threads(function()
      local w = M.wins()
      if w then
        folds.toggle_at(w.pane, st.obuf.pane, pane_file())
      end
    end),
  }
  for _, k in ipairs(mk.OWN) do
    vim.keymap.set('n', k, function()
      if k == 'J' then
        local w = M.wins()
        local cur = w and api.nvim_win_get_cursor(w.pane)[1] or nil
        local m = cur and draw.meta(st.obuf.pane, cur) or {}
        if m.kind == 'thread' and m.thread_id then
          require('seam.review.nav').open_thread(m.thread_id, { return_to = st.screen == 'code' and 'code' or 'tree' })
          return
        elseif m.stop then
          return require('seam.walk').go(m.stop)
        elseif m.go then
          local sc = require 'seam.screen_code'
          return (st.screen == 'code' and sc.go or sc.open)(vim.deepcopy(m.go))
        end
      end
      if mk.key(k) or require('seam.views.testkeys').key(k) then
        return
      elseif elsewhere[k] then
        elsewhere[k]()
      elseif k == 'l' or k == 'h' then
        vim.cmd('normal! ' .. vim.v.count1 .. k)
      end
    end, o(buf))
  end

  -- Inline review threads inside Seam Tree's right Code pane
  vim.keymap.set('n', '<CR>', function()
    local w = M.wins()
    local cur = w and api.nvim_win_get_cursor(w.pane)[1] or nil
    local m = cur and draw.meta(st.obuf.pane, cur) or {}
    if m.kind == 'thread' and m.thread_id then
      require('seam.review.nav').open_thread(m.thread_id, { return_to = st.screen == 'code' and 'code' or 'tree' })
    elseif m.stop then
      require('seam.walk').go(m.stop)
    end
  end, o(buf))
  vim.keymap.set('n', 'gu', function()
    screen().uses()
  end, o(buf))
  -- the digits stay counts in the pane
  arrange.keys(buf, { tabs = false })
  -- no `gh` here: on the right it is the user's own window key, as `gl` is on the left
  vim.keymap.set('n', 'c', function()
    local w = M.wins()
    if not w then
      return
    end
    local pf = pane_file()
    active.ensure(function()
      local _, anchor, cur = inline.target_at(w.pane, st.obuf.pane, pf)
      if not (anchor and anchor.file) then
        vim.notify('seam: move cursor onto a code line to start a thread', vim.log.levels.INFO)
        return
      end
      inline.compose(w.pane, st.obuf.pane, { force_new = true, anchor = anchor, anchor_row = cur })
    end)
  end, o(buf))
  vim.keymap.set('x', 'c', function()
    local w = M.wins()
    if not w then
      return
    end
    local v1 = vim.fn.line 'v'
    local v2 = vim.fn.line '.'
    local r_start, r_end = math.min(v1, v2), math.max(v1, v2)
    api.nvim_feedkeys(api.nvim_replace_termcodes('<Esc>', true, false, true), 'nx', false)
    local pf = pane_file()
    active.ensure(function()
      local file, min_l, max_l, buf_from, buf_to
      for l = r_start, r_end do
        local m = draw.meta(st.obuf.pane, l)
        if m.kind == 'code' and m.lnum then
          local p = (m.at and m.at.path) or pf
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
      local fl = require('seam.code').file(file).lines
      inline.compose(w.pane, st.obuf.pane, {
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
  vim.keymap.set('n', 'r', function()
    local w = M.wins()
    if not (w and active.doc()) then
      return
    end
    local c, anchor, cur = inline.target_at(w.pane, st.obuf.pane, pane_file())
    if not c then
      inline.none 'no thread here to reply to (press c to start one)'
      return
    end
    inline.compose(w.pane, st.obuf.pane, { force_new = false, thread = c, anchor = anchor, anchor_row = cur })
  end, o(buf))
  vim.keymap.set('n', 'e', function()
    local w = M.wins()
    if w and active.doc() then
      inline.edit_at(w.pane, st.obuf.pane)
    end
  end, o(buf))
  vim.keymap.set('n', 'd', function()
    local w = M.wins()
    if w and active.doc() then
      inline.delete_at(w.pane, st.obuf.pane)
    end
  end, o(buf))
  vim.keymap.set('n', 'a', function()
    local w = M.wins()
    if not (w and active.doc()) then
      return
    end
    local c = inline.target_at(w.pane, st.obuf.pane, pane_file())
    if not c then
      return inline.none 'no thread on this line'
    end
    inline.resolve(c.id)
  end, o(buf))
  vim.keymap.set('n', 't', function()
    local w = M.wins()
    if not (w and active.doc()) then
      return
    end
    local c = inline.target_at(w.pane, st.obuf.pane, pane_file())
    if not c then
      return inline.none 'no thread on this line'
    end
    inline.pick_label(c.id)
  end, o(buf))
  vim.keymap.set('n', 'zn', require('seam.review.said').toggle, o(buf))
  vim.keymap.set('n', 'zM', threads(folds.all_threads, false), o(buf))
  vim.keymap.set('n', 'zR', threads(folds.all_threads, true), o(buf))
  for _, k in ipairs { { ']n', 1 }, { '[n', -1 } } do
    vim.keymap.set('n', k[1], function()
      require('seam.review.beside').step(k[2])
    end, o(buf))
  end
  for _, k in ipairs { { ']t', 1 }, { '[t', -1 } } do
    vim.keymap.set('n', k[1], function()
      local w = M.wins()
      if not w then
        return
      end
      local n = api.nvim_buf_line_count(st.obuf.pane)
      local cur = api.nvim_win_get_cursor(w.pane)[1]
      local cur_cid = rdraw.thread_on(draw.meta(st.obuf.pane, cur))
      local i = cur + k[2]
      while i >= 1 and i <= n do
        local m = draw.meta(st.obuf.pane, i)
        local id = rdraw.thread_on(m)
        if id and id ~= cur_cid then
          while m.kind == 'thread' and i > 1 and draw.meta(st.obuf.pane, i - 1).thread_id == m.thread_id do
            i = i - 1
          end
          api.nvim_win_set_cursor(w.pane, { i, 0 })
          vim.cmd 'normal! zz'
          return
        end
        i = i + k[2]
      end
    end, o(buf))
  end
  vim.keymap.set('n', 'F', function()
    require('seam.screen').open_filter()
  end, o(buf))
  -- the pane gone: beside a thread, and on the code screen; beside the tree it stays
  vim.keymap.set('n', 'gp', function()
    if st.screen == 'review' then
      require('seam.review.side').toggle()
    elseif st.screen == 'code' then
      require('seam.screen_code').toggle_pane()
    end
  end, o(buf))
  require('seam.hints').keys(buf, function()
    return screen().all_keys()
  end)
  vim.keymap.set('n', 'q', function()
    require('seam.screen').close()
  end, o(buf))
  require('seam.screen').goto_keys(buf)
end

--- The pane's buffers' autocommands: the line under the cursor lit, the
--- status line following.
---@param aug integer
function M.autocmds(aug)
  for _, b in ipairs { st.obuf.phead, st.obuf.pane } do
    api.nvim_create_autocmd('CursorMoved', {
      group = aug,
      buffer = b,
      callback = function()
        local w = M.wins()
        if w and api.nvim_get_current_win() == w.pane then
          draw.cursor_line(w.pane)
          require('seam.foot').update()
        end
        vim.cmd 'redrawstatus'
      end,
    })
    api.nvim_create_autocmd('WinEnter', {
      group = aug,
      buffer = b,
      nested = true,
      callback = function()
        -- hidden by `gp`: nothing to do in it, and 'winwidth' would make it wider, over the code
        if st.screen == 'code' and st.pane_off then
          return require('seam.screen_code').to_code()
        end
        M.flush()
        -- nothing to do in the head over a buffer held: <C-w>l goes on into it
        local w = M.wins()
        if b == st.obuf.phead and w and held.shown(w.pane) and vim.fn.win_getid(vim.fn.winnr '#') ~= w.pane then
          api.nvim_set_current_win(w.pane)
          return
        end
        require('seam.foot').update()
        vim.cmd 'redrawstatus'
      end,
    })
  end
  api.nvim_create_autocmd('WinLeave', {
    group = aug,
    buffer = st.obuf.pane,
    callback = function()
      draw.cursor_clear(st.obuf.pane)
      require('seam.foot').close()
    end,
  })
end

return M
