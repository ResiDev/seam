-- What the Map draws from, read off the model: a function's calls and
-- callers through the filter, what crosses a folder's or a file's edge, a
-- type's makers and takers, the names taken from libraries and where, and
-- the names the Map writes folders and files by. Pure, so the specs drive
-- it on a graph written by hand.
local graph = require 'seam.graph'
local index = require 'seam.index'
local M = {}

--- A node's name as the Map writes it; a file's top level says so.
---@param n seam.Node
---@return string
function M.label(n)
  return (n.name and n.name ~= '') and n.name or '(top level)'
end

local function memo(m)
  local c = m.mapmemo
  if not (c and c.visible == m.visible) then
    c = { visible = m.visible, calls = {} }
    -- every node by path then line, once
    local g = m.graph
    c.ids = vim.tbl_keys(g.nodes)
    table.sort(c.ids, function(a, b)
      local na, nb = g.nodes[a], g.nodes[b]
      return na.path < nb.path or (na.path == nb.path and na.line < nb.line)
    end)
    m.mapmemo = c
  end
  return c
end

--- The distinct functions `id` calls, in the order first written.
---@param m table
---@param id string
---@return string[]
function M.calls(m, id)
  local c = memo(m).calls
  if not c[id] then
    local out = {}
    for _, k in ipairs((graph.kids(m.graph, id, 'down', graph.visible(m, 'down')))) do
      out[#out + 1] = k.id
    end
    c[id] = out
  end
  return c[id]
end

--- Who calls `id`, by path then line: the callers outside tests, and those in tests.
---@param m table
---@param id string
---@return string[] callers, string[] tests
function M.callers(m, id)
  local kids, tests = graph.kids(m.graph, id, 'up', graph.visible(m, 'up'))
  local function ids(list)
    return vim.tbl_map(function(k)
      return k.id
    end, list)
  end
  return ids(kids), ids(tests)
end

-- a path inside its package, its `src/` left out, and the package's last
-- name: `run/run.ts`, 'core'
local function inside(m, path)
  local pkg = index.pkg_of(m, path)
  if pkg == '.' then
    return path, nil, ''
  end
  local rest = path:sub(#pkg + 2)
  local src = rest:match '^src/' and 'src/' or ''
  return rest:sub(#src + 1), pkg, src
end

--- The folder a path is in, as the Map writes it: inside the package of
--- `home` from its `src/`, `storage/`, its top `core/src/ files`; in
--- another package from the package's name, `react/src/`.
---@param m table
---@param path string
---@param home string a path in the package the Map is drawn from
---@return string
function M.where(m, path, home)
  local rest, pkg, src = inside(m, path)
  local dir = rest:match '^(.*)/[^/]*$'
  local leaf = pkg and pkg:match '[^/]+$' or ''
  if pkg and pkg == index.pkg_of(m, home) then
    return dir and (dir .. '/') or (leaf .. '/' .. src .. ' files')
  elseif pkg then
    return leaf .. '/' .. src .. (dir and (dir .. '/') or '')
  end
  return dir and (dir .. '/') or './'
end

--- A file as the Map writes it: inside the package of `home` from its
--- `src/`, `run/run.ts`; in another from the package's name.
---@param m table
---@param path string
---@param home string
---@return string
function M.short(m, path, home)
  local rest, pkg, src = inside(m, path)
  if pkg and pkg ~= index.pkg_of(m, home) then
    return pkg:match '[^/]+$' .. '/' .. src .. rest
  end
  return rest
end

--- Is `path` in folder `dir`, or is it the file `dir`?
---@param dir string
---@return fun(path: string): boolean
function M.within(dir)
  return function(path)
    return path == dir or path:sub(1, #dir + 1) == dir .. '/'
  end
end

--- Every call through the filter, tests left out at both ends, as `{ from,
--- to }` node ids by path then line and then as written, each pair once:
--- what the edges of folders and files are read from.
---@param m table
---@return { from: string, to: string }[]
function M.edges(m)
  local c = memo(m)
  if not c.edges then
    local g = m.graph
    local out = {}
    local top = graph.visible(m, 'top')
    for _, id in ipairs(c.ids) do
      local n = g.nodes[id]
      if not n.test and top(n.path) then
        for _, k in ipairs(M.calls(m, id)) do
          if not g.nodes[k].test then
            out[#out + 1] = { from = id, to = k }
          end
        end
      end
    end
    c.edges = out
  end
  return c.edges
end

--- The calls across the edge of what `inside` holds, tests left out:
--- `into` each call from outside to a function inside, `out` each call
--- from inside to a function outside, as `{ from, to }` node ids in the
--- order written, each pair once.
---@param m table
---@param inside fun(path: string): boolean
---@return { from: string, to: string }[] into, { from: string, to: string }[] out
function M.crossing(m, inside)
  local g = m.graph
  local into, out = {}, {}
  for _, e in ipairs(M.edges(m)) do
    local a, b = inside(g.nodes[e.from].path), inside(g.nodes[e.to].path)
    if a and not b then
      out[#out + 1] = e
    elseif b and not a then
      into[#into + 1] = e
    end
  end
  return into, out
end

---------------------------------------------------------------- libraries

-- each file's nodes by line, once a model
local function by_path(m)
  local c = memo(m)
  if not c.bypath then
    c.bypath = {}
    for _, id in ipairs(c.ids) do
      local n = m.graph.nodes[id]
      c.bypath[n.path] = c.bypath[n.path] or {}
      table.insert(c.bypath[n.path], n)
    end
  end
  return c.bypath
end

--- The node line `line` of `path` is in: the innermost function, class or
--- component, else the file's top.
---@param m table
---@param path string
---@param line integer
---@return seam.Node|nil
function M.owner(m, path, line)
  local best
  for _, n in ipairs(by_path(m)[path] or {}) do
    if n.line <= line and line <= (n.end_line or n.line) and (not best or n.line >= best.line) then
      best = n
    end
  end
  return best
end

---@class seam.LibName
---@field library string the package, `react`, `@codemirror/view`
---@field name string the name taken from it, `useState`
---@field uses { path: string, line: integer, col: integer, id: string|nil, top: string|nil, test: boolean }[] by path then line, `id` the function each is in, else `top` the top-level declaration holding it, `col` 1-based
---@field test boolean every use in a test

--- The names taken from libraries where `inside(path, line)` says, each
--- with its uses there: the names used outside tests first, the libraries
--- used most first, then each library's names used most.
---@param m table
---@param inside fun(path: string, line: integer): boolean
---@return seam.LibName[]
function M.libraries(m, inside)
  local out, total = {}, {}
  for _, l in ipairs(m.libs or {}) do
    local uses, test = {}, true
    for _, u in ipairs(l.uses) do
      if inside(u.path, u.line) then
        local n = M.owner(m, u.path, u.line)
        local t = index.is_test(u.path)
        uses[#uses + 1] = { path = u.path, line = u.line, col = u.col, id = n and n.kind ~= 'module' and n.id or nil, top = u.top, test = t }
        test = test and t
      end
    end
    if #uses > 0 then
      out[#out + 1] = { library = l.library, name = l.name, uses = uses, test = test }
      total[l.library] = (total[l.library] or 0) + #uses
    end
  end
  table.sort(out, function(a, b)
    if a.test ~= b.test then
      return not a.test
    elseif a.library ~= b.library then
      local ta, tb = total[a.library], total[b.library]
      return ta > tb or (ta == tb and a.library < b.library)
    end
    return #a.uses > #b.uses or (#a.uses == #b.uses and a.name < b.name)
  end)
  return out
end

---------------------------------------------------------------- types

--- The functions that make type `name`, and those that take it, tests left
--- out, each by path then line.
---@param m table
---@param name string
---@return string[] makers, string[] takers
function M.flow(m, name)
  local f = m.flows and m.flows[name]
  if not f then
    return {}, {}
  end
  local g = m.graph
  local function keep(list)
    list = vim.tbl_filter(function(id)
      local n = g.nodes[id]
      return n ~= nil and not n.test
    end, list)
    table.sort(list, function(a, b)
      local na, nb = g.nodes[a], g.nodes[b]
      return na.path < nb.path or (na.path == nb.path and na.line < nb.line)
    end)
    return list
  end
  return keep(f.gives), keep(require('seam.types').takers(f))
end

return M
