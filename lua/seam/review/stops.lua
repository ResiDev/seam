-- The review's chunks as the stops the code screen steps through with `L` `H`, in the order the
-- review reads; the code screen opened on one, and where it is said in its head.
local api = vim.api
local active = require 'seam.review.active'
local draw = require 'seam.draw'
local index = require 'seam.index'
local rdoc = require 'seam.review.doc'
local rindex = require 'seam.review.index'
local screen = require 'seam.review.screen'
local st = require 'seam.state'
local M = {}

local trunc = draw.trunc

--- The code screen on `path` at `line`, on the function those lines sit in when there is one;
--- `K` there comes back to the review as it is now.
---@param path string|nil
---@param line integer|nil
---@param end_line integer|nil
---@param label string|nil the chunk's, which may name the function
---@param stop integer|nil the stop it is, for `L` `H`
function M.open_code(path, line, end_line, label, stop)
  if not path then
    return
  end
  local b = st.review
  if screen.valid() then
    b.return_pane = screen.in_pane()
    b.return_pane_view = api.nvim_win_call(st.rwin.pane, vim.fn.winsaveview)
  end
  local m = index.model()
  local orow = rindex.row(m, path, line or 1, end_line, label)
  local sc = require 'seam.screen_code'
  if orow.kind == 'fn' then
    local node = m and m.graph and m.graph.nodes[orow.id]
    local target_line = nil
    if line and node then
      local ns, ne = node.line or 1, node.end_line or node.line or 1
      if line >= ns and line <= ne then
        target_line = line
      end
    end
    sc.open({ kind = 'fn', id = orow.id, line = target_line }, { from = 'review', stop = stop })
  else
    sc.open({ kind = 'file', path = path, line = line or 1 }, { from = 'review', stop = stop })
  end
end

---------------------------------------------------------------- the review's stops, for the code screen

---@class seam.ReviewStop one chunk of the review, in the order it is read
---@field si integer its section
---@field code_gi integer its group's number among the section's code groups
---@field sec table
---@field group table
---@field chunk table
---@field key string its row's key on the section's list

--- The active review's chunks in reading order: section by section, each
--- code group's chunks in turn; prose sections and groups have none.
---@return seam.ReviewStop[]
function M.list()
  local doc = active.doc()
  local out = {}
  for si, sec in ipairs(doc and doc.sections or {}) do
    local code_gi = 0
    for gi, grp in ipairs(sec.groups or {}) do
      if not rdoc.is_prose_group(grp) then
        code_gi = code_gi + 1
        for ci, ch in ipairs(grp.chunks or {}) do
          if ch.file then
            out[#out + 1] = {
              si = si,
              code_gi = code_gi,
              sec = sec,
              group = grp,
              chunk = ch,
              key = ('chunk:%s:%d:%s'):format(grp.id, ci, ch.file),
            }
          end
        end
      end
    end
  end
  return out
end

--- The stop of the chunk with the list row's `key`.
---@param key string
---@return integer|nil
function M.index(key)
  for i, sp in ipairs(M.list()) do
    if sp.key == key then
      return i
    end
  end
end

--- The stop the code screen is on: the one it was opened on, else the
--- first chunk of `path` holding `line`, else the first of `path`.
---@param path string|nil
---@param line integer|nil
---@return integer|nil
function M.at(path, line)
  local first
  for i, sp in ipairs(M.list()) do
    local ch = sp.chunk
    if ch.file == path then
      local a = ch.lines and ch.lines[1] or 1
      local z = ch.lines and (ch.lines[2] or a) or math.huge
      if line and line >= a and line <= z then
        return i
      end
      first = first or i
    end
  end
  return first
end

--- Open stop `i` on the code screen, the review's section list left on it
--- for `K`.
---@param i integer
function M.open(i)
  local sp = M.list()[i]
  local b = st.review
  if not (sp and b) then
    return
  end
  b.sec_idx = sp.si
  if b.level == 'overview' then
    -- K comes back to the Changes tab on this chunk's row
    b.tab = 'changes'
    b.goal_key = sp.key
    if b.goal_folds then
      b.goal_folds[sp.sec.id] = nil
    end
  else
    b.level = 'section'
  end
  b.pane_mode = 'Explain'
  b.want_key = sp.key
  b.shown_key = nil
  local ch = sp.chunk
  M.open_code(ch.file, ch.lines and ch.lines[1] or 1, ch.lines and ch.lines[2] or nil, ch.label, i)
end

--- `L` `H` on the code screen in a review: the next or previous stop.
---@param d integer
---@param from integer|nil the stop the code screen is on
function M.step(d, from)
  local n = #M.list()
  if n == 0 then
    return
  end
  local i = from and (from + d) or (d > 0 and 1 or n)
  if i < 1 or i > n then
    vim.api.nvim_echo({ { d > 0 and 'seam: the last part of the review' or 'seam: the first part of the review', 'SeamDim' } }, false, {})
    return
  end
  M.open(i)
end

--- Where the code screen is in the review, on the head `r`:
--- `● title  ›  § 2 section  ›  1. group  ›  chunk   3/12`.
---@param r table
---@param i integer|nil the stop
---@param width integer
function M.head(r, i, width)
  local doc = active.doc()
  if not doc then
    return
  end
  local stops = M.list()
  local sp = i and stops[i]
  r:add('   │   ', 'SeamSep')
  r:add('● ', 'SeamTitle')
  r:add(trunc(doc.title or 'Review', 28), 'SeamText')
  if not sp then
    r:add(('   %d parts'):format(#stops), 'SeamDim')
    r:add('   L first', 'SeamDim')
    return
  end
  local room = math.max(16, math.floor((width - r.w - 24) / 3))
  r:add('  ›  ', 'SeamSep')
  r:add('§' .. sp.si .. ' ', 'SeamTitle')
  r:add(trunc(sp.sec.title or '', room), 'SeamBold')
  r:add('  ›  ', 'SeamSep')
  r:add(sp.code_gi .. '. ', 'SeamTitle')
  r:add(trunc(sp.group.title or '', room), 'SeamText')
  r:add('  ›  ', 'SeamSep')
  r:add(trunc(sp.chunk.label or rdoc.basename(sp.chunk.file), room), 'SeamName')
  r:add(('   %d/%d'):format(i, #stops), 'SeamRange')
end

return M
