-- The review's chunks as the stops the code screen steps through with `L` `H`, in the order the
-- review reads: one source of a walk (seam.walk), and the code screen opened on one.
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

--- The review as a walk (seam.walk), while the code screen was opened from it and it is the
--- active one: its chunks the stops, read off it as it is now, on the stop the code screen
--- was opened on, else the chunk holding the first place on its trail.
---@return seam.Walk|nil
function M.walk()
  local c, doc = st.code, active.doc()
  if not (c and c.from == 'review' and doc) then
    return nil
  end
  local stops = {}
  for i, sp in ipairs(M.list()) do
    local ch = sp.chunk
    stops[i] = {
      place = { path = ch.file, line = ch.lines and ch.lines[1] or 1, end_line = ch.lines and ch.lines[2] or nil, chunk = sp.key },
      label = ch.label or rdoc.basename(ch.file),
      over = {
        { mark = '§' .. sp.si .. ' ', text = sp.sec.title or '', hl = 'SeamBold' },
        { mark = sp.code_gi .. '. ', text = sp.group.title or '', hl = 'SeamText' },
      },
    }
  end
  local e = c.trail[1]
  return {
    kind = 'review',
    of = trunc(doc.title or 'Review', 28),
    badge = '● ',
    word = 'part',
    one = 'part of the review',
    stops = stops,
    at = c.stop or (e and M.at(e.path, e.line)) or nil,
  }
end

--- The walk's stop `i` on the code screen.
---@param _ seam.Walk
---@param i integer
function M.show(_, i)
  M.open(i)
end

return M
