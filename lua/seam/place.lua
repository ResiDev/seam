-- A place: what the cursor is on, whichever screen shows it. A row of the tree, a row of a
-- review's list, a line in a pane and the code screen each say theirs, and each arrangement of
-- the left column (seam.arrange) finds its best row for one: so the cursor stays on the same
-- thing when the arrangement changes. `gf` goes to one in your own code.
local outline = require 'seam.outline'
local M = {}

---@class seam.Place
---@field path string|nil a file, repo-relative
---@field dir string|nil a folder, when the row is one
---@field line integer|nil its first line
---@field end_line integer|nil
---@field id string|nil a function's node id, when the row is one, or the place sits in one
---@field chunk string|nil a review chunk's key
---@field thread integer|nil a review thread's id
---@field section string|nil a review section's id
---@field col integer|nil for `gf`: 0-based, the byte the cursor goes to
---@field name string|nil for `gf`: a name on the line to put the cursor on, without `col`

--- A row of the tree, or a place on the code screen's trail, as a place: a function with its
--- file and lines, a type with its lines, a folder, a file.
---@param m table the model
---@param x seam.ORow|seam.CodeAt|nil
---@return seam.Place|nil
function M.of(m, x)
  if not x or x.rest then
    return nil
  end
  if x.kind == 'fn' then
    local n = m.graph.nodes[x.id]
    if not n then
      return { id = x.id }
    end
    return { path = n.path, line = n.line or 1, end_line = n.end_line or n.line or 1, id = x.id }
  elseif x.kind == 'type' or (x.kind == 'test' and x.line) then
    return { path = x.path, line = x.line, end_line = x.end_line or x.line }
  elseif x.kind == 'dir' and x.item then
    return { dir = outline.full(x.item) }
  end
  return { path = x.path }
end

return M
