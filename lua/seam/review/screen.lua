-- The review's screen, over the active review: the head over everything, a list on the left
-- (seam.review.lists) and the pane on the right with its head (seam.review.panes); a thread or a
-- prose section read full-screen has the pane alone. Here the buffers and windows, what is drawn
-- in them for where the review is (st.review: its level, tab, section, thread), and the cursor
-- moved in them. What the keys do is seam.review.nav, the keys themselves seam.review.keys.
local api = vim.api
local active = require 'seam.review.active'
local compose = require 'seam.review.compose'
local draw = require 'seam.draw'
local lists = require 'seam.review.lists'
local panes = require 'seam.review.panes'
local picker = require 'seam.review.picker'
local rdoc = require 'seam.review.doc'
local st = require 'seam.state'
local M = {}

-- the thread's share of the screen with seam's pane beside it, the pane keeping the rest
M.SHARE = 0.6

local function S()
  return require 'seam.screen'
end

--- Are the review's windows there, for the layout it is in?
---@return boolean
function M.valid()
  local w = st.rwin
  if not w then
    return false
  end
  if not (api.nvim_win_is_valid(w.head) and api.nvim_win_is_valid(w.phead) and api.nvim_win_is_valid(w.pane)) then
    return false
  end
  if w.mode == 'side' then
    return w.info ~= nil and api.nvim_win_is_valid(w.info.phead) and api.nvim_win_is_valid(w.info.pane)
  elseif w.mode == 'full' then
    return true
  end
  return w.left ~= nil and api.nvim_win_is_valid(w.left)
end

-- the windows the review is in: the list beside the pane, the pane alone for a thread or
-- prose read full-screen, and seam's own pane beside a thread once `gp` asked for it
local function mode_wanted()
  local b = st.review
  if b and b.level == 'thread' then
    return st.thread_pane and st.obuf and 'side' or 'full'
  end
  return b and b.level == 'prose' and 'full' or 'split'
end

--- Is the cursor in the pane?
---@return boolean
function M.in_pane()
  return M.valid() and api.nvim_get_current_win() == st.rwin.pane
end

--- The item of the list's row under the cursor (seam.review.lists), and its line.
---@return table|nil, integer|nil
function M.item()
  local b = st.review
  if not (b and M.valid() and st.rwin.left and api.nvim_win_is_valid(st.rwin.left)) then
    return nil
  end
  local l = api.nvim_win_get_cursor(st.rwin.left)[1]
  return b.rows[l], l
end

local function find_row(rows, total, pred)
  for i = 1, total do
    if rows[i] and pred(rows[i], i) then
      return i
    end
  end
  for i = 1, total do
    if rows[i] then
      return i
    end
  end
  return 1
end

--- The pane and the heads for the list's row under the cursor, drawn when what they show changed.
---@param keep_view? boolean the pane's scroll stays
function M.update_pane(keep_view)
  local b = st.review
  if not (b and M.valid()) then
    return
  end
  local item = M.item()
  if not item then
    if b.level == 'overview' and b.tab == 'threads' and not next(b.rows) then
      b.shown_key = nil
      panes.head()
      panes.thread(nil, keep_view)
    end
    return
  end
  local key = table.concat({
    b.level,
    b.tab or 'changes',
    b.thread_filter or 'all',
    item.key,
    b.pane_mode,
    tostring(b.whole_file),
    tostring(b.all_open),
    tostring(b.marks_off),
    tostring(b.told_n or 0),
    tostring(b.rev or 0),
    tostring(b.doc._anchored or 0),
    tostring(M.in_pane()),
  }, '|')
  if b.shown_key == key then
    return
  end
  b.shown_key = key

  if b.level == 'overview' and b.tab == 'threads' then
    b.thread_id = item.id
    panes.head()
    panes.thread(item.thread, keep_view)
  elseif b.level == 'overview' then
    b.sec_idx = item.si
    b.goal_key = item.key
    panes.head()
    if item.kind == 'chunk' or item.kind == 'group' or item.kind == 'data' then
      -- a group's row of the Changes tab shows the group, a member's row that member alone,
      -- as the section's list does
      panes.section(item, keep_view)
    else
      panes.overview(item.sec, keep_view)
    end
  else
    b.sec_cursors[b.sec_idx] = api.nvim_win_get_cursor(st.rwin.left)[1]
    panes.head()
    panes.section(item, keep_view)
  end
  vim.cmd 'redrawstatus'
end

--- `j` `k`: the list's next item, the cursor on its first line.
---@param dir integer
function M.step(dir)
  local b = st.review
  if not (b and M.valid()) then
    return
  end
  local cur = api.nvim_win_get_cursor(st.rwin.left)[1]
  local n = api.nvim_buf_line_count(st.rbuf.left)
  local cur_key = b.rows[cur] and b.rows[cur].key or nil
  local i = cur + dir
  while i >= 1 and i <= n do
    local it = b.rows[i]
    if it and it.key ~= cur_key then
      while i > 1 and b.rows[i - 1] and b.rows[i - 1].key == it.key do
        i = i - 1
      end
      api.nvim_win_set_cursor(st.rwin.left, { i, 0 })
      M.update_pane(false)
      return
    end
    i = i + dir
  end
end

--- The list's next item that `want` holds for.
---@param dir integer
---@param want fun(item: table): boolean
function M.jump_left(dir, want)
  local b = st.review
  if not (b and M.valid()) then
    return
  end
  local cur = api.nvim_win_get_cursor(st.rwin.left)[1]
  local n = api.nvim_buf_line_count(st.rbuf.left)
  local cur_key = b.rows[cur] and b.rows[cur].key or nil
  local i = cur + dir
  while i >= 1 and i <= n do
    local it = b.rows[i]
    if it and it.key ~= cur_key and want(it) then
      while i > 1 and b.rows[i - 1] and b.rows[i - 1].key == it.key do
        i = i - 1
      end
      api.nvim_win_set_cursor(st.rwin.left, { i, 0 })
      M.update_pane(false)
      return
    end
    i = i + dir
  end
end

--- The pane's next row whose meta `pred` holds for, centred.
---@param dir integer
---@param pred fun(meta: table, cur: table): boolean
---@return boolean moved
function M.jump_pane(dir, pred)
  if not M.valid() then
    return false
  end
  local buf = st.rbuf.pane
  local n = api.nvim_buf_line_count(buf)
  local cur = api.nvim_win_get_cursor(st.rwin.pane)[1]
  local cur_m = draw.meta(buf, cur)
  local i = cur + dir
  while i >= 1 and i <= n do
    local m = draw.meta(buf, i)
    if pred(m, cur_m) then
      if m.kind == 'thread' and m.thread_id and not m.thread_page then
        while i > 1 and draw.meta(buf, i - 1).thread_id == m.thread_id do
          i = i - 1
        end
        if i == cur and dir < 0 then
          i = i - 1
          goto continue
        end
      end
      api.nvim_win_set_cursor(st.rwin.pane, { i, 0 })
      api.nvim_win_call(st.rwin.pane, function()
        vim.cmd 'normal! zz'
      end)
      S().paint()
      return true
    end
    ::continue::
    i = i + dir
  end
  return false
end

--- The review's windows: the list beside the pane, or the pane alone for a thread or prose read
--- full-screen. Nothing when they are there already.
function M.layout()
  local want_mode = mode_wanted()
  if st.screen == 'review' and M.valid() and st.rwin.mode == want_mode then
    return
  end
  local s = S()
  st.screen, st.rwin = 'review', nil
  local head = s.reset_tab()
  api.nvim_win_set_buf(head, st.rbuf.head)
  if want_mode == 'side' then
    -- the thread on the left, seam's pane with its head on the right, as beside the code
    local pane = s.split(st.rbuf.pane, head, 'below', true)
    local ipane = s.split(st.obuf.pane, pane, 'right')
    local phead = s.split(st.rbuf.phead, pane, 'above')
    local iphead = s.split(st.obuf.phead, ipane, 'above')
    for _, w in ipairs { head, phead, iphead, ipane } do
      s.winopts(w)
    end
    s.winopts(pane, true)
    s.wrap(pane)
    s.wrap(ipane)
    for _, w in ipairs { phead, pane, iphead, ipane } do
      vim.wo[w].winfixwidth = false
    end
    for _, w in ipairs { head, phead, iphead } do
      vim.wo[w].winfixheight = true
    end
    for _, w in ipairs { head, phead, pane, iphead, ipane } do
      vim.wo[w].fillchars = vim.wo[w].fillchars:gsub('horizdown:│', 'horizdown:─')
    end
    vim.wo[head].fillchars = vim.wo[head].fillchars:gsub('horiz: ', 'horiz:─')
    api.nvim_win_set_height(head, 1)
    api.nvim_win_set_height(phead, 3)
    api.nvim_win_set_height(iphead, 3)
    api.nvim_win_set_width(pane, math.floor(vim.o.columns * M.SHARE))
    st.rwin = { mode = 'side', head = head, phead = phead, pane = pane, info = { phead = iphead, pane = ipane } }
    api.nvim_set_current_win(pane)
    return
  end
  if want_mode == 'full' then
    local phead = s.split(st.rbuf.phead, head, 'below')
    local pane = s.split(st.rbuf.pane, phead, 'below', true)
    for _, w in ipairs { head, phead } do
      s.winopts(w)
    end
    s.winopts(pane, true)
    s.wrap(pane)
    vim.wo[phead].winfixwidth = false
    vim.wo[pane].winfixwidth = false
    vim.wo[head].winfixheight = true
    vim.wo[phead].winfixheight = true
    for _, w in ipairs { head, phead, pane } do
      vim.wo[w].fillchars = vim.wo[w].fillchars:gsub('horizdown:│', 'horizdown:─')
    end
    vim.wo[head].fillchars = vim.wo[head].fillchars:gsub('horiz: ', 'horiz:─')
    api.nvim_win_set_height(head, 1)
    api.nvim_win_set_height(phead, 3)
    st.rwin = { mode = 'full', head = head, phead = phead, pane = pane }
    api.nvim_set_current_win(pane)
    return
  end
  local left = s.split(st.rbuf.left, head, 'below', true)
  local phead = s.split(st.rbuf.phead, left, 'right')
  local pane = s.split(st.rbuf.pane, phead, 'below')
  for _, w in ipairs { head, phead, pane } do
    s.winopts(w)
  end
  s.winopts(left, true)
  s.wrap(pane)
  vim.wo[phead].winfixwidth = false
  vim.wo[pane].winfixwidth = false
  vim.wo[head].winfixheight = true
  vim.wo[phead].winfixheight = true
  for _, w in ipairs { head, left, phead, pane } do
    vim.wo[w].fillchars = vim.wo[w].fillchars:gsub('horizdown:│', 'horizdown:─')
  end
  vim.wo[head].fillchars = vim.wo[head].fillchars:gsub('horiz: ', 'horiz:─')
  vim.wo[left].winhighlight = vim.wo[left].winhighlight .. ',WinBar:SeamLabel,WinBarNC:SeamLabel'
  api.nvim_win_set_width(left, lists.W)
  api.nvim_win_set_height(head, 1)
  api.nvim_win_set_height(phead, 3)
  st.rwin = { mode = 'split', head = head, left = left, phead = phead, pane = pane }
  api.nvim_set_current_win(left)
end

--- The terminal has another width: the thread and the pane beside it share it as they did.
function M.resized()
  if M.valid() and st.rwin.mode == 'side' then
    api.nvim_win_set_width(st.rwin.pane, math.floor(vim.o.columns * M.SHARE))
  end
end

--- The list drawn again for where the review is, the cursor on the row it was left on, and the pane.
---@param force_pane? boolean the pane drawn again even when its row did not change
---@param keep_pane_view? boolean the pane's scroll stays
function M.redraw(force_pane, keep_pane_view)
  local b = st.review
  if not b then
    return
  end
  if not M.valid() or st.rwin.mode ~= mode_wanted() then
    M.layout()
  end
  if not M.valid() then
    return
  end
  if b.level == 'thread' then
    local th = b.thread_id and rdoc.thread_by_id(b.doc, b.thread_id) or nil
    if not th then
      local list = active.threads()
      th = list[1]
      b.thread_id = th and th.id or nil
    end
    panes.head()
    panes.thread(th, keep_pane_view)
    require('seam.review.side').again()
    vim.cmd 'redrawstatus'
    return
  end
  if b.level == 'prose' then
    local sec = active.section()
    panes.head()
    if b.prose_group then
      panes.prose_group(b.prose_group, keep_pane_view)
    else
      panes.overview(sec, keep_pane_view)
    end
    if not keep_pane_view then
      for i = 1, api.nvim_buf_line_count(st.rbuf.pane) do
        if vim.trim(api.nvim_buf_get_lines(st.rbuf.pane, i - 1, i, false)[1] or '') ~= '' then
          api.nvim_win_set_cursor(st.rwin.pane, { i, 0 })
          break
        end
      end
    end
    vim.cmd 'redrawstatus'
    return
  end
  local out, rows
  if b.level == 'overview' and b.tab == 'threads' then
    vim.wo[st.rwin.left].winbar = lists.bar 'threads'
    out, rows = lists.threads()
  elseif b.level == 'overview' then
    vim.wo[st.rwin.left].winbar = lists.bar 'changes'
    out, rows = lists.changes()
  else
    vim.wo[st.rwin.left].winbar = ' %#SeamBold#Groups & Chunks%#SeamLabel#   (K changes · J code)'
    out, rows = lists.section()
  end
  b.rows = rows
  st.drawing = true
  draw.put(st.rbuf.left, out)
  local target_line
  if b.level == 'overview' and b.tab == 'threads' then
    target_line = find_row(rows, #out, function(it)
      return it.id == b.thread_id
    end)
  elseif b.level == 'overview' then
    for i = 1, #out do
      if b.goal_key and rows[i] and rows[i].key == b.goal_key then
        target_line = i
        break
      end
    end
    target_line = target_line or find_row(rows, #out, function(it)
      return it.si == b.sec_idx
    end)
  else
    local saved = b.sec_cursors[b.sec_idx]
    local want = b.want_key
    b.want_key = nil
    local at_want = want and find_row(rows, #out, function(it)
      return it.key == want
    end)
    if at_want and rows[at_want] and rows[at_want].key == want then
      target_line = at_want
    elseif saved and saved <= #out and rows[saved] then
      target_line = saved
    else
      target_line = find_row(rows, #out, function(it)
        return it.kind == 'group'
      end)
    end
  end
  api.nvim_win_set_cursor(st.rwin.left, { target_line, 0 })
  st.drawing = false
  if force_pane then
    b.shown_key = nil
  end
  M.update_pane(keep_pane_view)
end

--- The review's buffers, made once, with their keys.
function M.init()
  if st.rbuf and api.nvim_buf_is_valid(st.rbuf.left) then
    return
  end
  local s = S()
  st.rbuf = {
    head = draw.scratch 'review-head',
    left = draw.scratch 'review-left',
    phead = draw.scratch 'review-phead',
    pane = draw.scratch 'review-pane',
  }
  require('seam.review.keys').left(st.rbuf.left)
  require('seam.review.keys').pane(st.rbuf.pane)
  require('seam.review.keys').pane(st.rbuf.phead)
  vim.keymap.set('n', 'q', function()
    s.close()
  end, { buffer = st.rbuf.head, nowait = true, silent = true })
  api.nvim_create_autocmd('CursorMoved', {
    group = s.aug,
    buffer = st.rbuf.left,
    callback = function()
      if st.screen == 'review' and not st.drawing then
        M.update_pane(false)
      end
    end,
  })
  api.nvim_create_autocmd('CursorMoved', {
    group = s.aug,
    buffer = st.rbuf.pane,
    callback = function()
      if st.screen == 'review' and not st.drawing then
        require('seam.review.side').moved()
        vim.cmd 'redrawstatus'
      end
    end,
  })
  api.nvim_create_autocmd('WinEnter', {
    group = s.aug,
    buffer = st.rbuf.pane,
    callback = function()
      if st.screen == 'review' and M.valid() and not compose.is_open() then
        vim.wo[st.rwin.pane].cursorline = true
        if st.rwin.left and api.nvim_win_is_valid(st.rwin.left) then
          vim.wo[st.rwin.left].cursorline = false
          st.review.shown_key = nil
          M.update_pane(true)
        else
          vim.cmd 'redrawstatus'
        end
      end
    end,
  })
  api.nvim_create_autocmd('WinEnter', {
    group = s.aug,
    buffer = st.rbuf.left,
    callback = function()
      if st.screen == 'review' and M.valid() and not compose.is_open() then
        if st.rwin.left and api.nvim_win_is_valid(st.rwin.left) then
          vim.wo[st.rwin.left].cursorline = true
        end
        vim.wo[st.rwin.pane].cursorline = false
        st.review.shown_key = nil
        M.update_pane(true)
      end
    end,
  })
  api.nvim_create_autocmd('WinEnter', {
    group = s.aug,
    buffer = st.rbuf.head,
    callback = function()
      if st.screen == 'review' and M.valid() then
        api.nvim_set_current_win((st.rwin.left and api.nvim_win_is_valid(st.rwin.left)) and st.rwin.left or st.rwin.pane)
      end
    end,
  })
  api.nvim_create_autocmd('WinEnter', {
    group = s.aug,
    buffer = st.rbuf.phead,
    callback = function()
      if st.screen == 'review' and M.valid() then
        api.nvim_set_current_win(st.rwin.pane)
      end
    end,
  })
end

--- Open or return to the review screen (preserving level, tab, section, pane focus, and cursor).
function M.show(doc, opts)
  opts = opts or {}
  M.init()
  if opts.home then
    if st.screen ~= 'tree' and st.screen ~= 'code' and not (st.screen == 'review' and M.valid()) then
      S().show()
    end
    return picker.open()
  end
  if doc then
    rdoc.reset_cache()
    st.reviews_cache = nil
    st.review = active.new_state(doc)
    active.watch()
    local base = rdoc.base_ref(doc)
    if base and base ~= '' then
      st.range = { from = base }
      st.diff = true
      S().ask_changes()
    end
  end
  if not (st.review and st.review.doc) then
    vim.notify('seam: no review loaded', vim.log.levels.WARN)
    return
  end
  M.layout()
  M.redraw(true, false)
  if st.review.return_pane and M.valid() then
    local saved = st.review.return_pane_view
    st.review.return_pane = nil
    st.review.return_pane_view = nil
    api.nvim_set_current_win(st.rwin.pane)
    if saved then
      panes.restore_view(saved)
      S().paint()
    end
  end
end

--- The Changes list on the row `key` stands for, the pane on it, the cursor in the list.
---@param key string
function M.go(key)
  local b = st.review
  for _, sec in ipairs(b.doc.sections or {}) do
    if key:find(sec.id, 1, true) and b.goal_folds then
      b.goal_folds[sec.id] = nil
    end
  end
  b.level, b.tab, b.goal_key, b.pane_mode, b.shown_key = 'overview', 'changes', key, 'Explain', nil
  M.redraw(true, false)
  if M.valid() and st.rwin.left and api.nvim_win_is_valid(st.rwin.left) then
    api.nvim_set_current_win(st.rwin.left)
  end
end

--- `gb` on the tree and on the code screen: back to the review screen as it was left. With no
--- review active, nothing.
function M.resume()
  if active.doc() then
    M.show()
  end
end

return M
