-- Seam's own pane beside a thread read full-screen: `gp`, off until asked for, then for every
-- thread opened while seam is open. As beside the code, it is on the name under the cursor in
-- the thread's lines of code, or on the code a reference in its prose names; on a line of code
-- with no name, on the function the line sits in; anywhere else, on the function the thread is
-- anchored in, its file where it sits in none. A general thread with the cursor on no code
-- leaves it empty. Its windows are seam.review.screen's, its drawing and keys seam.pane's.
local api = vim.api
local code = require 'seam.code'
local draw = require 'seam.draw'
local index = require 'seam.index'
local rdoc = require 'seam.review.doc'
local st = require 'seam.state'
local M = {}

-- what the pane is on, its key, and the line of code it is there for: the pane scrolled to it
local shown, subject, line_at

local function screen()
  return require 'seam.review.screen'
end

--- Is the pane there?
---@return boolean
function M.on()
  return st.screen == 'review' and st.rwin ~= nil and st.rwin.mode == 'side' and screen().valid()
end

-- the function line `line` of `path` sits in, else the file; and that line, to scroll to
local function place_row(m, path, line)
  local node = m.graph and require('seam.here').enclosing(m.graph, path, line)
  local at = { path = path, line = line }
  if node then
    return { kind = 'fn', id = node.id, path = node.path, key = 'f:' .. node.path .. '\n' .. node.id }, at
  end
  return { kind = 'file', path = path, key = 'f:' .. path }, at
end

-- what the pane is on for the thread's cursor
local function under()
  local m = index.model()
  if not m then
    return nil
  end
  local win, buf = st.rwin.pane, st.rbuf.pane
  local cur = api.nvim_win_get_cursor(win)
  local meta = draw.meta(buf, cur[1])
  local sc = require 'seam.screen_code'
  if meta.kind == 'code' and meta.at and meta.lnum then
    -- the name under the cursor, else the nearest on its line
    for _, c in ipairs(code.spans(buf, cur[1] - 1)) do
      if type(c[3]) == 'number' then
        local col = cur[2] < c[4] and -1 or (c[3] + math.min(cur[2] - c[4], c[5]))
        local n = require('seam.names').near(m, meta.at.path, meta.lnum, col)
        if n then
          return sc.name_row(m, { path = meta.at.path }, n)
        end
        break
      end
    end
    return place_row(m, meta.at.path, meta.lnum)
  end
  for _, rf in ipairs(meta.refs or {}) do
    if cur[2] >= rf.s and cur[2] < rf.e then
      local x = sc.ref_row(m, rf)
      if x then
        return x
      end
    end
  end
  if meta.at and meta.at.path and (meta.kind == 'chunk_head' or meta.kind == 'msg_chunk_fold') then
    return place_row(m, meta.at.path, meta.at.line or 1)
  end
  local b = st.review
  local th = b and b.thread_id and rdoc.thread_by_id(b.doc, b.thread_id) or nil
  if th and th.file then
    return place_row(m, th.file, rdoc.thread_range(th) or 1)
  end
end

--- The cursor moved in the thread: the pane for what it is on now, drawn once it rests.
function M.moved()
  if not M.on() or st.drawing or api.nvim_get_current_win() ~= st.rwin.pane then
    return
  end
  local x, at = under()
  local key = x and (x.key .. (x.note or '')) or ''
  if key ~= shown then
    shown, subject, line_at = key, x, at
    require('seam.pane').follow(x)
  end
end

--- The pane was drawn for a new subject: scrolled to the line of code it is there for, a few
--- lines of what is over it kept in view.
---@param win integer the pane's window
function M.placed(win)
  local at = line_at
  if not (at and api.nvim_win_is_valid(win)) then
    return
  end
  local buf = api.nvim_win_get_buf(win)
  for i = 1, api.nvim_buf_line_count(buf) do
    local meta = draw.meta(buf, i)
    if meta.kind == 'code' and meta.lnum == at.line then
      api.nvim_win_set_cursor(win, { i, 0 })
      api.nvim_win_call(win, function()
        vim.fn.winrestview { topline = math.max(1, i - 6) }
      end)
      return
    end
  end
end

--- The thread was drawn again: the pane for where its cursor is, whatever it showed.
function M.again()
  if not M.on() then
    return
  end
  shown = nil
  if api.nvim_get_current_win() == st.rwin.pane then
    M.moved()
  else
    require('seam.pane').show(subject, true)
  end
end

--- What the pane shows, for seam.pane.
---@return seam.ORow|nil
function M.subject()
  return subject
end

--- `gp`: the pane beside the thread, or gone again. On the Threads tab, the thread under the
--- cursor read full-screen with it.
function M.toggle()
  local b = st.review
  if not (b and b.doc and screen().valid()) then
    return
  end
  if b.level == 'overview' and b.tab == 'threads' and b.thread_id then
    st.thread_pane = true
    return require('seam.review.nav').open_thread(b.thread_id)
  elseif b.level ~= 'thread' then
    vim.notify('seam: gp is the pane beside a thread, 3 lists them', vim.log.levels.INFO)
    return
  end
  st.thread_pane = not st.thread_pane
  local view = api.nvim_win_call(st.rwin.pane, vim.fn.winsaveview)
  require('seam.pane').cancel()
  shown, subject = nil, nil
  screen().layout()
  screen().redraw(true, false)
  if screen().valid() then
    api.nvim_win_call(st.rwin.pane, function()
      vim.fn.winrestview(view)
    end)
    M.again()
    require('seam.screen').paint()
  end
end

--- `<Esc>` in the pane: back to the thread.
function M.leave_pane()
  if screen().valid() then
    api.nvim_set_current_win(st.rwin.pane)
  end
end

--- `gu` in the pane: the walk is the code screen's.
function M.uses()
  vim.notify('seam: gu walks the uses from the code screen, J goes there', vim.log.levels.INFO)
end

--- Every key in the pane, for `?`.
---@return seam.KeyGroup[]
function M.all_keys()
  return require('seam.pane').all_keys 'thread'
end

return M
