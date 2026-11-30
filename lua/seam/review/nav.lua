-- Moving through a review: into a section, a chunk's code, a thread or a prose section read
-- full-screen, and back up; between the list and the pane; from a thread to its lines in Changes
-- and back (`gb`); across to the tree and from it.
local api = vim.api
local active = require 'seam.review.active'
local draw = require 'seam.draw'
local folds = require 'seam.review.folds'
local index = require 'seam.index'
local inline = require 'seam.review.inline'
local lit = require 'seam.review.lit'
local panes = require 'seam.review.panes'
local picker = require 'seam.review.picker'
local rdoc = require 'seam.review.doc'
local refs = require 'seam.review.refs'
local rindex = require 'seam.review.index'
local screen = require 'seam.review.screen'
local st = require 'seam.state'
local stops = require 'seam.review.stops'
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

--- The Changes or the Threads tab, the cursor in its list.
---@param tab_name 'changes'|'threads'
function M.set_tab(tab_name)
  local b = st.review
  if not (b and b.doc) then
    return
  end
  b.level = 'overview'
  b.tab = tab_name
  b.shown_key = nil
  screen.redraw(true, false)
  if screen.valid() and st.rwin.left and api.nvim_win_is_valid(st.rwin.left) then
    api.nvim_set_current_win(st.rwin.left)
  end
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
      require('seam.screen_code').resume()
      return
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
    local s, e = rdoc.thread_range(th)
    stops.open_code(th.file, e or s or 1)
    return
  end
  push_nav()
  b.level = 'overview'
  b.tab = 'changes'
  b.sec_idx = si
  b.folded = b.folded or {}
  b.folded[th.id] = false
  -- Ensure the chunk containing `th` is expanded in Changes so the anchor + thread are visible
  local sec = b.doc.sections[si]
  if sec and b.chunk_folds then
    local s, e = rdoc.thread_range(th)
    for _, entry in ipairs(rdoc.section_chunks(sec)) do
      local ch = entry.chunk
      if ch.file == th.file and (not ch.lines or not s or (e >= ch.lines[1] - 2 and s <= (ch.lines[2] or ch.lines[1]) + 2)) then
        b.chunk_folds[folds.sec_key(sec, entry.group, entry.ci)] = false
      end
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
  M.set_tab 'threads'
end

--- `J` on the list: a thread full-screen, a section's groups and chunks, a prose section read
--- full-screen, a chunk on the code screen.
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
  if b.level == 'overview' and (item.kind == 'chunk' or item.kind == 'gfile') then
    -- a chunk row, or a file's first chunk, on the code screen; K comes back here
    local it = item.kind == 'gfile' and item.first or item
    local ch = it.chunk
    b.sec_idx = it.si
    b.goal_key = item.key
    stops.open_code(ch.file, ch.lines and ch.lines[1] or 1, ch.lines and ch.lines[2] or nil, ch.label, stops.index(it.key))
    return
  end
  if b.level == 'overview' then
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
  if item.kind == 'chunk' then
    local ch = item.chunk
    stops.open_code(ch.file, ch.lines and ch.lines[1] or 1, ch.lines and ch.lines[2] or nil, ch.label, stops.index(item.key))
  elseif item.kind == 'group' then
    if rdoc.is_prose_group(item.group) then
      b.prose_return = 'section'
      b.prose_group = item.group
      b.level = 'prose'
      b.shown_key = nil
      screen.redraw(true, false)
    elseif item.group.chunks[1] then
      local ch = item.group.chunks[1]
      local key = ('chunk:%s:%d:%s'):format(item.group.id, 1, ch.file)
      stops.open_code(ch.file, ch.lines and ch.lines[1] or 1, ch.lines and ch.lines[2] or nil, ch.label, stops.index(key))
    end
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
  local _, anchor = inline.target_at(st.rwin.pane, st.rbuf.pane)
  if anchor and anchor.file then
    local s = anchor.lines and anchor.lines[1] or 1
    local e = anchor.lines and (anchor.lines[2] or s) or s
    stops.open_code(anchor.file, e or s)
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
    b.level = 'overview'
    b.tab = 'changes'
    b.pane_mode = 'Explain'
    screen.redraw(true, false)
  end
end

--- `L` `H`: the next or previous thread, section or tab, for the level the review is at.
---@param d integer
function M.step_section(d)
  local b = st.review
  if not (b and b.doc) then
    return
  end
  if b.level == 'thread' then
    local list = active.threads()
    if #list == 0 then
      return
    end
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
    else
      b.level = 'section'
      b.pane_mode = 'Explain'
    end
    b.shown_key = nil
    screen.redraw(true, false)
    return
  end
  if b.level == 'overview' then
    -- Tree | Changes | Threads
    if b.tab == 'changes' and d < 0 then
      M.show_tree()
    elseif b.tab == 'changes' then
      M.set_tab 'threads'
    elseif d < 0 then
      M.set_tab 'changes'
    end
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

--- What the cursor is on, as a place in your code: for `gf`, and for the tree's row.
---@return seam.Place|nil
function M.subject_place()
  local b = st.review
  if not b then
    return nil
  end
  if screen.in_pane() then
    local ref = refs.at(st.rwin.pane, st.rbuf.pane)
    if ref and ref.targets and ref.targets[1] and ref.targets[1].path then
      local t = ref.targets[1]
      return { path = t.path, line = t.line or 1, name = t.name }
    end
    local _, anchor = inline.target_at(st.rwin.pane, st.rbuf.pane)
    if anchor and anchor.file then
      return { path = anchor.file, line = (anchor.lines and anchor.lines[1]) or 1 }
    end
  end
  local item = screen.item()
  if item and item.kind == 'thread_item' and item.thread and item.thread.file then
    local s = rdoc.thread_range(item.thread)
    return { path = item.thread.file, line = s or 1 }
  elseif item and item.kind == 'chunk' then
    return { path = item.chunk.file, line = item.chunk.lines and item.chunk.lines[1] or 1 }
  elseif item and item.kind == 'gfile' then
    return { path = item.file, line = 1 }
  elseif item and item.kind == 'group' and item.group.chunks and item.group.chunks[1] then
    local c = item.group.chunks[1]
    return { path = c.file, line = c.lines and c.lines[1] or 1 }
  elseif item and item.kind == 'section' then
    local chunks = rdoc.section_chunks(item.sec)
    if chunks[1] then
      return { path = chunks[1].chunk.file, line = chunks[1].chunk.lines and chunks[1].chunk.lines[1] or 1 }
    end
  end
  return nil
end

--- `gt`: the tree, on the row of what the cursor is on.
function M.reveal_in_tree()
  local b = st.review
  if not b then
    S().show()
    return
  end
  local m = index.model()
  if not screen.in_pane() then
    local item = screen.item()
    if item and item.kind == 'chunk' and item.chunk and item.chunk.file then
      local ch = item.chunk
      local orow = rindex.row(m, ch.file, ch.lines and ch.lines[1] or 1, ch.lines and ch.lines[2] or nil, ch.label)
      S().show(orow.kind == 'fn' and orow.id or ch.file)
      return
    elseif item and item.kind == 'group' and item.group and item.group.chunks and item.group.chunks[1] then
      local ch = item.group.chunks[1]
      local orow = rindex.row(m, ch.file, ch.lines and ch.lines[1] or 1, ch.lines and ch.lines[2] or nil, ch.label)
      S().show(orow.kind == 'fn' and orow.id or ch.file)
      return
    elseif item and item.kind == 'gfile' then
      S().show(item.file)
      return
    end
  end
  local place = M.subject_place()
  if place and place.path then
    local orow = rindex.row(m, place.path, place.line or 1)
    S().show(orow.kind == 'fn' and orow.id or place.path)
    return
  end
  S().show()
end
-- The Tree tab is the tree, on the row of what the cursor is on, its pane drawn now
function M.show_tree()
  -- a goal is lit in the tree only when `]g` lit one: from a thread it is then the thread's
  local b = st.review
  local th = lit.sel()
    and b
    and b.doc
    and (b.level == 'thread' or (b.level == 'overview' and b.tab == 'threads'))
    and b.thread_id
    and rdoc.thread_by_id(b.doc, b.thread_id)
  local clear = false
  if th then
    clear = true
    for si, sec in ipairs(b.doc.sections) do
      if th.section and sec.id == th.section then
        b.sec_idx, clear = si, false
      end
    end
  end
  M.reveal_in_tree()
  if clear then
    lit.clear()
    pcall(function()
      require('seam.screen_tree').redraw(true)
    end)
  end
  pcall(function()
    require('seam.pane').flush()
  end)
end

--- From the tree, the review's Changes or Threads tab, the cursor on the first chunk (or
--- thread) of the tree's row `x` when there is one, else where that tab was left.
---@param tab 'changes'|'threads'
---@param x table|nil the tree's row
function M.show_tab(tab, x)
  local b = st.review
  if not (b and b.doc) then
    return picker.open()
  end
  screen.init()
  local path, s, e, dir
  if x and x.kind == 'fn' then
    local n = index.model().graph.nodes[x.id]
    if n then
      path, s, e = n.path, n.line or 1, n.end_line or n.line or 1
    end
  elseif x and x.kind == 'type' then
    path, s, e = x.path, x.line, x.end_line or x.line
  elseif x and x.kind == 'dir' and x.item then
    dir = require('seam.outline').full(x.item) .. '/'
  elseif x and x.path then
    path = x.path
  end
  if tab == 'changes' then
    local function score(sp)
      local ch = sp.chunk
      if dir then
        return ch.file:sub(1, #dir) == dir and 1 or 0
      elseif not (path and ch.file == path) then
        return 0
      elseif s and ch.lines and (ch.lines[2] or ch.lines[1]) >= s and ch.lines[1] <= e then
        return 2
      end
      return 1
    end
    local best, best_n, cur_n = nil, 0, 0
    for _, sp in ipairs(stops.list()) do
      local n = score(sp)
      if sp.key == b.goal_key or (b.goal_key == 'gf:' .. sp.sec.id .. ':' .. sp.chunk.file) then
        cur_n = math.max(cur_n, n)
      end
      if n > best_n then
        best, best_n = sp, n
      end
    end
    -- the row left stays when it is as good a match as any
    if best and best_n > cur_n then
      b.sec_idx = best.si
      b.goal_key = best.key
      if b.goal_folds then
        b.goal_folds[best.sec.id] = nil
      end
    end
  elseif path then
    for _, th in ipairs(active.threads()) do
      if th.file == path then
        b.thread_id = th.id
        break
      end
    end
  end
  b.level = 'overview'
  b.tab = tab
  b.shown_key = nil
  screen.show()
  if screen.valid() and st.rwin.left and api.nvim_win_is_valid(st.rwin.left) then
    api.nvim_set_current_win(st.rwin.left)
  end
end

return M
