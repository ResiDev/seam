-- THROWAWAY experiment (rx-folder-lit): the active review's goals on the
-- tree. A goal is a review section with chunks, numbered as the review
-- numbers them; its groups are its claims. st.goal = { n, g, only, path }.
local outline = require 'seam.outline'
local st = require 'seam.state'
local M = {}

local cache

--- The goals of the active review, and its chunks by file and by folder.
function M.data(m)
  local tour = st.batch and st.batch.tour
  if not (tour and tour.sections and m) then
    return nil
  end
  if cache and cache.tour == tour and cache.graph == m.graph then
    return cache
  end
  local G = { tour = tour, graph = m.graph, goals = {}, byfile = {}, bydir = {} }
  for si, sec in ipairs(tour.sections) do
    local goal
    for gi, grp in ipairs(sec.groups or {}) do
      local group
      for ci, ch in ipairs(grp.chunks or {}) do
        if ch.file then
          if not goal then
            goal = { n = #G.goals + 1, si = si, title = sec.title or '?', groups = {} }
            G.goals[goal.n] = goal
          end
          if not group then
            group = { g = #goal.groups + 1, gi = gi, title = grp.title or '?', entries = {} }
            goal.groups[group.g] = group
          end
          local s = ch.lines and ch.lines[1] or 1
          local en = {
            n = goal.n,
            g = group.g,
            si = si,
            file = ch.file,
            s = s,
            e = ch.lines and (ch.lines[2] or s) or math.huge,
            title = group.title,
            goal = goal.title,
            key = ('chunk:%s:%d:%s'):format(grp.id, ci, ch.file),
          }
          table.insert(group.entries, en)
          G.byfile[ch.file] = G.byfile[ch.file] or {}
          table.insert(G.byfile[ch.file], en)
          local dir = ch.file:match '^(.+)/[^/]+$'
          while dir and dir ~= '' do
            G.bydir[dir] = G.bydir[dir] or {}
            table.insert(G.bydir[dir], en)
            dir = dir:match '^(.+)/[^/]+$'
          end
        end
      end
    end
  end
  cache = G
  return G
end

local function over(list, s, e)
  local out = {}
  s = s or 1
  e = e or s
  for _, en in ipairs(list or {}) do
    if en.e >= s and en.s <= e then
      out[#out + 1] = en
    end
  end
  return #out > 0 and out or nil
end

--- The chunks row `x` holds: a folder's, a file's, a function's or type's by its lines.
function M.of(G, m, x)
  if not (G and x) then
    return nil
  end
  if x.kind == 'dir' then
    return x.item and G.bydir[outline.full(x.item)]
  elseif x.kind == 'file' then
    return G.byfile[x.path]
  elseif x.kind == 'type' then
    return over(G.byfile[x.path], x.line, x.end_line)
  elseif x.kind == 'fn' then
    local id = x.id
    if x.key then
      id = x.key:match '^f:[^\n]*\n([^\n]*)$'
    end
    local n = id and m.graph and m.graph.nodes[id]
    return n and over(G.byfile[n.path], n.line, n.end_line)
  end
end

--- The selection, when it is of the active review.
function M.sel()
  local g = st.goal
  local tour = st.batch and st.batch.tour
  if g and g.n and tour and g.path == tour._path then
    return g
  end
end

function M.select(n, g)
  local tour = st.batch and st.batch.tour
  local was = M.sel()
  st.goal = { n = n, g = g, only = was and was.only or nil, path = tour and tour._path }
end

function M.clear()
  st.goal = nil
end

--- Is any of `es` in the goal (and claim) selected?
function M.lit(es)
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

--- The columns the goals take left of the tree: a lane each.
function M.gutter(m)
  local G = M.data(m)
  return G and #G.goals > 0 and (#G.goals + 1) or 0
end

--- Open the folders and files down to the rows of the selection; the cursor stays.
function M.open(m, o)
  local G, s = M.data(m), M.sel()
  if not (G and s and o and G.goals[s.n]) then
    return
  end
  local cur = o.cursor
  o.order = 'tree'
  for _, grp in ipairs(G.goals[s.n].groups) do
    if not s.g or s.g == grp.g then
      for _, en in ipairs(grp.entries) do
        local hit = false
        for _, n in ipairs(outline.functions(m, en.file)) do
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
  local G = M.data(m)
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
  local es = M.of(G, m, x)
  local out = {}
  local function add(s, hl)
    local w = vim.api.nvim_strwidth(s)
    if room <= 1 then
      return
    end
    if w > room then
      s = vim.fn.strcharpart(s, 0, room - 1) .. '…'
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
