-- The Tests tab's keys in the pane, those of the tree: l opens the test
-- under the cursor, its code or its diff under its titles; h closes the one
-- the cursor is in; za either; + opens every test, - closes them all, on
-- every row.
local api = vim.api
local draw = require 'seam.draw'
local st = require 'seam.state'
local tests = require 'seam.views.tests'
local M = {}

-- the pane's window and the meta of the row under its cursor, nil when it shows another view
local function under()
  local pane = require 'seam.pane'
  local w = pane.wins()
  local v = w and require('seam.views').shown(pane.subject(), st.view)
  if not (v and v.name == 'Tests') then
    return nil
  end
  return w.pane, draw.meta(api.nvim_win_get_buf(w.pane), api.nvim_win_get_cursor(w.pane)[1])
end

-- drawn again, the cursor on the test's titles and as much under them in
-- the window as it holds
local function drawn_at(win, key)
  require('seam.pane').redraw()
  if not key then
    return
  end
  local buf = api.nvim_win_get_buf(win)
  local first, last
  for l = 1, api.nvim_buf_line_count(buf) do
    if draw.meta(buf, l).test == key then
      first, last = first or l, l
    end
  end
  if not first then
    return
  end
  api.nvim_win_call(win, function()
    api.nvim_win_set_cursor(win, { first, 0 })
    local top = math.min(first, last - api.nvim_win_get_height(win) + 1)
    if top > vim.fn.line 'w0' then
      vim.fn.winrestview { topline = top }
    end
  end)
  draw.cursor_line(win)
end

local ALL = { ['-'] = false, zm = false, zM = false, ['+'] = true, zr = true, zR = true }

--- A key of the pane on the Tests tab: true when it acted.
---@param k string
---@return boolean
function M.key(k)
  local win, meta = under()
  if not win then
    return false
  end
  local kept, key = tests.kept(), meta.test
  local open = key and tests.is_open(key)
  if ALL[k] ~= nil then
    kept.all, kept.open = ALL[k], {}
  elseif key and (k == 'za' or (k == 'l' and not open) or (k == 'h' and open)) then
    kept.open[key] = not open
  else
    return false
  end
  drawn_at(win, key)
  return true
end

--- Those that act where the pane's cursor is, for the status line.
---@return (string|string[])[]
function M.hints()
  local win, meta = under()
  if not win then
    return {}
  end
  local out = { { '- +', 'fold all' } }
  if meta.test then
    table.insert(out, 1, tests.is_open(meta.test) and { 'h', 'close' } or { 'l', 'open' })
  end
  return out
end

return M
