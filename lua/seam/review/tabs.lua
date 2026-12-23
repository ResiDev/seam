-- The two arrangements a review adds to the left column (seam.arrange): Changes and Threads.
-- What the cursor is on in either, in the list or in the pane, as a place; and each shown on
-- its best row for a place that came from elsewhere, else on the row it was left on.
local api = vim.api
local active = require 'seam.review.active'
local index = require 'seam.index'
local inline = require 'seam.review.inline'
local rdoc = require 'seam.review.doc'
local refs = require 'seam.review.refs'
local rindex = require 'seam.review.index'
local screen = require 'seam.review.screen'
local st = require 'seam.state'
local stops = require 'seam.review.stops'
local M = {}

--- Is Changes the arrangement shown: its list, a section of it, or prose read full-screen?
---@return boolean
function M.changes_shown()
  return st.screen == 'review' and not active.on_thread()
end

--- Is Threads the arrangement shown: its list, or a thread read full-screen?
---@return boolean
function M.threads_shown()
  return st.screen == 'review' and active.on_thread()
end

-- a line of a file, with the function it sits in
local function line_place(path, line)
  local orow = rindex.row(index.model(), path, line)
  return { path = path, line = line, id = orow.kind == 'fn' and orow.id or nil }
end

-- a chunk, with the function it changes; with no lines, its file
local function chunk_place(ch, key)
  if rdoc.whole(ch) then
    return { path = ch.file, chunk = key }
  end
  local s, e = rdoc.lines_now(st.root, active.doc(), ch)
  local orow = rindex.row(index.model(), ch.file, s, e, ch.label)
  return { path = ch.file, line = s, end_line = e, id = orow.kind == 'fn' and orow.id or nil, chunk = key }
end

-- the place of a row of the list: a chunk; a group or a section, its first chunk; a thread,
-- the line it is anchored on
local function item_place(item)
  if item.kind == 'chunk' then
    return chunk_place(item.chunk, item.key)
  elseif item.kind == 'data' then
    local at = rdoc.data_place(active.doc(), item.data)
    return at and line_place(at.path, at.line) or nil
  elseif item.kind == 'group' and item.group.chunks and item.group.chunks[1] then
    return chunk_place(item.group.chunks[1])
  elseif item.kind == 'section' then
    local first = rdoc.section_chunks(item.sec)[1]
    if first and rdoc.whole(first.chunk) then
      return { path = first.chunk.file }
    end
    return first and first.chunk.lines and line_place(first.chunk.file, (rdoc.lines_now(st.root, active.doc(), first.chunk))) or nil
  elseif item.kind == 'thread_item' and item.thread and item.thread.file then
    return line_place(item.thread.file, (rdoc.thread_range(item.thread, item.thread.file)) or 1)
  end
end

--- What the cursor is on: in the pane, the code a reference names or the line a thread would
--- be anchored on; else the list's row. On Threads it is of the thread shown, and of its section.
---@return seam.Place|nil
function M.place()
  local b = st.review
  if not (b and b.doc) then
    return nil
  end
  local p
  if screen.in_pane() then
    local ref = refs.at(st.rwin.pane, st.rbuf.pane)
    local t = ref and ref.targets and ref.targets[1]
    if t and t.path then
      p = line_place(t.path, t.line or 1)
      p.name = t.name
    else
      local _, anchor = inline.target_at(st.rwin.pane, st.rbuf.pane)
      if anchor and anchor.file then
        p = line_place(anchor.file, anchor.lines and anchor.lines[1] or 1)
      end
    end
  end
  local item = screen.item()
  p = p or (item and item_place(item)) or {}
  if active.on_thread() then
    local th = b.thread_id and rdoc.thread_by_id(b.doc, b.thread_id)
    if th then
      p.thread, p.section = th.id, th.section
    end
  elseif item and item.sec then
    p.section = item.sec.id
  end
  return p
end

-- the list of `tab`, the cursor in it
local function show(tab)
  local b = st.review
  b.level, b.tab, b.shown_key = 'overview', tab, nil
  if st.screen == 'review' then
    screen.redraw(true, false)
  else
    -- from another screen: its windows first, and the pane as it was left for that screen
    screen.show()
  end
  if screen.valid() and st.rwin.left and api.nvim_win_is_valid(st.rwin.left) then
    api.nvim_set_current_win(st.rwin.left)
  end
end

--- Changes, the cursor on the first chunk in the function, file or folder of `p`: a chunk on
--- its lines before one elsewhere in its file, or a file a group lists. The row it was left on
--- stays when that is as good a match, a group's row for any of its members, or there is no place.
---@param p seam.Place|nil
function M.show_changes(p)
  local b = st.review
  if not (b and b.doc) then
    return
  end
  local dir = p and p.dir and p.dir .. '/'
  local path, s, e = p and p.path, p and p.line, p and (p.end_line or p.line)
  local function score(ch)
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
  -- the row the cursor was left on: a chunk's, or a group's or a section's, which stands for
  -- its first chunk
  local first = {}
  for _, sp in ipairs(stops.list()) do
    local n = score(sp.chunk)
    local over = { 'grp:' .. sp.group.id, 'sec:' .. sp.sec.id }
    for _, k in ipairs(over) do
      if not first[k] then
        first[k] = true
        if k == b.goal_key then
          cur_n = math.max(cur_n, n)
        end
      end
    end
    if sp.key == b.goal_key then
      cur_n = math.max(cur_n, n)
    end
    if n > best_n then
      best, best_n = sp, n
    end
  end
  if best and best_n > cur_n then
    b.sec_idx = best.si
    b.goal_key = best.key
    if b.goal_folds then
      b.goal_folds[best.sec.id] = nil
    end
  end
  show 'changes'
end

--- Threads, the cursor on the first thread in the file of `p`, else on the one it was left on.
---@param p seam.Place|nil
function M.show_threads(p)
  local b = st.review
  if not (b and b.doc) then
    return
  end
  if p and p.path then
    for _, th in ipairs(active.threads()) do
      if th.file == p.path then
        b.thread_id = th.id
        break
      end
    end
  end
  show 'threads'
end

return M
