-- More or less of a type, as the TypeScript server tells it: on the code
-- screen `+` on a name takes the server's hover of it a level further in,
-- the types it names spelled out, and `-` a level back, as an editor's
-- expandable hover does. The pane's Types leads with what it said, over
-- what seam shows of the name as ever. A level is the name's, every place
-- it is written, for as long as seam is open; the server is asked only
-- past none (seam.lookup's M.told).
local code = require 'seam.code'
local draw = require 'seam.draw'
local lookup = require 'seam.lookup'
local st = require 'seam.state'
local M = {}

-- the levels opened, by the pane's row key: `{ n, at, tab }`, how many,
-- where the name was first asked at, and the tab the pane was on before
local levels, root = {}, nil

local function all()
  if root ~= st.root then
    levels, root = {}, st.root
  end
  return levels
end

-- the name under the code's cursor: the pane's row for it, and where it is written
local function here()
  local c = st.screen == 'code' and st.code
  if not c or c.display ~= 'code' then
    return nil
  end
  local n, e, x = c.n, c.trail[#c.trail], c.subject
  if not (n and e and x and n.line and n.col) or n.kind == 'file' then
    return nil
  end
  return x, { path = e.path, line = n.line, col = n.col }
end

-- what the server said of `e` at its level, never asking
local function said(e)
  return lookup.told(e.at.path, e.at, e.n)
end

--- How many levels in the server tells the pane's row `x`, for the specs.
---@param x seam.ORow|nil
---@return integer
function M.level(x)
  local e = st.screen == 'code' and x and all()[x.key]
  return e and e.n or 0
end

--- What `+` and `-` do on the name under the code's cursor: whether a
--- level further in may say more, and whether one is opened.
---@return boolean more, boolean less
function M.keys()
  local x = here()
  if not x then
    return false, false
  end
  local e = all()[x.key]
  if not e then
    return lookup.available(), false
  end
  local got = said(e)
  return got ~= nil and got ~= false and got.more, true
end

--- `+` (`d` 1) and `-` (`d` -1) on the name under the code's cursor: the
--- server's telling of it a level further in, or a level back, the pane on
--- its Types; back at none, on the tab it was on.
---@param d integer
function M.step(d)
  local x, at = here()
  if not x then
    return
  end
  local T = all()
  local e = T[x.key]
  if d > 0 then
    if not lookup.available() then
      vim.notify('seam: no TypeScript server to ask', vim.log.levels.INFO)
      return
    end
    if e then
      local got = said(e)
      -- still asking, or nothing further in
      if not (got and got.more) then
        return
      end
    else
      e = { n = 0, at = at, tab = st.view.at }
      T[x.key] = e
    end
    e.n = e.n + 1
    st.view.aside, st.view.at = nil, 'Types'
  elseif not e then
    return
  else
    e.n = e.n - 1
    if e.n == 0 then
      T[x.key] = nil
      if st.view.at == 'Types' then
        st.view.at = e.tab
      end
    end
  end
  if st.pane_off then
    require('seam.screen_code').toggle_pane()
  else
    require('seam.pane').redraw()
  end
end

--- What the pane's Types leads with for `x`: what the server says of it at
--- its level, then an empty row; nothing at no level.
---@param x seam.ORow
---@return table[] rows
function M.rows(x)
  local e = st.screen == 'code' and all()[x.key]
  if not e then
    return {}
  end
  local got, asking = lookup.told(e.at.path, e.at, e.n, function()
    -- drawn again when the pane still shows the name
    local pane = require 'seam.pane'
    local x2 = pane.wins() and pane.subject()
    if x2 and x2.key == x.key then
      pane.redraw()
    end
  end)
  if not got then
    local why = asking and 'asking the TypeScript server' or got == false and 'the TypeScript server says nothing of it' or 'no TypeScript server to ask'
    return { draw.row():add(' ' .. why, 'SeamLabel'), draw.row() }
  end
  local head = draw.row():add(' the TypeScript server says, ', 'SeamLabel')
  head:add(e.n == 1 and '1 level in' or (e.n .. ' levels in'), 'SeamTypeBold')
  if not got.more then
    head:add(', all of it', 'SeamLabel')
  end
  local rows = { head }
  for i = 1, #got.lines do
    local r = draw.row()
    r:add ' '
    code.add(r, got.key, i, i == 1 and got.pre or 0)
    rows[#rows + 1] = r
  end
  rows[#rows + 1] = draw.row()
  return rows
end

return M
