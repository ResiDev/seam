-- Who uses a declaration, on a line of its own over it that is no line of the
-- code: `used by PdfReader, openPdf`. The tree's own count (seam.outline.fan),
-- over the code and the declarations of the Outline.
local changes = require 'seam.changes'
local graph = require 'seam.graph'
local index = require 'seam.index'
local outline = require 'seam.outline'
local M = {}

-- this many users are named, the rest counted
local NAMED = 3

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

--- Who uses each declaration of `path`, by the line it starts on. None for one no code here uses:
--- what a framework calls, a route or a server's function, is among them.
---@param m table
---@param path string
---@return table<integer, string[]>
function M.lines(m, path)
  m.used_lines = m.used_lines or {}
  local got = m.used_lines[path]
  if not got or got.visible ~= m.visible then
    got = { visible = m.visible, at = {} }
    for _, d in ipairs(m.graph and changes.decls_of(path) or {}) do
      local by = M.by(m, path, d)
      got.at[d.line] = by and #by > 0 and by or nil
    end
    m.used_lines[path] = got
  end
  return got.at
end

--- Over row `r`, `indent` columns in: who uses what it declares, by name, those past a few counted.
---@param r table
---@param by string[]|nil
---@param indent integer
function M.over(r, by, indent)
  if not by then
    return
  end
  r.over = { { string.rep(' ', indent) }, { 'used by ', 'SeamPath' }, { table.concat(by, ', ', 1, math.min(#by, NAMED)), 'SeamText' } }
  if #by > NAMED then
    r.over[#r.over + 1] = { (' and %d more'):format(#by - NAMED), 'SeamPath' }
  end
end

--- `word` over row `r`, before who uses it.
---@param r table
---@param word string
---@param hl string
---@param indent integer
function M.word(r, word, hl, indent)
  if r.over then
    table.insert(r.over, 2, { word .. '   ', hl })
  else
    r.over = { { string.rep(' ', indent) }, { word, hl } }
  end
end

--- What is over the first row of out[first..] that is no old line, a declaration's, put over the
--- old lines before it: the declaration as it was and as it is stand together under it.
---@param out table[]
---@param first integer
function M.lift(out, first)
  local i = first
  while out[i] and out[i].meta.removed do
    i = i + 1
  end
  if out[i] and i > first then
    out[first].over, out[i].over = out[i].over, nil
  end
end

return M
