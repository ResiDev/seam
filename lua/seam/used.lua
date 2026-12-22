-- Who uses a declaration, in the few words that fit at the end of its line:
-- `used by PdfReader`, `used by 5`. The tree's own count (seam.outline.fan),
-- on the code and beside the types and signatures the range changed.
local changes = require 'seam.changes'
local graph = require 'seam.graph'
local index = require 'seam.index'
local outline = require 'seam.outline'
local M = {}

-- this many users are named, more are counted
local NAMED = 2

-- the functions calling `id`, by name, each once, as outline.used_by counts them
local function callers(g, id, up)
  local out, seen = {}, {}
  for _, u in ipairs(g.up[id] or {}) do
    local from = g.nodes[u.from]
    if not seen[u.from] and not from.test and from.kind ~= 'module' and up(from.path) then
      seen[u.from] = true
      out[#out + 1] = from.name
    end
  end
  return out
end

--- The names of what uses the declaration `d` of `path`, tests and what the
--- filter hides left out; nil when the index does not know it, as one just written.
---@param m table
---@param path string
---@param d seam.Decl
---@return string[]|nil
function M.by(m, path, d)
  local g = m.graph
  if not g or index.is_test(path) then
    return nil
  end
  local up = graph.visible(m, 'up')
  local node
  for _, n in ipairs(outline.by_file(g)[path] or {}) do
    if n.name == d.name and n.line >= d.line and n.line <= d.e and n.kind ~= 'module' then
      node = n
      break
    end
  end
  if node and node.kind ~= 'value' then
    return callers(g, node.id, up)
  end
  local id = node and node.id or outline.type_id(m, path, d.name)
  if not id then
    return nil
  end
  local out = {}
  for _, h in ipairs(outline.users(m, id, up)) do
    out[#out + 1] = g.nodes[h] and g.nodes[h].name or h:match '[%w_$]+$' or h
  end
  return out
end

--- What is said of it: its users' names, or how many when they are many. Nil when none is
--- known: what a framework calls, a route or a server's function, is used by no code here.
---@param m table
---@param path string
---@param d seam.Decl
---@return string|nil
function M.text(m, path, d)
  local by = M.by(m, path, d)
  if not by or #by == 0 then
    return nil
  end
  return 'used by ' .. (#by <= NAMED and table.concat(by, ', ') or tostring(#by))
end

--- What is said at the end of each line of `path` where a declaration starts.
---@param m table
---@param path string
---@return table<integer, string>
function M.lines(m, path)
  m.used_lines = m.used_lines or {}
  local got = m.used_lines[path]
  if not got or got.visible ~= m.visible then
    got = { visible = m.visible, at = {} }
    for _, d in ipairs(m.graph and changes.decls_of(path) or {}) do
      got.at[d.line] = M.text(m, path, d)
    end
    m.used_lines[path] = got
  end
  return got.at
end

--- `text` at the end of row `r`, dim or as `hl`.
---@param r table
---@param text string|nil
---@param hl? string
function M.add(r, text, hl)
  if text then
    r.virt = r.virt or {}
    r.virt[#r.virt + 1] = { 0, '   ' .. text, hl or 'SeamLabel', 'eol', 155, 'combine' }
  end
end

return M
