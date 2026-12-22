-- Which of the Map's groups close, each to its one line: those closed by
-- hand or all of them, else as many as a side needs to fit the room it
-- has, the ones with the fewest names first, never one opened by hand; and
-- what in a group stands for closing it. Pure.
local M = {}

---@class seam.FoldGroup
---@field key string what it is opened by
---@field lines integer the rows it takes open, its head among them
---@field n integer its names

--- The groups closed so `groups` fit in `room` rows, a closed one a row:
--- none when they fit; else the fewest names first, the later first among
--- equals, until they fit or none is left; then each closed one that fits
--- in the rows left opens again, the last closed first, so one group too
--- tall for the pane does not close all the others. One `by_hand` says is
--- open is never closed and counts as its one row, so opening it closes no
--- other; one it says is closed is. With `all`, every group it does not
--- name is open, or closed, whatever fits.
---@param groups seam.FoldGroup[]
---@param room integer
---@param by_hand table<string, boolean> by key, true opened, false closed
---@param all 'open'|'shut'|nil
---@return table<string, boolean> closed, by key
function M.closed(groups, room, by_hand, all)
  local total, can = 0, {}
  local out = {}
  for i, g in ipairs(groups) do
    local open = by_hand[g.key]
    if open == nil and all then
      open = all == 'open'
    end
    if open ~= nil then
      total = total + 1
      out[g.key] = not open or nil
    else
      total = total + g.lines
      if g.lines > 1 then
        can[#can + 1] = { g = g, i = i }
      end
    end
  end
  if total <= room then
    return out
  end
  table.sort(can, function(a, b)
    return a.g.n < b.g.n or (a.g.n == b.g.n and a.i > b.i)
  end)
  local shut = {}
  for _, c in ipairs(can) do
    if total <= room then
      break
    end
    out[c.g.key] = true
    shut[#shut + 1] = c.g
    total = total - c.g.lines + 1
  end
  for i = #shut, 1, -1 do
    local g = shut[i]
    if total + g.lines - 1 <= room then
      out[g.key] = nil
      total = total + g.lines - 1
    end
  end
  return out
end

--- The head of an open group: its pieces, each standing also for closing
--- it with h, by `key`.
---@param segs table[]
---@param key string
---@return table[]
function M.head(segs, key)
  local out = {}
  for i, s in ipairs(segs) do
    local hit = { opened = key }
    for k, v in pairs(s[3] or {}) do
      hit[k] = v
    end
    out[i] = { s[1], s[2], hit }
  end
  return out
end

--- Pieces inside the group `key`: each that stands for something says also
--- the group it is in, which za closes.
---@param segs table[]
---@param key string
---@return table[]
function M.inside(segs, key)
  local out, seen = {}, {}
  for i, s in ipairs(segs) do
    local hit = s[3]
    if hit then
      seen[hit] = seen[hit] or vim.tbl_extend('force', hit, { group = key })
    end
    out[i] = vim.tbl_extend('force', s, { [3] = hit and seen[hit] or nil })
  end
  return out
end

--- Two names A to Z, whatever their case; the same but for case, as bytes.
---@param a string
---@param b string
---@return boolean
function M.before(a, b)
  local la, lb = a:lower(), b:lower()
  if la ~= lb then
    return la < lb
  end
  return a < b
end

return M
