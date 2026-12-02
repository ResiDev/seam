-- Where a function, a value or a type is used, read off the model, as the stops of a walk
-- (seam.walk): each call of a function; each place another file names a value or a type,
-- and in its own file each place a declaration naming it writes it; a type's makers and
-- takers that never write its name, on their own line. By file then line, tests last.
-- Pure, so the specs drive it on a model written by hand.
local data = require 'seam.map.data'
local draw = require 'seam.draw'
local graph = require 'seam.graph'
local index = require 'seam.index'
local types = require 'seam.types'
local M = {}

---@class seam.Used what a walk of uses is of: a row of the tree, a name in the code
---@field kind 'fn'|'type'
---@field id string|nil a function's or a value's node
---@field name string|nil a type's
---@field path string|nil the file a type is declared in

---@class seam.UsesOpts
---@field named (fun(path: string, line: integer, name: string): { line: integer, col: integer }[])|nil each place `name` is written in the declaration at the top of `path` holding `line`, `col` 0-based (seam.written.named); without it a declaration is one stop, on its first line
---@field holder (fun(path: string, line: integer): string|nil)|nil the name of the declaration at the top of `path` holding `line` (seam.written.holder), for a use the index has no function or value around: a type's; without it the file's name

-- what the index knows `x` by: its id, its node when it is a function or a value, and its
-- export, which holds every place another file names it
local function known(m, x)
  if x.kind == 'fn' then
    local n = m.graph.nodes[x.id]
    return n and { id = x.id, name = n.name, path = n.path, node = n, export = m.byid and m.byid[x.id] } or nil
  elseif x.kind == 'type' and x.name and x.path then
    local e = m.bykey and m.bykey[x.path .. ':' .. x.name]
    return { id = e and e.id or (m.user_ids and m.user_ids[x.path .. '\n' .. x.name]), name = x.name, path = x.path, export = e }
  end
end

--- What `x` is called where its uses are said: `save()`, `<Card>`, `LIMIT`, `Shelf`.
---@param m table the model
---@param x seam.Used
---@return string|nil
function M.name(m, x)
  local k = known(m, x)
  return k and (k.node and draw.shape(k.node) or k.name) or nil
end

--- The export the index says is named at `line`, byte `col` of `path`, in another file than
--- its own: the very one, where two in the repo share a name or the file has its own for it.
---@param m table the model
---@param path string
---@param line integer
---@param col integer 0-based
---@return table|nil
function M.at(m, path, line, col)
  for _, e in ipairs(m.exports or {}) do
    for _, u in ipairs(e.uses or {}) do
      if u.line == line and u.col == col + 1 and u.path == path then
        return e
      end
    end
  end
end

--- The uses of `x` as a walk's stops, and how many more the filter keeps out. A function's are
--- its calls, one a call, and the places another file names it as a type; a value's and a
--- type's the places another file names it, and in its own file the declarations naming it,
--- one a place when `opts.named` finds them; a type's, too, the functions that give or take
--- it without writing its name. Each `place` is the use, `id` the function or value it sits
--- in; `label` that one's name, in a type's declaration the type's when `opts.holder` says,
--- a use at a file's top the file's.
---@param m table the model
---@param x seam.Used
---@param opts? seam.UsesOpts
---@return seam.WalkStop[] stops, integer hidden
function M.stops(m, x, opts)
  local k = known(m, x)
  if not k then
    return {}, 0
  end
  local g = m.graph
  local visible = graph.visible(m, 'up')
  local sites, seen, hidden, in_file, in_fn = {}, {}, 0, {}, {}
  -- `col` 1-based, nil when the line is all that is known; `id` what it sits in, when the index says
  local function add(path, line, col, id)
    local key = path .. ':' .. line .. ':' .. (col or 0)
    if seen[key] then
      return
    end
    seen[key] = true
    if not visible(path) then
      hidden = hidden + 1
      return
    end
    if not id then
      local o = data.owner(m, path, line)
      id = o and o.kind ~= 'module' and o.id or nil
    end
    in_file[path] = true
    if id then
      in_fn[id] = true
    end
    sites[#sites + 1] = { path = path, line = line, col = col, id = id }
  end

  if k.node and k.node.kind ~= 'value' then
    for _, e in ipairs(g.up[k.id] or {}) do
      local from = g.nodes[e.from]
      add(from.path, e.line, e.col, from.kind ~= 'module' and from.id or nil)
    end
    -- a class named as a type is no call
    for _, u in ipairs(k.export and k.export.uses or {}) do
      if u.role == 'type' then
        add(u.path, u.line, u.col)
      end
    end
  else
    for _, u in ipairs(k.export and k.export.uses or {}) do
      add(u.path, u.line, u.col)
    end
    -- the export's uses are other files' alone: in its own file, the declarations the index
    -- says name it
    for _, h in ipairs(k.id and m.users and m.users[k.id] or {}) do
      local path, line = index.id_path(h), index.id_line(h)
      if path and (path == k.path or not in_file[path]) then
        local found = opts and opts.named and opts.named(path, line, k.name) or {}
        for _, s in ipairs(found) do
          add(path, s.line, s.col + 1, g.nodes[h] and h or nil)
        end
        if #found == 0 then
          add(path, line, nil, g.nodes[h] and h or nil)
        end
      end
    end
  end
  -- the flows go by name alone: two types of one name, and whose makers they are is not known
  local f = x.kind == 'type' and m.flows and m.flows[k.name]
  if f and #f.decls == 1 and f.decls[1].path == k.path then
    local ids = vim.list_extend(vim.list_slice(f.gives), types.takers(f))
    for _, id in ipairs(ids) do
      local n = g.nodes[id]
      if n and not in_fn[id] then
        add(n.path, math.max(1, n.line), nil, id)
      end
    end
  end

  local stops = {}
  for _, s in ipairs(sites) do
    local n = s.id and g.nodes[s.id]
    stops[#stops + 1] = {
      place = { path = s.path, line = s.line, col = s.col and s.col - 1 or nil, name = k.name, id = n and n.id or nil },
      label = n and draw.shape(n) or (opts and opts.holder and opts.holder(s.path, s.line)) or s.path:match '[^/]+$',
      dim = index.is_test(s.path) or nil,
    }
  end
  table.sort(stops, function(a, b)
    local pa, pb = a.place, b.place
    if (a.dim or false) ~= (b.dim or false) then
      return not a.dim
    elseif pa.path ~= pb.path then
      return pa.path < pb.path
    elseif pa.line ~= pb.line then
      return pa.line < pb.line
    end
    return (pa.col or -1) < (pb.col or -1)
  end)
  return stops, hidden
end

--- The uses of `x` as a walk, not yet on a stop; nil when the index does not know `x`.
---@param m table the model
---@param x seam.Used
---@param opts? seam.UsesOpts
---@return seam.Walk|nil
function M.walk(m, x, opts)
  local name = M.name(m, x)
  if not name then
    return nil
  end
  local stops, hidden = M.stops(m, x, opts)
  local k = known(m, x)
  return {
    kind = 'uses',
    of = 'uses of ' .. name,
    word = 'use',
    one = 'use of ' .. name,
    stops = stops,
    hidden = hidden,
    name = name,
    key = x.kind .. ':' .. k.path .. ':' .. (x.id or x.name),
    home = k.path,
  }
end

return M
