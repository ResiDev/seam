-- Moving through a review: into a section, a chunk's code, a thread or a prose section read
-- full-screen, and back up; between the list and the pane; from a thread to its lines in Changes
-- and back (`gb`). Across to the tree and from it is seam.arrange.
local api = vim.api
local active = require 'seam.review.active'
local draw = require 'seam.draw'
local folds = require 'seam.review.folds'
local inline = require 'seam.review.inline'
local panes = require 'seam.review.panes'
local rdoc = require 'seam.review.doc'
local refs = require 'seam.review.refs'
local screen = require 'seam.review.screen'
local st = require 'seam.state'
local stops = require 'seam.review.stops'
local tabs = require 'seam.review.tabs'
local M = {}

local function S()
  return require 'seam.screen'
end

local function push_nav()
  local b = st.review
  if not (b and b.doc) then
    return
  end
  b.nav_stack = b.nav_stack or {}
  b.nav_stack[#b.nav_stack + 1] = {
    level = b.level,
    tab = b.tab,
    thread_id = b.thread_id,
    sec_idx = b.sec_idx,
    goal_key = b.goal_key,
    in_pane = screen.in_pane(),
    pane_view = screen.valid() and api.nvim_win_call(st.rwin.pane, vim.fn.winsaveview) or nil,
    return_to = b.return_to,
    return_changes_view = b.return_changes_view,
    prose_return = b.prose_return,
    prose_group = b.prose_group,
  }
  if #b.nav_stack > 30 then
    table.remove(b.nav_stack, 1)
  end
end

--- `gb`: back to where the last jump left from.
---@return boolean went
function M.back()
  local b = st.review
  if not (b and screen.valid()) then
    return false
  end
  local stack = b.nav_stack
  if not (stack and #stack > 0) then
    if b.level == 'thread' and b.return_to then
      M.leave_pane()
      return true
    end
    vim.notify('seam: nowhere to go back to', vim.log.levels.INFO)
    return false
  end
  local prev = table.remove(stack)
  b.level = prev.level
  b.tab = prev.tab
  b.thread_id = prev.thread_id
  if prev.sec_idx then
    b.sec_idx = prev.sec_idx
  end
  -- the Changes list on the row it was on, not the one a jump put it on
  b.goal_key = prev.goal_key
  b.return_to = prev.return_to
  b.return_changes_view = prev.return_changes_view
  b.prose_return = prev.prose_return
  b.prose_group = prev.prose_group
  b.shown_key = nil
  screen.layout()
  screen.redraw(true, false)
  if b.level == 'thread' or b.level == 'prose' or prev.in_pane then
    api.nvim_set_current_win(st.rwin.pane)
    if prev.pane_view then
      panes.restore_view(prev.pane_view)
      S().paint()
    end
  elseif st.rwin.left and api.nvim_win_is_valid(st.rwin.left) then
    api.nvim_set_current_win(st.rwin.left)
    if prev.pane_view then
      panes.restore_view(prev.pane_view)
      S().paint()
    end
  end
  vim.cmd 'redrawstatus'
  return true
end

--- `f`: the Threads tab's next filter.
function M.cycle_filter()
  local b = st.review
  if not (b and b.level == 'overview' and b.tab == 'threads') then
    return
  end
  local idx = vim.fn.index(active.FILTERS, b.thread_filter or 'all') + 1
  b.thread_filter = active.FILTERS[(idx % #active.FILTERS) + 1]
  vim.notify('seam: threads filter -> ' .. (active.FILTER_LABELS[b.thread_filter] or b.thread_filter), vim.log.levels.INFO)
  screen.redraw(true, false)
end

--- `l`: into the pane, the cursor on its first row of text (its first chunk with `jump_first_chunk`).
---@param jump_first_chunk? boolean
function M.enter_pane(jump_first_chunk)
  if not screen.valid() then
    return
  end
  api.nvim_set_current_win(st.rwin.pane)
  local buf = st.rbuf.pane
  local cur = api.nvim_win_get_cursor(st.rwin.pane)[1]
  if cur == 1 then
    local moved = false
    if jump_first_chunk then
      for i = 1, api.nvim_buf_line_count(buf) do
        local m = draw.meta(buf, i)
        if m.kind == 'code' or m.kind == 'chunk_head' or m.kind == 'thread' then
          api.nvim_win_set_cursor(st.rwin.pane, { i, 0 })
          moved = true
          break
        end
      end
    end
    if not moved then
      for i = 1, api.nvim_buf_line_count(buf) do
        if vim.trim(api.nvim_buf_get_lines(buf, i - 1, i, false)[1] or '') ~= '' then
          api.nvim_win_set_cursor(st.rwin.pane, { i, 0 })
          break
        end
      end
    end
  end
  st.review.shown_key = nil
  screen.update_pane(true)
end

--- Open a thread full-screen from anywhere (Seam Code, Changes pane, or Threads tab).
--- `opts.return_to` (`'code'` | `'changes'` | nil) controls where `K` / `<Esc>` goes back to.
---@param thread_id integer
---@param opts? { return_to?: 'code'|'changes' }
function M.open_thread(thread_id, opts)
  opts = opts or {}
  screen.init()
  local b = st.review
  if not (b and b.doc) then
    return
  end
  if opts.return_to == 'changes' and screen.valid() then
    push_nav()
    b.return_changes_view = api.nvim_win_call(st.rwin.pane, vim.fn.winsaveview)
  else
    b.return_changes_view = nil
  end
  b.return_to = opts.return_to
  b.thread_id = thread_id
  b.level = 'thread'
  b.shown_key = nil
  screen.layout()
  screen.redraw(true, false)
end

--- `<Esc>`: out of the pane to the list; from a thread or prose read full-screen, to where it was opened from.
function M.leave_pane()
  local b = st.review
  if not (b and screen.valid()) then
    return
  end
  -- off the thread: no place to look is under the cursor
  b.look = nil
  if b.level == 'prose' then
    local ret = b.prose_return or 'overview'
    b.prose_return = nil
    b.prose_group = nil
    b.level = ret
    b.tab = 'changes'
    b.shown_key = nil
    screen.redraw(true, false)
    if screen.valid() and st.rwin.left and api.nvim_win_is_valid(st.rwin.left) then
      api.nvim_set_current_win(st.rwin.left)
    end
    return
  end
  if b.level == 'thread' then
    local ret = b.return_to
    local saved_changes = b.return_changes_view
    b.return_to = nil
    b.return_changes_view = nil
    if ret == 'changes' and b.nav_stack and #b.nav_stack > 0 then
      local top_nav = b.nav_stack[#b.nav_stack]
      if top_nav.level == 'overview' and top_nav.tab == 'changes' then
        table.remove(b.nav_stack)
      end
    end
    if ret == 'code' then
      b.level = 'overview'
      b.tab = 'threads'
      if require('seam.screen_code').resume() then
        return
      end
    end
    if ret == 'tree' then
      b.level = 'overview'
      b.tab = 'threads'
      S().show()
      local w = require('seam.pane').wins()
      if w and w.pane and api.nvim_win_is_valid(w.pane) then
        api.nvim_set_current_win(w.pane)
      end
      return
    end
    if ret == 'changes' then
      b.level = 'overview'
      b.tab = 'changes'
      b.shown_key = nil
      screen.redraw(true, false)
      api.nvim_set_current_win(st.rwin.pane)
      if saved_changes then
        panes.restore_view(saved_changes)
        S().paint()
      end
      return
    end
    b.level = 'overview'
    b.tab = 'threads'
    b.shown_key = nil
    screen.redraw(true, false)
    if screen.valid() and st.rwin.left and api.nvim_win_is_valid(st.rwin.left) then
      api.nvim_set_current_win(st.rwin.left)
    end
    return
  end
  if st.rwin.left and api.nvim_win_is_valid(st.rwin.left) then
    api.nvim_set_current_win(st.rwin.left)
  end
  st.review.shown_key = nil
  screen.update_pane(true)
end

-- Jump from a thread in the `Threads` tab or full-screen Thread view straight to its anchored line in `Changes`!
function M.thread_in_changes(th)
  local b = st.review
  if not (b and b.doc and th) then
    return
  end
  if not th.file then
    vim.notify('seam: this is a general thread (not anchored to a file line)', vim.log.levels.INFO)
    return
  end
  local si = rdoc.section_of_thread(b.doc, th)
  if not si then
    local s, e = rdoc.thread_range(th, th.file)
    stops.open_code(th.file, e or s or 1, nil, nil, nil, nil, th)
    return
  end
  push_nav()
  b.level = 'overview'
  b.tab = 'changes'
  b.sec_idx = si
  b.folded = b.folded or {}
  b.folded[th.id] = false
  -- the list on the row of the first chunk holding the thread's lines (a chunk with no lines
  -- holds every line of its file), that chunk open, so the pane has the thread on its line
  local sec = b.doc.sections[si]
  if sec then
    b.chunk_folds = b.chunk_folds or {}
    local key
    for _, entry in ipairs(rdoc.section_chunks(sec)) do
      local ch = entry.chunk
      if rdoc.holds(b.doc, ch, th) then
        b.chunk_folds[folds.sec_key(sec, entry.group, entry.ci)] = false
        key = key or ('chunk:%s:%d:%s'):format(entry.group.id, entry.ci, ch.file)
      end
    end
    b.goal_key = key or ('sec:' .. sec.id)
    b.pane_mode = 'Explain'
    if b.goal_folds then
      b.goal_folds[sec.id] = nil
    end
  end
  screen.redraw(true, false)
  api.nvim_set_current_win(st.rwin.pane)
  local buf = st.rbuf.pane
  local target_row = nil
  local s, e = rdoc.thread_range(th)
  for i = 1, api.nvim_buf_line_count(buf) do
    local m = draw.meta(buf, i)
    if m.kind == 'thread' and m.thread_id == th.id then
      target_row = i
      break
    end
    if not target_row and m.kind == 'code' and m.at and m.at.path == th.file and m.lnum == (e or s) then
      target_row = i
    end
  end
  if target_row then
    api.nvim_win_set_cursor(st.rwin.pane, { target_row, 0 })
    api.nvim_win_call(st.rwin.pane, function()
      vim.cmd 'normal! zz'
    end)
    S().paint()
  end
end

-- Open the `Threads` tab focused on `thread_id` (or first thread).
function M.threads_tab(thread_id)
  local b = st.review
  if not (b and b.doc) then
    return
  end
  if b.level ~= 'overview' or b.tab ~= 'threads' then
    push_nav()
  end
  if thread_id then
    b.thread_id = thread_id
  end
  tabs.show_threads()
end

--- `J` on the list: a thread full-screen, a section's groups and chunks, a prose section or
--- group read full-screen, a chunk or a file on the code screen, a group's first.
function M.enter()
  local b = st.review
  local item = screen.item()
  if not (b and item) then
    return
  end
  if b.level == 'overview' and b.tab == 'threads' then
    if item.kind == 'thread_item' then
      b.thread_id = item.id
      b.level = 'thread'
      b.shown_key = nil
      screen.redraw(true, false)
    end
    return
  end
  if item.kind == 'group' and rdoc.is_prose_group(item.group) then
    -- a group of prose alone, read full-screen; K comes back to its row
    b.prose_return = b.level
    b.prose_group = item.group
    b.level = 'prose'
    b.shown_key = nil
    screen.redraw(true, false)
    return
  end
  if item.kind == 'data' then
    -- a shape: where its type is declared
    local place = rdoc.data_place(b.doc, item.data)
    if not place then
      vim.notify(('seam: %s has no type in the code to open'):format(item.data.name or item.data.id), vim.log.levels.INFO)
      return
    end
    b.sec_idx, b.goal_key = item.si, item.key
    stops.open_code(place.path, place.line, place.end_line, nil, nil, nil, item.data)
    return
  end
  if item.kind == 'chunk' or item.kind == 'group' then
    -- a member's row on the code screen, a group's row on its first member; K comes back here
    local ci = item.kind == 'chunk' and item.ci or 1
    if item.kind == 'group' then
      -- the first member there is code of: a deleted file has none
      for i, c in ipairs(item.group.chunks) do
        if not rdoc.unopened(st.root, b.doc, c) then
          ci = i
          break
        end
      end
    end
    local ch = item.group.chunks[ci]
    local key = ('chunk:%s:%d:%s'):format(item.group.id, ci, ch.file)
    if b.level == 'overview' then
      b.sec_idx = item.si
      b.goal_key = item.key
    end
    stops.open_chunk(ch, stops.index(key))
    return
  end
  if b.level == 'overview' then
    if rdoc.is_told(item.sec) then
      -- its data and its steps are all on the list already: into the pane, over them all
      M.enter_pane(false)
      return
    end
    if rdoc.is_prose_section(item.sec) then
      b.sec_idx = item.si
      b.prose_return = 'overview'
      b.prose_group = nil
      b.level = 'prose'
      b.shown_key = nil
      screen.redraw(true, false)
      return
    end
    b.sec_idx = item.si
    b.level = 'section'
    b.pane_mode = 'Explain'
    screen.redraw(true, false)
    return
  end
end

--- `J` in the pane: a folded chunk opened, a thread full-screen, a reference followed, else the
--- code screen on the line.
function M.enter_from_pane()
  local b = st.review
  if not b then
    return
  end
  local cur = api.nvim_win_get_cursor(st.rwin.pane)[1]
  local m = draw.meta(st.rbuf.pane, cur)
  -- a shape or a step named on a row: the list on it, `gb` back
  if m.goto_key then
    push_nav()
    screen.go(m.goto_key)
    return
  end
  -- A place to look, a chunk a thread's message brings as a line: the code screen on its lines,
  -- its notes under them (seam.review.side); a reference under the cursor in its label followed.
  -- `za` opens its code here
  if m.place and m.chunk then
    local ref, exact = refs.at(st.rwin.pane, st.rbuf.pane)
    if ref and exact then
      refs.follow(ref)
      return
    end
    require('seam.review.side').look()
    stops.open_chunk(m.chunk)
    return
  end
  -- Expand a collapsed chunk in place on `<CR>` / `J`
  if m.kind == 'msg_chunk_fold' and m.chunk_key then
    folds.toggle_at(st.rwin.pane, st.rbuf.pane)
    return
  end
  local ref, exact = refs.at(st.rwin.pane, st.rbuf.pane)
  -- On an inline thread bubble in Changes/Section: follow exact prose ref under cursor, else open thread full-screen
  if not active.on_thread() and m.kind == 'thread' and m.thread_id then
    if ref and exact then
      refs.follow(ref)
      return
    end
    M.open_thread(m.thread_id, { return_to = 'changes' })
    return
  end
  -- On prose / notes / thread messages (non-code rows): follow the backticked reference on this line
  if ref and m.kind ~= 'code' and m.kind ~= 'chunk_head' then
    refs.follow(ref)
    return
  end
  local th, anchor = inline.target_at(st.rwin.pane, st.rbuf.pane)
  if anchor and anchor.file then
    local of = m.chunk and m.chunk.file == anchor.file and m.chunk or { file = anchor.file }
    local why = rdoc.unopened(st.root, b.doc, of)
    if why then
      vim.notify(('seam: %s is %s: no code to open'):format(rdoc.basename(anchor.file), why), vim.log.levels.INFO)
      return
    end
    -- the row's own place is on disk; the anchor's lines are of the version the section is of
    local s = anchor.lines and anchor.lines[1] or 1
    local e = anchor.lines and (anchor.lines[2] or s) or s
    stops.open_code(anchor.file, m.at and m.at.path == anchor.file and m.at.line or e, nil, nil, nil, nil, m.chunk and of or th or of)
  end
end

--- `K`: out of the pane, or from a section back to the Changes tab.
function M.up()
  local b = st.review
  if not b then
    return
  end
  if screen.in_pane() then
    M.leave_pane()
    return
  end
  if b.level == 'section' then
    -- Changes on the row the section's list was on: the same group, the same member
    local item = screen.item()
    if item then
      b.goal_key = item.kind == 'sec_head' and ('sec:' .. item.sec.id) or item.key
    end
    b.level = 'overview'
    b.tab = 'changes'
    b.pane_mode = 'Explain'
    screen.redraw(true, false)
  end
end

-- threads in the order of their numbers, `#1` `#2` `#3`, as `L` `H` step them
local function by_number(a, b)
  local x, y = tonumber(a.id), tonumber(b.id)
  if x and y then
    return x < y
  end
  return tostring(a.id) < tostring(b.id)
end

--- `L` `H`: the next or previous of what the cursor is on: on the Changes list the next section,
--- group or member; on the Threads list, or in one, the next thread; in a section, the next one.
---@param d integer
function M.step_section(d)
  local b = st.review
  if not (b and b.doc) then
    return
  end
  if b.level == 'thread' then
    -- the next or previous thread by its number, of those the list's filter keeps
    local list = active.threads()
    if #list == 0 then
      return
    end
    table.sort(list, by_number)
    local idx = 1
    for i, th in ipairs(list) do
      if th.id == b.thread_id then
        idx = i
        break
      end
    end
    local nxt = list[((idx - 1 + d) % #list) + 1]
    b.thread_id = nxt.id
    b.shown_key = nil
    screen.redraw(true, false)
    return
  end
  if b.level == 'prose' then
    if b.prose_group then
      return
    end
    local n = #b.doc.sections
    if n == 0 then
      return
    end
    b.sec_idx = ((b.sec_idx - 1 + d) % n) + 1
    local nxt = active.section()
    if nxt and rdoc.is_prose_section(nxt) then
      b.level = 'prose'
    elseif rdoc.is_told(nxt) then
      screen.go('sec:' .. nxt.id)
      return
    else
      b.level = 'section'
      b.pane_mode = 'Explain'
    end
    b.shown_key = nil
    screen.redraw(true, false)
    return
  end
  if b.level == 'overview' and b.tab == 'threads' then
    -- the next or previous thread by its number, wherever the list has it, round the ends
    local rows, heads, last = b.rows or {}, {}, nil
    for i = 1, api.nvim_buf_line_count(st.rbuf.left) do
      local it = rows[i]
      local id = it and it.kind == 'thread_item' and it.thread and it.thread.id or nil
      if id and id ~= last then
        heads[#heads + 1] = { id = id, row = i }
      end
      last = id or last
    end
    if #heads == 0 then
      return
    end
    -- the thread the cursor is in: the last head at or above it, none above the first
    local cur, on = api.nvim_win_get_cursor(st.rwin.left)[1], nil
    for _, h in ipairs(heads) do
      if h.row <= cur then
        on = h.id
      end
    end
    table.sort(heads, by_number)
    local at = 0
    for n, h in ipairs(heads) do
      if h.id == on then
        at = n
      end
    end
    local to = at == 0 and (d > 0 and 1 or #heads) or ((at - 1 + d) % #heads) + 1
    api.nvim_win_set_cursor(st.rwin.left, { heads[to].row, 0 })
    screen.update_pane(false)
    return
  end
  if b.level == 'overview' then
    -- the next or previous row of the kind the cursor is on, round the ends: from a section's
    -- title to the next one's, from a group's to the next group's, from a file to the next file
    local rows, n = b.rows or {}, api.nvim_buf_line_count(st.rbuf.left)
    local cur = api.nvim_win_get_cursor(st.rwin.left)[1]
    local on
    for i = cur, 1, -1 do
      on = on or rows[i]
    end
    for i = cur + 1, n do
      on = on or rows[i]
    end
    if not on then
      return
    end
    local heads, at, last = {}, 1, nil
    for i = 1, n do
      local it = rows[i]
      if it and it.kind == on.kind and it.key ~= last then
        heads[#heads + 1] = i
        at = it.key == on.key and #heads or at
      end
      last = it and it.key or last
    end
    api.nvim_win_set_cursor(st.rwin.left, { heads[(at - 1 + d) % #heads + 1], 0 })
    screen.update_pane(false)
    return
  end
  local n = #b.doc.sections
  if n == 0 then
    return
  end
  b.sec_idx = ((b.sec_idx - 1 + d) % n) + 1
  b.pane_mode = 'Explain'
  screen.redraw(true, false)
end

return M
