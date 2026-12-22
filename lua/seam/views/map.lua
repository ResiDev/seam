-- The Map view: two displays on every kind of row, folder and type, each
-- what the row calls above, the row, its callers below (seam.map.flow),
-- drawn from the call graph and the types; folder with T off today's both
-- ways, names only (seam.map.both); and on a function, a file or a folder
-- a third, library: each library it takes from above, its names, where. Each row's groups opened and closed by
-- hand, all of them open or closed, their order and T kept in st.map; the keys that act on it, l T J, and what is under the cursor
-- (seam.map.keys); the name under the cursor told at the foot (seam.foot).
local api = vim.api
local data = require 'seam.map.data'
local draw = require 'seam.draw'
local fold = require 'seam.map.fold'
local graph = require 'seam.graph'
local outline = require 'seam.outline'
local st = require 'seam.state'
local tv = require 'seam.typesview'
local types_view = require 'seam.views.types'
local M = {}

M.DISPLAYS = { 'folder', 'type', 'library' }

local row = draw.row

---------------------------------------------------------------- the row

-- a name in the code through its type
local function subject(x)
  return x and x.kind == 'name' and x.as_type or x
end

--- Has the Map something for the row?
---@param m table
---@param x seam.ORow|nil
---@return boolean
function M.has(m, x)
  x = subject(x)
  if not (x and m and m.graph) then
    return false
  end
  if x.kind == 'type' then
    return m.flows ~= nil and m.flows[x.name] ~= nil
  end
  return x.kind == 'fn' or x.kind == 'file' or x.kind == 'dir'
end

local function dir_of(x)
  return outline.full(x.item)
end

--- The displays the row has: library on a function, a file or a folder.
---@param x seam.ORow
---@return string[]
function M.displays(x)
  x = subject(x)
  return x and x.kind == 'type' and { 'folder', 'type' } or M.DISPLAYS
end

local function dir_label(x)
  return (x.item.segs and table.concat(x.item.segs, '/') or dir_of(x):match '[^/]+$') .. '/'
end

--- What the Map keeps for the session: each row's groups; `types`, T;
--- `all`, every group open or closed on every row, nil as many open as
--- fit; `by_name`, the groups A to Z, not the most names first.
---@return { rows: table<string, table>, types: boolean, all: 'open'|'shut'|nil, by_name: boolean|nil }
function M.kept()
  st.map = st.map or { rows = {}, types = false }
  return st.map
end

--- What the Map keeps for a row: the groups opened (true) and closed
--- (false) by hand, by `left:` or `right:` and their key, whatever fits.
---@param x seam.ORow
---@return { open: table<string, boolean> }
function M.state(x)
  M.kept()
  local k = subject(x).key or ''
  st.map.rows[k] = st.map.rows[k] or { open = {} }
  return st.map.rows[k]
end

-- the rows a side may take before its smallest groups close: the pane's,
-- less the foot's least share, so a Map that fits is not under it
local function budget(ctx)
  if not ctx.height then
    return nil
  end
  return ctx.height - math.ceil(ctx.height * require('seam.foot').SHARE)
end

--- Is T on: the folder display with each signature, or names only, as it
--- opens?
---@return boolean
function M.types_on()
  return st.map ~= nil and st.map.types == true
end

---------------------------------------------------------------- facts

-- an object written in full when short, else as the names of its fields,
-- their types in the foot
local function object(t)
  if t:sub(1, 1) ~= '{' or #t <= 30 then
    return t
  end
  local ns = {}
  for _, p in ipairs(tv.parts(t)) do
    p = p:gsub('^readonly%s+', '')
    ns[#ns + 1] = p:match '^([%w_$]+%??)%s*[:(<]' or p:match '^%b[]' or p
  end
  return '{ ' .. table.concat(ns, ', ') .. ' }'
end

-- what a function takes and gives as the Map writes them
local function sig_text(C, id)
  local f = types_view.fn_of(C, id, 'map:' .. id)
  if not f then
    return nil
  end
  local parts = {}
  for i, p in ipairs(f.sig.params) do
    parts[i] = object(p.type and tv.bound(tv.simple(p.type), f.sig.tparams) or p.name)
  end
  return table.concat(parts, ', '), object(f.gives)
end

-- text as pieces coloured as a signature is: types, builtins, the rest
local BUILTIN = { string = 1, number = 1, boolean = 1, unknown = 1, void = 1, never = 1, any = 1, undefined = 1, null = 1 }
-- with `dim`, all but the types dim, as what a function takes is written;
-- each type a name for the foot, as the file `from` names it
local function tsegs(text, dim, hit, from)
  local out, i = {}, 1
  local rest = dim and 'SeamLabel' or 'SeamText'
  for a, w, b in text:gmatch '()([%a_$][%w_$]*)()' do
    if a > i then
      out[#out + 1] = { text:sub(i, a - 1), rest, hit }
    end
    local hl = BUILTIN[w] and (dim and 'SeamLabel' or '@type.builtin') or w:match '^%u' and 'SeamType' or rest
    local whit = hit or (from and hl == 'SeamType' and { kind = 'type', name = w, from = { path = from }, sig = true }) or nil
    out[#out + 1] = { w, hl, whit }
    i = b
  end
  if i <= #text then
    out[#out + 1] = { text:sub(i), rest, hit }
  end
  return out
end

local function cat(...)
  local out = {}
  for _, l in ipairs { ... } do
    vim.list_extend(out, l)
  end
  return out
end

---------------------------------------------------------------- the sides

-- the line `from` calls `to` on, its first
local function call_line(m, from, to)
  for _, c in ipairs(m.graph.down[from] or {}) do
    if c.to == to then
      return c.line
    end
  end
end

---@class seam.MapEntry
---@field id string the function named
---@field path string the file it is gathered under
---@field at { path: string, line: integer, inside: string }|nil the call, where it is and what it sits in
---@field dim boolean|nil a test

-- where the call `from` → `to` is
local function at_of(m, from, to)
  local line = call_line(m, from, to)
  local n = m.graph.nodes[from]
  return line and { path = n.path, line = line, inside = data.label(n) } or nil
end

--- What the row calls or makes, above, and who calls or takes it, below:
--- a function's calls and callers, tests last and dim; a type's makers and
--- takers; a folder's or a file's calls out across its edge, then the calls
--- in, each with what of it they call, under the caller's file.
---@param x seam.ORow
---@param m table
---@return seam.MapEntry[], seam.MapEntry[]
local function sides(x, m)
  local g = m.graph
  local top, bottom = {}, {}
  if x.kind == 'fn' then
    for _, id in ipairs(data.calls(m, x.id)) do
      top[#top + 1] = { id = id, path = g.nodes[id].path, at = at_of(m, x.id, id) }
    end
    if g.nodes[x.id].kind == 'value' then
      for _, id in ipairs(outline.users(m, x.id, graph.visible(m, 'up'))) do
        bottom[#bottom + 1] = { id = id, path = g.nodes[id].path }
      end
      return top, bottom
    end
    local callers, tests = data.callers(m, x.id)
    for _, list in ipairs { { callers }, { tests, true } } do
      for _, id in ipairs(list[1]) do
        bottom[#bottom + 1] = { id = id, path = g.nodes[id].path, at = at_of(m, id, x.id), dim = list[2] }
      end
    end
  elseif x.kind == 'type' then
    local makers, takers = data.flow(m, x.name)
    for _, id in ipairs(makers) do
      top[#top + 1] = { id = id, path = g.nodes[id].path }
    end
    for _, id in ipairs(takers) do
      bottom[#bottom + 1] = { id = id, path = g.nodes[id].path }
    end
  else
    local into, outs = data.crossing(m, data.within(x.kind == 'dir' and outline.full(x.item) or x.path))
    local function across(list, edges, file_end)
      local seen = {}
      for _, e in ipairs(edges) do
        local p = g.nodes[e[file_end]].path
        if not seen[p .. '\n' .. e.to] then
          seen[p .. '\n' .. e.to] = true
          list[#list + 1] = { id = e.to, path = p, at = at_of(m, e.from, e.to) }
        end
      end
    end
    across(top, outs, 'to')
    across(bottom, into, 'from')
  end
  return top, bottom
end

-- the file the Map's folders are named from
local function home_of(x, m)
  if x.kind == 'dir' then
    return outline.full(x.item) .. '/x'
  end
  return x.kind == 'fn' and m.graph.nodes[x.id].path or x.path
end

-- a folder as a head writes it: a package's top without ` files`
local function folder_text(f)
  return (f:gsub(' files$', ''))
end

---------------------------------------------------------------- the displays

-- what each side of the folder and type displays is to the row, over it:
-- above or left, below or right
local function side_labels(x, m)
  if x.kind == 'type' then
    return { 'made by', 'taken by' }
  end
  return { 'built from', 'used by' }
end

-- folder with T off: today's both ways, names only, each side by folder
-- and file
local function names_display(x, m, ctx, top, bottom, centre)
  local both = require 'seam.map.both'
  local s = M.state(x)
  local home = home_of(x, m)
  local function items(list)
    local out = {}
    for _, e in ipairs(list) do
      local n = m.graph.nodes[e.id]
      out[#out + 1] = {
        folder = data.where(m, e.path, home),
        dir = e.path:match '^(.*)/[^/]*$',
        path = e.path,
        last = e.dim,
        segs = { { data.label(n), e.dim and 'SeamLabel' or 'SeamMapFn', { kind = 'fn', id = e.id, at = e.at } } },
      }
    end
    return out
  end
  local left, right = items(top), items(bottom)
  -- the widest the side is, its folders open or closed
  local function need(list)
    local n = 0
    for _, b in ipairs { math.huge, 0 } do
      for _, l in ipairs(both.side(list, math.huge, { budget = b, side = 'left' })) do
        local w = 0
        for _, sg in ipairs(l.segs) do
          w = w + api.nvim_strwidth(sg[1])
        end
        n = math.max(n, w + (l.indent or 0))
      end
    end
    return n
  end
  local w = ctx.width - 2
  local cw = api.nvim_strwidth(centre[1][1])
  -- a pane too narrow for both sides whole beside the row: the row's flow down, names only
  if need(left) + need(right) > w - cw - 12 then
    return nil
  end
  local rl, rr = both.rooms(need(left), need(right), w, cw)
  local L = both.side(left, rl, { budget = budget(ctx), open = s.open, all = st.map.all, by_name = st.map.by_name, side = 'left' })
  local R = both.side(right, rr, { budget = budget(ctx), open = s.open, all = st.map.all, by_name = st.map.by_name, side = 'right' })
  return both.draw(L, R, centre, side_labels(x, m))
end

-- what a type's head stands for: the first type of the repo it names
local function type_hit(m, text)
  for w in text:gmatch '[%a_$][%w_$]*' do
    if m.flows and m.flows[w] then
      return { kind = 'type', name = w }
    end
  end
end

-- the rank of a type's head: the repo's types first, builtins, nothing last
local function type_rank(m, k)
  if k == 'void' or k == '?' then
    return 2
  end
  return type_hit(m, k) and 0 or 1
end

-- the room between what a function takes and what it gives
local GAP = '   '
-- the names a closed group of the type display says before `+N more`
local NAMES = 3

--- folder and type: the row's calls above, gathered under a folder or the
--- type each gives, the row, its callers below gathered the same way.
local function flow_display(x, m, ctx, C, by, top, bottom, centre_name, bare)
  local flow = require 'seam.map.flow'
  local s = M.state(x)
  local home = home_of(x, m)
  local fn = x.kind == 'fn'
  local sigs = {}
  local function sig(id)
    if sigs[id] == nil then
      local t, g = sig_text(C, id)
      sigs[id] = { t, g }
    end
    return sigs[id][1], sigs[id][2]
  end
  local function name(e)
    return { data.label(m.graph.nodes[e.id]), e.dim and 'SeamLabel' or 'SeamMapFn', { kind = 'fn', id = e.id, at = e.at } }
  end
  local function takes(e)
    if bare then
      return {}
    end
    local t = sig(e.id)
    return t and tsegs('(' .. t .. ')', true, nil, m.graph.nodes[e.id].path) or {}
  end
  local function gives(e)
    if bare then
      return {}
    end
    local _, g = sig(e.id)
    if not g then
      return {}
    elseif g == 'void' then
      return { { GAP .. 'nothing', 'SeamLabel' } }
    end
    return cat({ { GAP .. '→  ', 'SeamLabel' } }, tsegs(g, false, nil, m.graph.nodes[e.id].path))
  end
  -- the line each function is declared on in its file
  local function decl(e)
    return { ':' .. m.graph.nodes[e.id].line, 'SeamLabel' }
  end
  local function place(e)
    return { { folder_text(data.where(m, e.path, home)), 'SeamLabel' }, { e.path:match '[^/]+$', 'SeamText', { kind = 'file', path = e.path } }, decl(e) }
  end
  local function at_text(e)
    return e.at and { { e.at.path:match '[^/]+$', 'SeamText', { kind = 'file', path = e.at.path } }, { ':' .. e.at.line, 'SeamLabel' } } or place(e)
  end
  local function line_of(e)
    return e.at and e.at.line or m.graph.nodes[e.id].line
  end
  -- the side's entries in groups, the one with the most first or A to Z:
  -- by folder, each in file then line order; by type, the repo's first,
  -- each in the order the body calls them
  local function groups(list, is_top)
    local out, at = {}, {}
    for _, e in ipairs(list) do
      local k
      if by == 'type' then
        local _, g = sig(e.id)
        k = g or '?'
      else
        k = data.where(m, e.path, home)
      end
      local grp = at[k]
      if not grp then
        grp = { key = k, list = {}, i = #out + 1, dir = e.path:match '^(.*)/[^/]*$' }
        at[k] = grp
        out[#out + 1] = grp
      end
      table.insert(grp.list, e)
    end
    table.sort(out, function(a, b)
      if by == 'type' then
        local ra, rb = type_rank(m, a.key), type_rank(m, b.key)
        if ra ~= rb then
          return ra < rb
        end
      end
      if st.map.by_name then
        return fold.before(a.key, b.key)
      end
      return #a.list > #b.list or (#a.list == #b.list and a.i < b.i)
    end)
    local res = {}
    for _, grp in ipairs(out) do
      table.sort(grp.list, function(a, b)
        if by == 'folder' and a.path ~= b.path then
          return fold.before(a.path, b.path)
        end
        if a.dim ~= b.dim then
          return not a.dim
        end
        return line_of(a) < line_of(b)
      end)
      local head, closed
      if by == 'type' then
        -- open, the type alone over its lines, each ending in it; closed,
        -- the names that give it back and the type: `a(), b() +2 more  →  T`
        head = grp.key == 'void' and { { 'nothing', 'SeamLabel' } }
          or grp.key == '?' and { { 'no type written', 'SeamLabel' } }
          or tsegs(grp.key, false, type_hit(m, grp.key))
        closed = {}
        for i, e in ipairs(grp.list) do
          if i > NAMES then
            closed[#closed + 1] = { ' +' .. (#grp.list - NAMES) .. ' more', 'SeamLabel' }
            break
          end
          if i > 1 then
            closed[#closed + 1] = { ', ', 'SeamLabel' }
          end
          local n = name(e)
          closed[#closed + 1] = { draw.shape(m.graph.nodes[e.id]), n[2], n[3] }
        end
        closed = cat(closed, { { '  →  ', 'SeamLabel' } }, head)
      else
        head = { { folder_text(grp.key), 'SeamBold', grp.dir and { kind = 'dir', path = grp.dir } or nil } }
      end
      -- where it is and its name in columns, its signature straight after
      local items, prev, files = {}, nil, {}
      for _, e in ipairs(grp.list) do
        local cols, tail
        if by == 'folder' and is_top then
          -- its file once, then each function's line after it
          local file = e.path:match '[^/]+$'
          local f = e.path ~= prev and { { file, 'SeamText', { kind = 'file', path = e.path } }, decl(e) }
            or { { string.rep(' ', vim.fn.strchars(file)) }, decl(e) }
          cols, tail = { f, { name(e) } }, cat(takes(e), gives(e))
        elseif by == 'folder' then
          cols, tail = { at_text(e), { name(e) } }, cat(takes(e), gives(e))
        elseif is_top then
          cols, tail = { place(e), { name(e) } }, cat(takes(e), gives(e))
        else
          cols, tail = { at_text(e), { name(e) } }, cat(takes(e), gives(e))
        end
        -- by folder an empty row between the files the calls are in
        local gap = by == 'folder' and is_top and prev ~= nil and e.path ~= prev
        prev = e.path
        files[e.path] = true
        items[#items + 1] = { cols = cols, tail = tail, gap = gap }
      end
      res[#res + 1] = { head = head, closed = closed, items = items, key = grp.key, files = vim.tbl_count(files) }
    end
    return res
  end
  local centre
  if fn and bare then
    centre = { segs = { { centre_name, 'SeamMapFnBold' } }, from = 1 }
  elseif fn then
    local t, g = sig(x.id)
    local segs = {}
    if t then
      segs = cat(tsegs('(' .. t .. ')', false, nil, x.path), { { ' → ', 'SeamLabel' } })
    end
    segs[#segs + 1] = { centre_name, 'SeamMapFnBold' }
    local from = #segs
    if g then
      segs = cat(segs, { { ' → ', 'SeamLabel' } }, tsegs(g, false, nil, x.path))
    end
    centre = { segs = segs, from = from }
  else
    centre = { segs = { { centre_name, x.kind == 'type' and 'SeamTypeBold' or 'SeamBold' } } }
  end
  return flow.draw(
    groups(top, true),
    centre,
    groups(bottom, false),
    { width = ctx.width - 2, height = budget(ctx), open = s.open, all = st.map.all, labels = side_labels(x, m) }
  )
end

-- where a row holds a line of the code: in a function's lines, in its
-- file, in its folder
local function holds(x, m)
  if x.kind == 'fn' then
    local n = m.graph.nodes[x.id]
    return function(path, line)
      return path == n.path and n.line <= line and line <= (n.end_line or n.line)
    end
  end
  local inside = data.within(x.kind == 'dir' and dir_of(x) or x.path)
  return function(path)
    return inside(path)
  end
end

--- library: each library the row takes from a head, the most used first or
--- A to Z, its names the same,
--- a line down through them into the row; under it each name taken from
--- it, the name once, then the functions using it, the file once and the
--- line each first uses it on, tests dim and last, outside a function the
--- declaration holding it; on a function each name
--- and every line using it. Closed, a library is one line: how many names
--- in how many files.
local function library_display(x, m, ctx, label, names)
  local flow = require 'seam.map.flow'
  local home = home_of(x, m)
  local fn = x.kind == 'fn'
  local s = M.state(x)
  if st.map.by_name then
    names = vim.list_slice(names)
    table.sort(names, function(a, b)
      if a.library ~= b.library then
        return fold.before(a.library, b.library)
      end
      return fold.before(a.name, b.name)
    end)
  end
  -- the names gathered under their library, in the order they come
  local groups, of = {}, {}
  for _, l in ipairs(names) do
    local g = of[l.library]
    if not g then
      g = { head = { { l.library, 'SeamText' } }, items = {}, key = l.library, names = 0, paths = {} }
      of[l.library] = g
      groups[#groups + 1] = g
    end
    g.names = g.names + 1
    local u1 = l.uses[1]
    local name = {
      {
        l.name,
        l.name:match '^%u' and 'SeamType' or 'SeamMapFn',
        {
          kind = l.name:match '^%u' and 'type' or 'value',
          name = l.name,
          from = { path = u1.path, line = u1.line, col = u1.col - 1 },
        },
      },
    }
    for _, u in ipairs(l.uses) do
      g.paths[u.path] = true
    end
    if fn then
      local tail = {}
      for i, u in ipairs(l.uses) do
        tail[#tail + 1] =
          { (i > 1 and ' ' or '') .. ':' .. u.line, 'SeamLabel', { kind = 'fn', id = x.id, at = { path = u.path, line = u.line, inside = label } } }
      end
      g.items[#g.items + 1] = { cols = { name }, tail = tail }
    else
      -- each function once, at its first use; tests last
      local firsts, seen = {}, {}
      for _, u in ipairs(l.uses) do
        local k = u.id or u.path
        if not seen[k] then
          seen[k] = true
          firsts[#firsts + 1] = u
        end
      end
      table.sort(firsts, function(a, b)
        if a.test ~= b.test then
          return not a.test
        end
        return a.path < b.path or (a.path == b.path and a.line < b.line)
      end)
      local prev
      for i, u in ipairs(firsts) do
        -- in a folder from it, as the tree under it names it
        local file = x.kind == 'dir' and u.path:sub(#dir_of(x) + 2) or data.short(m, u.path, home)
        local n = u.id and m.graph.nodes[u.id]
        local at = { ':' .. u.line, 'SeamLabel' }
        local where = u.path ~= prev and { { file, u.test and 'SeamLabel' or 'SeamText', { kind = 'file', path = u.path } }, at }
          or { { string.rep(' ', vim.fn.strchars(file)) }, at }
        prev = u.path
        local who = n
            and {
              {
                data.label(n),
                u.test and 'SeamLabel' or 'SeamMapFn',
                { kind = 'fn', id = n.id, at = { path = u.path, line = u.line, inside = data.label(n) } },
              },
            }
          -- outside a function, the declaration holding it: `export const
          -- list = query({ ... })`, `interface Props`
          or u.top and { { u.top, u.test and 'SeamLabel' or 'SeamText', { kind = 'file', path = u.path } } }
          or { { '(top level)', 'SeamLabel' } }
        g.items[#g.items + 1] = { cols = { i == 1 and name or { { '' } }, where, who } }
      end
    end
  end
  for _, g in ipairs(groups) do
    g.files, g.paths = vim.tbl_count(g.paths), nil
  end
  local hl = fn and 'SeamMapFnBold' or 'SeamBold'
  return flow.draw(groups, { segs = { { label, hl } } }, {}, { width = ctx.width - 2, height = budget(ctx), open = s.open, all = st.map.all })
end

--- The Map of `x` in `display`, rows under it left for the foot to stand
--- over.
---@param out table[]
---@param x seam.ORow
---@param m table
---@param display string
---@param ctx seam.ViewCtx
function M.draw(out, x, m, display, ctx)
  x = subject(x)
  if display == 'library' and x.kind ~= 'type' then
    if not m.libs then
      out[#out + 1] = row():add(' the index is older than libraries: :Seam! indexes it again', 'SeamLabel')
      return
    end
    local names = data.libraries(m, holds(x, m))
    if #names == 0 then
      out[#out + 1] = row():add(' it takes nothing from a library', 'SeamLabel')
      return
    end
    local label = x.kind == 'fn' and data.label(m.graph.nodes[x.id]) or x.kind == 'dir' and dir_label(x) or data.short(m, x.path, x.path)
    vim.list_extend(out, library_display(x, m, ctx, label, names))
    for _ = 1, require('seam.foot').MAX do
      out[#out + 1] = row()
    end
    return
  end
  local top, bottom = sides(x, m)
  if #top == 0 and #bottom == 0 then
    local value = x.kind == 'fn' and m.graph.nodes[x.id].kind == 'value'
    out[#out + 1] = row():add(value and ' nothing uses it and it calls nothing' or ' nothing calls it and it calls nothing', 'SeamLabel')
    return
  end
  local label
  if x.kind == 'fn' then
    label = data.label(m.graph.nodes[x.id])
  elseif x.kind == 'type' then
    label = x.name
  else
    label = x.kind == 'dir' and dir_label(x) or data.short(m, x.path, x.path)
  end
  local rows
  if display == 'folder' and not M.types_on() then
    local hl = x.kind == 'fn' and 'SeamMapFnBold' or x.kind == 'type' and 'SeamTypeBold' or 'SeamBold'
    rows = names_display(x, m, ctx, top, bottom, { { label, hl } }) or flow_display(x, m, ctx, nil, 'folder', top, bottom, label, true)
  else
    local C = types_view.context(m, ctx, x.kind == 'dir' and dir_of(x) or x.path)
    rows = flow_display(x, m, ctx, C, display == 'type' and 'type' or 'folder', top, bottom, label)
  end
  vim.list_extend(out, rows)
  for _ = 1, require('seam.foot').MAX do
    out[#out + 1] = row()
  end
end

--- What the pane's head says of the row in the Map.
---@param m table
---@param x seam.ORow
---@return string|nil
function M.count(m, x)
  x = subject(x)
  if not M.has(m, x) then
    return nil
  end
  if x.kind == 'fn' then
    if m.graph.nodes[x.id].kind == 'value' then
      return ('used by %d, built from %d'):format(#outline.users(m, x.id, graph.visible(m, 'up')), #data.calls(m, x.id))
    end
    local callers, tests = data.callers(m, x.id)
    return ('used by %d, built from %d'):format(#callers + #tests, #data.calls(m, x.id))
  elseif x.kind == 'type' then
    local makers, takers = data.flow(m, x.name)
    return ('made by %d, taken by %d'):format(#makers, #takers)
  end
  local into, outs = data.crossing(m, data.within(x.kind == 'dir' and dir_of(x) or x.path))
  local function files(list, side)
    local t = {}
    for _, e in ipairs(list) do
      t[m.graph.nodes[e[side]].path] = true
    end
    return vim.tbl_count(t)
  end
  return ('used by %s, built from %s'):format(draw.plural(files(into, 'from'), 'file'), draw.plural(files(outs, 'to'), 'file'))
end

--- A name in the code seen through its type.
M.subject = subject

return M
