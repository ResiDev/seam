-- The goal lit on the tree: one goal of the active review (and one claim of it) chosen with
-- `]g` `]G`, its rows lit and the rest dim, and why a row changed, said in the pane's head.
-- st.goal = { n, g, only, path }.
local outline = require 'seam.outline'
local rindex = require 'seam.review.index'
local st = require 'seam.state'
local M = {}

--- The selection, when it is of the active review.
function M.sel()
  local g = st.goal
  local doc = st.review and st.review.doc
  if g and g.n and doc and g.path == doc._path then
    return g
  end
end

function M.select(n, g)
  local doc = st.review and st.review.doc
  local was = M.sel()
  st.goal = { n = n, g = g, only = was and was.only or nil, path = doc and doc._path }
end

function M.clear()
  st.goal = nil
end

--- Is any of `es` in the goal (and claim) selected?
function M.on(es)
  local g = M.sel()
  if not (g and es) then
    return false
  end
  for _, en in ipairs(es) do
    if en.n == g.n and (not g.g or en.g == g.g) then
      return true
    end
  end
  return false
end

--- Is any of `es` in the goal selected, whichever its claim?
function M.within(es)
  local g = M.sel()
  if not (g and es) then
    return false
  end
  for _, en in ipairs(es) do
    if en.n == g.n then
      return true
    end
  end
  return false
end

--- Open the folders and files down to the rows of the selection; the cursor stays.
function M.open(m, o)
  local G, s = rindex.active(m), M.sel()
  if not (G and s and o and G.goals[s.n]) then
    return
  end
  local cur = o.cursor
  o.order = 'tree'
  for _, grp in ipairs(G.goals[s.n].groups) do
    if not s.g or s.g == grp.g then
      for _, en in ipairs(grp.entries) do
        local hit = false
        -- a whole file is its own row: its functions are not each opened to
        for _, n in ipairs(en.whole and {} or outline.functions(m, en.file)) do
          if (n.end_line or n.line) >= en.s and n.line <= en.e then
            hit = outline.reveal(m, o, n.id) or hit
          end
        end
        if not hit then
          outline.reveal(m, o, en.file)
        end
      end
    end
  end
  o.cursor = cur
end

--- Select the goal of review section `si`, when it has chunks.
function M.from_section(m, si)
  local G = rindex.active(m)
  for _, goal in ipairs(G and G.goals or {}) do
    if goal.si == si then
      M.select(goal.n, nil)
      return true
    end
  end
  return false
end

--- Why row `x` changed, as pieces { text, hl } cut to `room` columns.
function M.why(G, m, x, room)
  local es = rindex.chunks(G, m, x)
  local out = {}
  local function add(s, hl)
    local w = vim.api.nvim_strwidth(s)
    if room <= 1 then
      return
    end
    if w > room then
      s = require('seam.cut').first(s, room - 1) .. '…'
      w = room
    end
    room = room - w
    out[#out + 1] = { s, hl }
  end
  if not es then
    if x and x.sign then
      add(' ·  changed, in no goal of this review', 'SeamLabel')
    end
    return out
  end
  local sel = M.sel()
  local seen, goals = {}, {}
  for _, en in ipairs(es) do
    if not seen[en.n] then
      seen[en.n] = { n = en.n, title = en.goal, claims = {}, has = {} }
      goals[#goals + 1] = seen[en.n]
    end
    local gl = seen[en.n]
    if not gl.has[en.g] then
      gl.has[en.g] = true
      gl.claims[#gl.claims + 1] = en
    end
  end
  table.sort(goals, function(a, b)
    return a.n < b.n
  end)
  local dir = x.kind == 'dir'
  for i, gl in ipairs(goals) do
    if i > 1 then
      add('   ', nil)
    end
    local on = sel and sel.n == gl.n
    add(' ' .. gl.n .. ' ', on and 'SeamGoalNum' or 'SeamGoalNumOff')
    -- a folder: its goals; a file or function: the goal, then its claims
    if dir or #goals > 1 then
      add(#gl.title > 44 and (vim.fn.strcharpart(gl.title, 0, 43) .. '…') or gl.title, on and 'SeamBold' or 'SeamText')
    else
      add(gl.title, 'SeamLabel')
      for j, en in ipairs(gl.claims) do
        add(j == 1 and '  ›  ' or '  ·  ', 'SeamLabel')
        add(en.title, (sel and sel.g and sel.g ~= en.g) and 'SeamText' or 'SeamBold')
      end
    end
  end
  return out
end

return M
