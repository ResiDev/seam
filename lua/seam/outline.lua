-- The tree as data, no windows: folders, files, what each file declares at
-- its top in the file's order, its functions, types and values as `shows`
-- has them, and what each function or value calls, opened a level at a time
-- in the order first written, each row with its two counts when `#` puts
-- them there; or, sorted, one list of every function, type and value the
-- files list, the most used or the most calling first. The state is
-- `st.outline`.
local data = require 'seam.map.data'
local graph = require 'seam.graph'
local index = require 'seam.index'
local tree = require 'seam.tree'
local M = {}

-- the file a node's or declaration's id is in
local function path_of(id)
  return id:match '^(.*):%d+:'
end

---@class seam.Outline
---@field order 'tree'|'used'|'calls'|'read' 'read' the reading list, whose rows are seam.reading's
---@field open table<string, boolean> a row's key -> opened (true) or closed (false); nil is its default
---@field flat boolean|nil `s` while the changes are read: the files one after another, the most changed first, not in their folders; kept for the session
---@field before table|nil while the changes are read (`gc`): the tree, the diff and the pane's tab as they were, and `from`, the range's start it was drawn for
---@field cursor string|nil the key of the row under the cursor
---@field shows table<string, boolean> what a file lists, by M.SHOWS key: `f` functions, `t` types, `v` values, `e` its exports alone
---@field covered boolean|nil `C`: each row the chosen review's Changes cover ends with the sections that do, `§1·3`
---@field counts boolean|nil the tree's rows with their two counts, used by and calls (`#`); the sorted orders always have them

---@class seam.ORow
---@field key string 'd:<path>' | 'f:<path>' | 'f:<path>\n<id>\n<id>...' (the node ids from the file down)
---@field kind 'dir'|'file'|'fn'|'type' a function's or value's node is 'fn', a type the file declares 'type'
---@field depth integer
---@field path string
---@field item table|nil the tree.walk item of a folder or file
---@field id string|nil a function's node id
---@field where 'here'|'file'|'pkg'|nil a call: in the file of the function it sits under, another file, another package
---@field can_open boolean
---@field open boolean
---@field seen boolean a call already open above on its branch: dim, it does not open
---@field used integer|nil with the counts: its fan-in, M.fan's
---@field calls integer|nil with the counts: its fan-out, M.fan's
---@field files string[]|nil a folder of the reading list: the changed files in it of that part of the list, the only ones it stands for
---@field rest string|nil in the reading list, what the row of the files that the kinds shown leave out says; it has no folder of its own
---@field whole boolean|nil that row, and a folder or file under it: its code has every kind, whatever `f` `t` `v` `e` have on
---@field own boolean|nil on the code screen: the left is showing its code already, so the pane has its Map in Code's place

---@class seam.Fan
---@field used integer the functions calling it; a file's or folder's from outside it
---@field calls integer the functions it calls; a file's or folder's outside it

M.ORDERS = { 'tree', 'used', 'calls' }

--- What a file can list, each on or off on its key: its functions,
--- components and classes; the types it declares; its values; and of
--- those, its exports alone.
M.SHOWS = {
  { key = 'f', word = 'functions' },
  { key = 't', word = 'types' },
  { key = 'v', word = 'constants' },
  { key = 'e', word = 'exports only' },
}
-- a node's kind -> its M.SHOWS key
local KIND_KEY = { ['function'] = 'f', component = 'f', class = 'f', value = 'v' }
--- A declaration's kind (seam.changes) -> its M.SHOWS key.
M.DECL_KEY = { fn = 'f', class = 'f', type = 't', value = 'v' }

---@return seam.Outline
function M.new()
  return { order = 'tree', open = {}, shows = { f = true, t = true, v = true } }
end

--- What `o` lists, in words, when it is not everything a file declares:
--- `types · constants`, `functions · exports only`, `nothing`; else nil.
---@param o seam.Outline
---@return string|nil
function M.shows_word(o)
  local sh = o.shows
  if not (sh.f or sh.t or sh.v) then
    return 'nothing'
  end
  local on = {}
  for _, k in ipairs(M.SHOWS) do
    if sh[k.key] then
      on[#on + 1] = k.word
    end
  end
  return not (sh.f and sh.t and sh.v and not sh.e) and table.concat(on, ' · ') or nil
end

--- Is a declaration among those `shows` has on?
---@param shows table<string, boolean>
---@param kind string its kind (seam.changes)
---@param line string|nil the line it starts on, as written
---@return boolean
function M.takes(shows, kind, line)
  return shows[M.DECL_KEY[kind]] == true and (not shows.e or (line or ''):find '^export' ~= nil)
end

--- The kinds that are on, when they leave some of a file's code out of the pane's Code: not with
--- none on, where the tree is files alone, nor on the code screen, whose `f` `t` `v` `e` are Vim's.
---@return table<string, boolean>|nil
function M.narrowed()
  local st = require 'seam.state'
  local sh = st.screen ~= 'code' and st.outline and st.outline.shows
  return sh and (sh.f or sh.t or sh.v) and M.shows_word(st.outline) and sh or nil
end

--- What `shows` has on as said of code: `types`, `exported functions or constants`.
---@param shows table<string, boolean>
---@return string
function M.kinds_said(shows)
  local on = {}
  for _, k in ipairs(M.SHOWS) do
    if shows[k.key] and k.key ~= 'e' then
      on[#on + 1] = k.word
    end
  end
  return (shows.e and 'exported ' or '') .. table.concat(on, ' or ')
end

-- the names each file exports, path -> name -> true, once for a model
local function exported(m)
  if not m.exported_by_path then
    local t = {}
    for _, e in ipairs(m.exports or {}) do
      t[e.path] = t[e.path] or {}
      t[e.path][e.name] = true
    end
    m.exported_by_path = t
  end
  return m.exported_by_path
end

--- Each file's nodes by line, the file's top (a module node) first.
---@param g seam.Graph
---@return table<string, table[]>
function M.by_file(g)
  if not g.byfile then
    local t = {}
    for _, n in pairs(g.nodes) do
      t[n.path] = t[n.path] or {}
      table.insert(t[n.path], n)
    end
    for _, list in pairs(t) do
      table.sort(list, function(a, b)
        return a.line < b.line
      end)
    end
    g.byfile = t
  end
  return g.byfile
end

--- A file's functions, components and classes, in the file's order.
---@param m table
---@param path string
---@return table[]
function M.functions(m, path)
  local out = {}
  for _, n in ipairs(m.graph and M.by_file(m.graph)[path] or {}) do
    if KIND_KEY[n.kind] == 'f' then
      out[#out + 1] = n
    end
  end
  return out
end

---@class seam.Listed
---@field node table|nil a function's or value's node
---@field type table|nil a type the file declares (seam.written.types)
---@field line integer

--- What a file lists under `shows`, in the file's order.
---@param m table
---@param path string
---@param shows table<string, boolean>
---@return seam.Listed[]
function M.listed(m, path, shows)
  local out = {}
  for _, n in ipairs(m.graph and M.by_file(m.graph)[path] or {}) do
    if shows[KIND_KEY[n.kind]] and (n.exported or not shows.e) then
      out[#out + 1] = { node = n, line = n.line }
    end
  end
  if shows.t then
    local ex = exported(m)[path] or {}
    for _, d in ipairs(require('seam.written').types(path)) do
      if d.kind ~= 'class' and (d.exported or ex[d.name] or not shows.e) then
        out[#out + 1] = { type = d, line = d.line }
      end
    end
    table.sort(out, function(a, b)
      return a.line < b.line
    end)
  end
  return out
end

--- Every file the tree holds, path -> true: those with a function or an
--- export, no test, through the filter; made once for a model and its filter.
---@param m table
---@return table<string, true>
local function files(m)
  local c = m.outline_files
  if c and c.visible == m.visible then
    return c.files
  end
  local top = graph.visible(m, 'top')
  local out = {}
  local function add(path)
    if not out[path] and not index.is_test(path) and top(path) then
      out[path] = true
    end
  end
  for path in pairs(m.graph and M.by_file(m.graph) or {}) do
    add(path)
  end
  for _, e in ipairs(m.exports or {}) do
    add(e.path)
  end
  m.outline_files = { visible = m.visible, files = out }
  return out
end
M.files = files

--- How many of the tree's files are in folder `dir`.
---@param m table
---@param dir string
---@return integer
function M.files_under(m, dir)
  local n = 0
  for path in pairs(files(m)) do
    if path:sub(1, #dir + 1) == dir .. '/' then
      n = n + 1
    end
  end
  return n
end

-- the tree's folders and files, walked once for a model and its filter
local function walk(m)
  local c = m.outline_walk
  if not (c and c.visible == m.visible) then
    c = { visible = m.visible, items = tree.walk(m, files(m)) }
    m.outline_walk = c
  end
  return c.items
end

--- A folder row's whole path, a chain of lone folders joined.
---@param it table a tree.walk item
---@return string
function M.full(it)
  if not it.segs or #it.segs < 2 then
    return it.path
  end
  return it.path .. '/' .. table.concat(it.segs, '/', 2)
end

-- a folder open until closed: a package, or one holding a package; with no
-- packages, the top folders
local function open_first(m, it)
  if it.ispkg then
    return true
  end
  if #m.pkgsorted == 0 then
    return it.depth == 0
  end
  local full = M.full(it)
  for _, p in ipairs(m.pkgsorted) do
    if p:sub(1, #full + 1) == full .. '/' then
      return true
    end
  end
  return false
end

--- A node's two counts in `fan`, nothing there being none.
---@param fan table<string, seam.Fan>
---@param key string
---@return integer used, integer calls
function M.count(fan, key)
  local f = fan[key]
  if not f then
    return 0, 0
  end
  return f.used, f.calls
end

-- `list` the most `by` first, equals in the order they came
local function most_first(list, fan, by, key_of)
  local at, n = {}, {}
  for i, x in ipairs(list) do
    local used, calls = M.count(fan, key_of(x))
    at[x], n[x] = i, by == 'used' and used or calls
  end
  local out = { unpack(list) }
  table.sort(out, function(a, b)
    if n[a] ~= n[b] then
      return n[a] > n[b]
    end
    return at[a] < at[b]
  end)
  return out
end

-- every folder holding `path`, the deepest first
local function folders(path)
  local out = {}
  local p = path:match '^(.*)/[^/]*$'
  while p do
    out[#out + 1] = p
    p = p:match '^(.*)/[^/]*$'
  end
  return out
end

--- Fan-in and fan-out, once for a model and its filter, by key: a function's
--- node id, `f:<path>` a file's, `d:<path>` a folder's whole path. A
--- function: the functions calling it and those it calls. A file or a
--- folder: the functions outside it that call into it, and those outside
--- it that it calls. Each counted once; tests and a file's top left out.
---@param m table
---@return table<string, seam.Fan>
function M.fan(m)
  local c = m.outline_fan
  if c and c.visible == m.visible then
    return c.fan
  end
  local fan, g = {}, m.graph
  if g then
    local top, up = graph.visible(m, 'top'), graph.visible(m, 'up')
    for id, n in pairs(g.nodes) do
      if n.kind ~= 'module' and not n.test then
        fan[id] = { used = n.kind == 'value' and #M.users(m, id, up) or M.used_by(g, id, up), calls = #data.calls(m, id) }
      end
    end
    local into, outof, dirs = {}, {}, {}
    local function add(sets, key, id)
      sets[key] = sets[key] or {}
      sets[key][id] = true
    end
    -- the folders of `from` without `to` in them, deepest first
    local function apart(from, to)
      dirs[from] = dirs[from] or folders(from)
      local out = {}
      for _, d in ipairs(dirs[from]) do
        if to:sub(1, #d + 1) == d .. '/' then
          break
        end
        out[#out + 1] = d
      end
      return out
    end
    for _, e in ipairs(data.edges(m)) do
      local a, b = g.nodes[e.from], g.nodes[e.to]
      if a.kind ~= 'module' and a.path ~= b.path then
        add(outof, 'f:' .. a.path, e.to)
        for _, d in ipairs(apart(a.path, b.path)) do
          add(outof, 'd:' .. d, e.to)
        end
        if up(a.path) and top(b.path) then
          add(into, 'f:' .. b.path, e.from)
          for _, d in ipairs(apart(b.path, a.path)) do
            add(into, 'd:' .. d, e.from)
          end
        end
      end
    end
    for id in pairs(m.users) do
      local p = path_of(id)
      local users = M.users(m, id, up)
      if not g.nodes[id] then
        fan[id] = { used = #users, calls = 0 }
      end
      if top(p) then
        for _, h in ipairs(users) do
          local hp = path_of(h)
          if hp ~= p then
            add(into, 'f:' .. p, h)
            for _, d in ipairs(apart(p, hp)) do
              add(into, 'd:' .. d, h)
            end
          end
        end
      end
    end
    for _, x in ipairs { { into, 'used' }, { outof, 'calls' } } do
      for key, set in pairs(x[1]) do
        fan[key] = fan[key] or { used = 0, calls = 0 }
        fan[key][x[2]] = vim.tbl_count(set)
      end
    end
  end
  m.outline_fan = { visible = m.visible, fan = fan }
  return fan
end

-- a tree.walk item's key in M.fan
local function fan_key(it)
  return it.kind == 'dir' and ('d:' .. M.full(it)) or ('f:' .. it.path)
end

-- a call's row and, opened, the rows of what it calls under it
local function fn_rows(out, m, o, key, id, depth, under, chain)
  local g = m.graph
  local node = g.nodes[id]
  local row = { key = key, kind = 'fn', depth = depth, path = node.path, id = id, seen = chain[id] == true }
  local fan = (o.counts or o.order ~= 'tree') and M.fan(m)
  if fan then
    row.used, row.calls = M.count(fan, id)
  end
  if under then
    if node.path == under.path then
      row.where = 'here'
    elseif index.pkg_of(m, node.path) ~= index.pkg_of(m, under.path) then
      row.where = 'pkg'
    else
      row.where = 'file'
    end
  end
  local kids = not row.seen and graph.kids(g, id, 'down', graph.visible(m, 'down')) or {}
  if o.order ~= 'tree' then
    kids = most_first(kids, fan, o.order, function(k)
      return k.id
    end)
  end
  row.can_open = #kids > 0
  row.open = row.can_open and o.open[key] == true
  out[#out + 1] = row
  if row.open then
    chain[id] = true
    for _, k in ipairs(kids) do
      fn_rows(out, m, o, key .. '\n' .. k.id, k.id, depth + 1, node, chain)
    end
    chain[id] = nil
  end
  return row
end

--- The declarations at a file's top naming the value or type `id`, tests
--- and what `visible` keeps out left out; a value's, its functions and
--- values alone, as a function's callers are.
---@param m table
---@param id string
---@param visible fun(path: string): boolean
---@return string[]
function M.users(m, id, visible)
  local out, g = {}, m.graph
  local value = g.nodes[id] ~= nil
  for _, h in ipairs(m.users[id] or {}) do
    local p = path_of(h)
    if (not value or g.nodes[h]) and not index.is_test(p) and visible(p) then
      out[#out + 1] = h
    end
  end
  return out
end

--- The id the index knows the type `name` declared in `path` by.
---@param m table
---@param path string
---@param name string
---@return string|nil
function M.type_id(m, path, name)
  return m.user_ids[path .. '\n' .. name]
end

--- The functions calling `id`, each once, tests and a file's top left out.
---@param g seam.Graph
---@param id string
---@param visible fun(path: string): boolean
---@return integer
function M.used_by(g, id, visible)
  local seen, n = {}, 0
  for _, u in ipairs(g.up[id] or {}) do
    local from = g.nodes[u.from]
    if not seen[u.from] and not from.test and from.kind ~= 'module' and visible(from.path) then
      seen[u.from] = true
      n = n + 1
    end
  end
  return n
end

-- a listed declaration's key in M.fan
local function listed_key(m, e)
  return e.node and e.node.id or M.type_id(m, e.type.path, e.type.name) or ''
end

-- a type's row, `key` its file's
local function type_row(key, d, depth, used)
  return {
    used = used,
    key = key .. '\ntype:' .. d.name,
    kind = 'type',
    depth = depth,
    path = d.path,
    name = d.name,
    line = d.line,
    end_line = d.end_line,
    decl_kind = d.kind,
    can_open = false,
    open = false,
    seen = false,
  }
end

-- every declaration the files list under `o.shows`, the most `o.order`
-- first, equals in the tree's order
local function flat(m, o)
  local all = {}
  for _, it in ipairs(walk(m)) do
    if it.kind == 'file' then
      vim.list_extend(all, M.listed(m, it.path, o.shows))
    end
  end
  return most_first(all, M.fan(m), o.order, function(e)
    return listed_key(m, e)
  end)
end

--- The rows the outline shows, top to bottom: the tree, or in a sorted
--- order the flat list, each declaration a row at depth 0 keyed as it is
--- in the tree, its file's key and its own, a function or value opening to
--- what it calls.
---@param m table the model
---@param o seam.Outline
---@return seam.ORow[]
function M.rows(m, o)
  local out = {}
  if o.order == 'read' then
    return require('seam.reading').rows(m, o) or out
  end
  if o.order ~= 'tree' then
    local fan = M.fan(m)
    for _, e in ipairs(flat(m, o)) do
      local key = 'f:' .. (e.node and e.node.path or e.type.path)
      if e.node then
        fn_rows(out, m, o, key .. '\n' .. e.node.id, e.node.id, 0, nil, {})
      else
        out[#out + 1] = type_row(key, e.type, 0, (M.count(fan, listed_key(m, e))))
      end
    end
    return out
  end
  local fan = o.counts and M.fan(m)
  local skip = nil
  for _, it in ipairs(walk(m)) do
    if not (skip and it.depth > skip) then
      skip = nil
      local key = (it.kind == 'dir' and 'd:' or 'f:') .. it.path
      local row = { key = key, kind = it.kind, depth = it.depth, path = it.path, item = it, seen = false }
      local fns = it.kind == 'file' and M.listed(m, it.path, o.shows) or {}
      if fan then
        row.used, row.calls = M.count(fan, fan_key(it))
      end
      if it.kind == 'dir' then
        row.can_open = it.touched == true
      else
        row.can_open = #fns > 0
      end
      if row.can_open then
        local want = o.open[key]
        if want == nil then
          want = it.kind == 'dir' and open_first(m, it)
        end
        row.open = want == true
      else
        row.open = false
      end
      out[#out + 1] = row
      if not row.open then
        skip = it.depth
      else
        for _, e in ipairs(fns) do
          if e.node then
            fn_rows(out, m, o, key .. '\n' .. e.node.id, e.node.id, it.depth + 1, nil, {})
          else
            out[#out + 1] = type_row(key, e.type, it.depth + 1, fan and (M.count(fan, listed_key(m, e))) or nil)
          end
        end
      end
    end
  end
  return out
end

--- The row `i` hangs from: the nearest above it, less deep.
---@param rows seam.ORow[]
---@param i integer
---@return integer|nil
function M.parent(rows, i)
  local d = rows[i] and rows[i].depth or 0
  for j = i - 1, 1, -1 do
    if rows[j].depth < d then
      return j
    end
  end
end

--- The index was made again: the cursor's row and the rows open, said by
--- what they are in the new one. A row's key holds node ids, each with its
--- line; `same` says an id's id in the new index (index.same). A row of
--- something the new index has not is let go.
---@param o seam.Outline
---@param same fun(id: string): string|nil
---@param m table the old model, whose ids the keys hold
function M.carry(o, same, m)
  local nodes = m.graph and m.graph.nodes or {}
  local function key_of(key)
    local parts = vim.split(key, '\n', { plain = true })
    for i, p in ipairs(parts) do
      if nodes[p] then
        parts[i] = same(p)
        if not parts[i] then
          return nil
        end
      end
    end
    return table.concat(parts, '\n')
  end
  local open = {}
  for key, v in pairs(o.open) do
    local k = key_of(key)
    if k then
      open[k] = v
    end
  end
  o.open = open
  o.cursor = o.cursor and key_of(o.cursor) or nil
end

--- The row with `key`, by index.
---@param rows seam.ORow[]
---@param key string|nil
---@return integer|nil
function M.find(rows, key)
  for i, r in ipairs(rows) do
    if r.key == key then
      return i
    end
  end
end

--- Open the folders and the file down to `target`, a node id, a file's
--- path or a folder's, and put the cursor on it, in whichever order; a
--- function or value of a kind the files do not list, that kind listed
--- too, and one kept to its file, not exports only. A folder inside a
--- chain of lone folders is the chain's row; a file or folder in a sorted
--- order, the tree again, the sorted list holding none. False when the
--- tree has no row for it.
---@param m table
---@param o seam.Outline
---@param target string
---@return boolean
function M.reveal(m, o, target)
  local node = m.graph and m.graph.nodes[target]
  if node and node.kind == 'module' then
    target, node = node.path, nil
  end
  local path = node and node.path or target
  local key = files(m)[path] and ('f:' .. path .. (node and ('\n' .. node.id) or ''))
  local opens = {}
  for _, it in ipairs(walk(m)) do
    local full = M.full(it)
    if it.kind == 'dir' then
      if path:sub(1, #full + 1) == full .. '/' then
        opens[#opens + 1] = 'd:' .. it.path
      elseif not key and (full == path or full:sub(1, #path + 1) == path .. '/') and (it.path == path or path:sub(1, #it.path + 1) == it.path .. '/') then
        key = 'd:' .. it.path
      end
    end
  end
  if not key then
    return false
  end
  -- the sorted list holds no files or folders
  if not node then
    o.order = 'tree'
  end
  for _, k in ipairs(opens) do
    o.open[k] = true
  end
  if node then
    o.open['f:' .. path] = true
    -- asked for by name, its kind is listed from now on, and kept ones too
    o.shows[KIND_KEY[node.kind]] = true
    if not node.exported then
      o.shows.e = nil
    end
  end
  o.cursor = key
  return true
end

-- the innermost layer with anything open: the calls open under functions,
-- else the files open, else the open folders with no open folder in them
local function innermost(rows)
  local calls, files_, dirs = {}, {}, {}
  -- the last open folder, no open one under it so far
  local lone
  for _, r in ipairs(rows) do
    if r.kind == 'dir' and lone and r.depth <= lone.depth then
      dirs[#dirs + 1], lone = lone, nil
    end
    if r.open then
      if r.kind == 'dir' then
        lone = r
      else
        local t = r.kind == 'file' and files_ or calls
        t[#t + 1] = r
      end
    end
  end
  dirs[#dirs + 1] = lone
  return #calls > 0 and calls or #files_ > 0 and files_ or dirs
end

-- the outermost layer with anything closed: the folders closed, else, with
-- every folder open, the files
local function outermost(rows)
  local files_, dirs = {}, {}
  for _, r in ipairs(rows) do
    -- the files left out for their kinds are asked for one part at a time, with `l`
    if r.can_open and not r.open and not r.rest and (r.kind == 'dir' or r.kind == 'file') then
      local t = r.kind == 'dir' and dirs or files_
      t[#t + 1] = r
    end
  end
  return #dirs > 0 and dirs or files_
end

--- What the folding keys do, the cursor on row `i` of `rows`, those shown.
--- A layer at a time over the whole tree, each press one that shows: `-`
--- closes the innermost, the calls open under functions, then every file,
--- then the folders with no open folder in them, then the ones those are
--- in, up to the top; `+` opens the outermost, every folder shown closed,
--- then, once no folder is, every file. All at once: `zM` closes every
--- folder and file, `zR` opens them. No key here opens a function's calls, which have
--- no end: `l` does. The cursor stays on its row, or goes to the nearest
--- above it still shown. Nil when there was nothing to do.
---@param m table
---@param o seam.Outline
---@param rows seam.ORow[]
---@param i integer
---@param k '-'|'+'|'zM'|'zR'
---@return 'redraw'|nil
function M.fold(m, o, rows, i, k)
  local row = rows[i]
  if not row then
    return nil
  end
  if k == '-' or k == '+' then
    local layer = k == '-' and innermost(rows) or o.order ~= 'used' and o.order ~= 'calls' and outermost(rows) or {}
    if #layer == 0 then
      return nil
    end
    for _, r in ipairs(layer) do
      o.open[r.key] = k == '+'
    end
    if k == '-' and layer[1].kind == 'file' then
      -- and those open in folders closed over them, which `+` would else show again
      for key, open in pairs(o.open) do
        if open and key:match '^f:[^\n]*$' then
          o.open[key] = false
        end
      end
    end
  else
    local to = k == 'zR'
    for _, it in ipairs(o.order == 'tree' and walk(m) or {}) do
      o.open[(it.kind == 'dir' and 'd:' or 'f:') .. it.path] = to
    end
    for _, key in ipairs(o.order == 'read' and require('seam.reading').keys(m, o, to) or {}) do
      o.open[key] = to
    end
    for _, r in ipairs(to and {} or rows) do
      if r.kind == 'fn' and r.open then
        o.open[r.key] = false
      end
    end
  end
  local shown = {}
  for _, r in ipairs(M.rows(m, o)) do
    shown[r.key] = r
  end
  local j = i
  while j do
    local r, over = rows[j], M.parent(rows, j)
    -- a row gone is none of the outline's: it is there while what it hangs from is open
    if shown[r.key] or (r.kind == 'gone' and (not over or (shown[rows[over].key] or {}).open)) then
      break
    end
    j = over
  end
  o.cursor = j and rows[j].key or o.cursor
  return 'redraw'
end

-- The key of the row in `rows` that has what `row` stood for, the kinds shown being others now: the
-- row of the files left out, or out of it the first of its files that is shown.
local function moved_to(rows, row)
  local files_ = row.files or { row.path }
  for _, r in ipairs(rows) do
    if (r.rest and vim.tbl_contains(r.files, files_[1])) or (row.rest and r.kind ~= 'dir' and vim.tbl_contains(files_, r.path)) then
      return r.key
    end
  end
end

--- What a key does to the outline, the cursor on row `i` of `rows`: `l`
--- opens the row, or goes into it when open; `h` closes it, or goes to the
--- row it hangs from; `s` the next order, the cursor on its row there,
--- else on what it stands for: from the tree on a file, its first
--- declaration in the list, on a folder the list's first; back to the
--- tree, its file opened; `#` the
--- tree's counts on or off; `f` `t` `v` a kind a file lists on or off, or
--- exports only (M.SHOWS). Says what the screen does next: draw the rows
--- again, or move the cursor to `o.cursor`.
---@param m table
---@param o seam.Outline
---@param rows seam.ORow[]
---@param i integer
---@param k 'l'|'h'|'s'|'#'|'f'|'t'|'v'|'e'
---@return 'redraw'|'move'|nil
---@return seam.ORow[]|nil rows those to draw, when it has made them
function M.key(m, o, rows, i, k)
  local row = rows[i]
  for _, kd in ipairs(M.SHOWS) do
    if k == kd.key then
      o.shows[k] = not o.shows[k]
      -- the cursor on its row, else on the nearest above it still shown
      local after, j = M.rows(m, o), row and i
      while j and not M.find(after, rows[j].key) do
        j = M.parent(rows, j)
      end
      o.cursor = j and rows[j].key or row and moved_to(after, row) or o.cursor
      return 'redraw', after
    end
  end
  if k == '#' then
    if o.order ~= 'tree' then
      return nil
    end
    o.counts = not o.counts or nil
    return 'redraw'
  end
  if k == 's' then
    local was = o.order
    local at = vim.fn.index(M.ORDERS, o.order) + 1
    o.order = M.ORDERS[at % #M.ORDERS + 1]
    if not row then
      return 'redraw'
    end
    o.cursor = row.key
    if o.order == 'tree' then
      -- its file in the tree, open, the folders above it too
      local path = row.key:match '^f:([^\n]*)'
      if path and M.reveal(m, o, path) then
        o.open['f:' .. path] = true
        o.cursor = row.key
      end
    elseif was == 'tree' and (row.kind == 'dir' or row.kind == 'file') then
      local list = M.rows(m, o)
      o.cursor = list[1] and list[1].key
      local pre = 'f:' .. row.path .. '\n'
      for _, r in ipairs(row.kind == 'file' and list or {}) do
        if r.key:sub(1, #pre) == pre then
          o.cursor = r.key
          break
        end
      end
    end
    return 'redraw'
  end
  if not row then
    return nil
  end
  if k == 'l' then
    if row.can_open and not row.open then
      o.open[row.key] = true
      o.cursor = row.key
      return 'redraw'
    elseif row.open and rows[i + 1] and rows[i + 1].depth > row.depth then
      o.cursor = rows[i + 1].key
      return 'move'
    end
  elseif k == 'h' then
    if row.open then
      o.open[row.key] = false
      o.cursor = row.key
      return 'redraw'
    end
    local p = M.parent(rows, i)
    if p then
      o.cursor = rows[p].key
      return 'move'
    end
  end
  return nil
end

return M
