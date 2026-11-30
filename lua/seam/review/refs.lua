-- A `backticked` reference in a review's prose: the one under the cursor, followed to the code
-- it names (a float to choose when it names several), and the cursor moved from one to the next.
local api = vim.api
local draw = require 'seam.draw'
local rdoc = require 'seam.review.doc'
local screen = require 'seam.review.screen'
local st = require 'seam.state'
local stops = require 'seam.review.stops'
local M = {}

local row, trunc = draw.row, draw.trunc

-- Find the backticked prose reference under (or nearest to) the cursor on its line.
-- Returns `ref, exact` where `exact` is true when cursor col sits inside `[ref.s, ref.e)`.
function M.at(win, buf)
  if not (win and api.nvim_win_is_valid(win) and buf and api.nvim_buf_is_valid(buf)) then
    return nil, false
  end
  local cur = api.nvim_win_get_cursor(win)
  local refs = draw.meta(buf, cur[1]).refs
  if not (refs and #refs > 0) then
    return nil, false
  end
  local col = cur[2]
  local best, best_d = nil, math.huge
  for _, rf in ipairs(refs) do
    if col >= rf.s and col < rf.e then
      return rf, true
    end
    local d = col < rf.s and (rf.s - col) or (col - (rf.e - 1))
    if d < best_d then
      best, best_d = rf, d
    end
  end
  return best, false
end

local function open_ref_target(t)
  if not t then
    return
  end
  local b = st.review
  if screen.valid() then
    b.return_pane = screen.in_pane()
    b.return_pane_view = api.nvim_win_call(st.rwin.pane, vim.fn.winsaveview)
  end
  local sc = require 'seam.screen_code'
  if t.kind == 'fn' and t.id then
    sc.open({ kind = 'fn', id = t.id, line = t.line or 1 }, { from = 'review' })
  elseif t.kind == 'type' and t.decl then
    sc.open(sc.type_at(t.decl), { from = 'review' })
  elseif t.path then
    stops.open_code(t.path, t.line or 1)
  end
end

-- Follow a resolved prose reference: jump immediately if unique, else pop a 1-key picker.
function M.follow(ref)
  if not (ref and ref.targets and #ref.targets > 0) then
    return false
  end
  if #ref.targets == 1 then
    open_ref_target(ref.targets[1])
    return true
  end
  local back_win = api.nvim_get_current_win()
  local targets = ref.targets
  local rows, max_w = {}, 34
  for i, t in ipairs(targets) do
    local key = i <= 9 and tostring(i) or ' '
    local r = row()
    r:add(' ' .. key .. ' ', 'SeamKey')
    local lbl = t.name and (t.kind == 'type' and t.name or (t.node_kind == 'value' and t.name or (t.name .. '()'))) or rdoc.basename(t.path)
    r:add(' ' .. lbl .. '  ', t.kind == 'type' and 'SeamType' or 'SeamBold')
    local loc = (t.path or '') .. (t.line and t.line > 1 and (':' .. t.line) or '')
    r:add(loc, 'SeamPath')
    r:add ' '
    rows[#rows + 1] = r
    max_w = math.max(max_w, r.w)
  end
  local pbuf = draw.scratch 'ref-picker'
  draw.put(pbuf, rows)
  local pw = math.min(max_w + 2, math.max(44, vim.o.columns - 8))
  local ph = math.min(#rows, 12)
  local pwin = api.nvim_open_win(pbuf, true, {
    relative = 'cursor',
    row = 1,
    col = 0,
    width = pw,
    height = ph,
    style = 'minimal',
    border = 'rounded',
    title = ' Jump to `' .. trunc(ref.text or '', 32) .. '` ',
    title_pos = 'left',
    footer = ' 1-9 / <CR> open · <Esc> cancel ',
    footer_pos = 'right',
    zindex = 120,
  })
  vim.wo[pwin].cursorline = true
  vim.wo[pwin].winhighlight = 'NormalFloat:Normal,FloatBorder:SeamSep,FloatTitle:SeamTitle'

  local closed = false
  local function close_picker(restore)
    if closed then
      return
    end
    closed = true
    if api.nvim_win_is_valid(pwin) then
      api.nvim_win_close(pwin, true)
    end
    if api.nvim_buf_is_valid(pbuf) then
      pcall(api.nvim_buf_delete, pbuf, { force = true })
    end
    if restore and api.nvim_win_is_valid(back_win) then
      api.nvim_set_current_win(back_win)
    end
  end
  local function choose(idx)
    local t = targets[idx]
    close_picker(false)
    if t then
      open_ref_target(t)
    end
  end

  local po = { buffer = pbuf, nowait = true, silent = true }
  for i = 1, math.min(9, #targets) do
    vim.keymap.set('n', tostring(i), function()
      choose(i)
    end, po)
  end
  vim.keymap.set('n', '<CR>', function()
    choose(api.nvim_win_get_cursor(pwin)[1])
  end, po)
  vim.keymap.set('n', '<Esc>', function()
    close_picker(true)
  end, po)
  vim.keymap.set('n', 'q', function()
    close_picker(true)
  end, po)
  api.nvim_create_autocmd('BufLeave', {
    buffer = pbuf,
    once = true,
    callback = function()
      close_picker(false)
    end,
  })
  return true
end

-- Jump cursor in the pane to the next or previous underlined prose reference (`]r` / `[r`).
function M.jump(dir)
  if not screen.valid() then
    return
  end
  local buf, win = st.rbuf.pane, st.rwin.pane
  local cur = api.nvim_win_get_cursor(win)
  local stops = {}
  for i = 1, api.nvim_buf_line_count(buf) do
    for _, rf in ipairs(draw.meta(buf, i).refs or {}) do
      stops[#stops + 1] = { i, rf.s }
    end
  end
  if #stops == 0 then
    return
  end
  local pick
  if dir > 0 then
    for _, s in ipairs(stops) do
      if s[1] > cur[1] or (s[1] == cur[1] and s[2] > cur[2]) then
        pick = s
        break
      end
    end
    pick = pick or stops[1]
  else
    for k = #stops, 1, -1 do
      local s = stops[k]
      if s[1] < cur[1] or (s[1] == cur[1] and s[2] < cur[2]) then
        pick = s
        break
      end
    end
    pick = pick or stops[#stops]
  end
  api.nvim_win_set_cursor(win, pick)
  vim.cmd 'redrawstatus'
end

return M
