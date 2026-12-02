-- A walk: a list of places stepped through on the code screen, `L` the next and `H` the one
-- before, each stop the code around one place, the head saying which of how many, `K` back
-- to where it began. A review's chunks are one (seam.review.stops), the uses of a function,
-- a value or a type another (seam.uses, `gu`). Here what they share: the walk the code
-- screen is on, the step, the head, what the keys say; and starting one over places.
local api = vim.api
local draw = require 'seam.draw'
local index = require 'seam.index'
local st = require 'seam.state'
local M = {}

local trunc = draw.trunc

---@class seam.Walk a list of places stepped through on the code screen
---@field kind 'review'|'uses'
---@field of string what it is a walk of, as the head says it: `uses of useShelf()`, a review's title
---@field badge string|nil a mark before that in the head: a review's `●`
---@field word string a stop in a word, for the status line: `part`, `use`
---@field one string a stop said in full: `part of the review`, `use of useShelf()`
---@field stops seam.WalkStop[]
---@field at integer|nil the stop shown; nil off every one (a review opened on a thread)
---@field depth integer|nil where its stop is on the code screen's trail: a walk started here
---@field under seam.Walk|nil the walk it was started over, on again when it ends
---@field display string|nil the code screen's display when it started, its again when it ends: a stop is code
---@field key string|nil what a walk of uses is of, to know it again
---@field name string|nil a walk of uses: what it is of, `useShelf()`
---@field home string|nil a walk of uses: the file that is declared in
---@field hidden integer|nil a walk of uses: how many more the filter keeps out

---@class seam.WalkStop
---@field place seam.Place the use: its file, its line, `col` and `name` the name on it, and `id` the function it sits in when it sits in one
---@field label string what the stop is called: a chunk's label; the function or value a use sits in, the type declaring it, else its file
---@field dim boolean|nil a test
---@field over { mark: string, text: string, hl: string }[]|nil what it sits under, outermost first, said before it in the head: a review's section and group

---@class seam.WalkSource a kind of walk
---@field walk fun(): seam.Walk|nil the one the code screen is on, nil on none
---@field show fun(w: seam.Walk, i: integer) its stop `i` on the code screen

local function sc()
  return require 'seam.screen_code'
end

local function say(msg)
  api.nvim_echo({ { 'seam: ' .. msg, 'SeamDim' } }, false, {})
end

-- a stop as a place on the code screen's trail: the function the use sits in, else its file
local function entry(m, sp)
  local p = sp.place
  if p.id and m.graph.nodes[p.id] then
    return { kind = 'fn', id = p.id, line = p.line, col = p.col, used = p.name }
  end
  return { kind = 'file', path = p.path, line = p.line, col = p.col, used = p.name }
end

-- the walks started here, kept with the code screen: their stops are fixed when they start
---@type seam.WalkSource
local started = {
  walk = function()
    return st.code and st.code.walk or nil
  end,
  show = function(w, i)
    w.at = i
    sc().stop(entry(index.model(), w.stops[i]), w.depth)
    -- an end said by the step before is no longer where the walk is
    vim.api.nvim_echo({ { '' } }, false, {})
  end,
}

-- the innermost first: a walk started over a review's part steps until `K` ends it
local function sources()
  return { started, require 'seam.review.stops' }
end

--- The walk the code screen is on, and its kind.
---@return seam.Walk|nil, seam.WalkSource|nil
function M.current()
  for _, s in ipairs(sources()) do
    local w = s.walk()
    if w then
      return w, s
    end
  end
end

--- The walk whose stops the pane lists, its Uses tab: one started here.
---@return seam.Walk|nil
function M.listed()
  return st.screen == 'code' and started.walk() or nil
end

--- `L` `H`: `d` stops on, round the ends, said when it goes round. False on no walk.
---@param d integer
---@return boolean
function M.step(d)
  local w, s = M.current()
  if not w then
    return false
  end
  local n = #w.stops
  if n == 0 then
    return true
  end
  local i = w.at and (w.at + d) or (d > 0 and 1 or n)
  if i < 1 or i > n then
    if n == 1 and w.at then
      say('the only ' .. w.one)
      return true
    end
    -- past the last, the first again; before the first, the last
    i = (i - 1) % n + 1
    s.show(w, i)
    say((d > 0 and 'past the last ' or 'before the first ') .. w.one .. (d > 0 and ', the first again' or ', the last'))
    return true
  end
  s.show(w, i)
  return true
end

--- The walk the pane lists on its stop `i`.
---@param i integer
function M.go(i)
  local w = M.listed()
  if w and w.stops[i] then
    started.show(w, i)
  end
end

--- Where the code screen is on its walk, on the head `r`:
--- `● title  ›  §2 section  ›  1. group  ›  chunk   3/12`, `uses of save()  ›  run()   2/5`.
---@param r table
---@param w seam.Walk
---@param width integer
function M.head(r, w, width)
  r:add('   │   ', 'SeamSep')
  r:add(w.badge, 'SeamTitle')
  r:add(w.of, 'SeamText')
  local sp = w.at and w.stops[w.at]
  if not sp then
    r:add(('   %d %ss'):format(#w.stops, w.word), 'SeamDim')
    r:add('   L first', 'SeamDim')
    return
  end
  local over = sp.over or {}
  local room = math.max(16, math.floor((width - r.w - 24) / (#over + 1)))
  for _, o in ipairs(over) do
    r:add('  ›  ', 'SeamSep')
    r:add(o.mark, 'SeamTitle')
    r:add(trunc(o.text, room), o.hl)
  end
  r:add('  ›  ', 'SeamSep')
  r:add(trunc(sp.label, room), 'SeamName')
  r:add(('   %d/%d'):format(w.at, #w.stops), 'SeamRange')
end

--- `K` took places off the trail: a walk whose stop went with them is over, the one it was
--- started over on again.
function M.trim()
  local c = st.code
  while c and c.walk and #c.trail < c.walk.depth do
    c.display = c.walk.display or c.display
    c.walk = c.walk.under
  end
  if c and not c.walk and st.view and st.view.aside == 'Uses' then
    st.view.aside = nil
  end
end

--- Start `w` on the stop at `at`, else its first: from the tree, the code screen on it and
--- `K` back to the tree; on the code screen, its stop on top of the trail, `K` back to the
--- very name. The pane lists its stops.
---@param w seam.Walk
---@param at? { path: string, line: integer, col: integer } where the cursor is, when it may be on a stop
function M.start(w, at)
  local hit
  for k, sp in ipairs(w.stops) do
    local p = sp.place
    if at and p.path == at.path and p.line == at.line and p.col == at.col then
      hit = k
    end
  end
  st.view.aside = 'Uses'
  local c = st.screen == 'code' and st.code
  local on = c and c.walk
  local i = hit or 1
  -- on a stop of the same walk: that walk goes on
  if on and on.key == w.key and #c.trail == on.depth then
    return started.show(on, hit or on.at)
  elseif c and #c.trail > 0 then
    w.under, w.depth, w.display, c.walk = on, #c.trail + 1, c.display, w
    return started.show(w, i)
  end
  w.depth, w.at, w.display = 1, i, st.code and st.code.display or nil
  sc().open(entry(index.model(), w.stops[i]), { walk = w })
end

--- `gu`: walk the uses of `x`, a function, a value or a type; nothing uses it, said.
---@param x seam.Used|nil
---@param at? { path: string, line: integer, col: integer } where the cursor is in the code
function M.uses(x, at)
  local m = index.model()
  local written = require 'seam.written'
  local w = x and m and m.graph and require('seam.uses').walk(m, x, { named = written.named, holder = written.holder })
  if not w then
    return say 'gu walks the uses of a function, a value or a type'
  elseif #w.stops == 0 then
    return say('nothing uses ' .. w.name .. (w.hidden > 0 and (', the filter hides ' .. w.hidden) or ''))
  end
  M.start(w, at)
end

return M
