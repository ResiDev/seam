-- The reading list, `gx`: every file the range changed, once, in the order
-- worth reading: the code that changed most and is used most first, then
-- tests, the files that are not TypeScript, those a tool writes, and those
-- where only comments or blank lines changed. Nothing git names is left
-- out but what the filter hides, and that is counted. `x` ticks a file off
-- as read: kept on disk by what the file was and is, so a tick holds from
-- one session to the next and is gone once either end changes.
local changes = require 'seam.changes'
local code = require 'seam.code'
local graph = require 'seam.graph'
local index = require 'seam.index'
local outline = require 'seam.outline'
local signs = require 'seam.signs'
local st = require 'seam.state'
local M = {}

--- The list's parts, in its order; the first needs no title.
M.GROUPS = {
  { key = 'code', title = 'Code' },
  { key = 'tests', title = 'Tests' },
  { key = 'other', title = 'Not TypeScript' },
  { key = 'generated', title = 'Written by a tool' },
  { key = 'comments', title = 'Only comments or blank lines' },
}

-- how long working out the order may hold the screen at a time, in ms
M.BUDGET = 60

---------------------------------------------------------------- what a file's change is

-- a comment a tool reads: a change to one is a change to what runs or is checked
local DIRECTIVES = { '@ts%-', 'eslint', 'oxlint', 'biome%-', 'prettier%-', 'fallow%-', '__PURE__', 'istanbul', 'c8 ', 'webpack', '@vite', '@jsx', '^///' }
local function directive(text)
  for _, d in ipairs(DIRECTIVES) do
    if text:find(d) then
      return true
    end
  end
  return false
end

local queries = {}
local function comments(lang)
  if queries[lang] == nil then
    local ok, q = pcall(vim.treesitter.query.parse, lang, '(comment) @c')
    queries[lang] = ok and q or false
  end
  return queries[lang]
end

--- A version's lines with its comments out, and the lines then blank; as
--- it is when treesitter does not read it.
---@param key string|nil
---@return string
function M.bare(key)
  local lines = vim.list_slice(changes.lines(key))
  local root, text = nil, nil
  if key then
    root, text = code.tree(key)
  end
  local q = root and comments(code.file(key).lang)
  if q then
    local at = {}
    for _, node in q:iter_captures(root, text) do
      if not directive(vim.treesitter.get_node_text(node, text)) then
        local up = node:parent()
        -- `{/* … */}` in JSX goes with its braces
        node = up and up:type() == 'jsx_expression' and up:named_child_count() == 1 and up or node
        at[#at + 1] = { node:range() }
      end
    end
    -- from the last, so the ones before are where they were
    for i = #at, 1, -1 do
      local sr, sc, er, ec = unpack(at[i])
      if sr == er then
        lines[sr + 1] = lines[sr + 1]:sub(1, sc) .. lines[sr + 1]:sub(ec + 1)
      else
        lines[sr + 1] = lines[sr + 1]:sub(1, sc)
        for l = sr + 2, er do
          lines[l] = ''
        end
        lines[er + 1] = (lines[er + 1] or ''):sub(ec + 1)
      end
    end
  end
  local out = {}
  for _, l in ipairs(lines) do
    l = l:gsub('%s+$', '')
    if l ~= '' then
      out[#out + 1] = l
    end
  end
  return table.concat(out, '\n')
end

local LOCKS = {
  ['pnpm-lock.yaml'] = true,
  ['package-lock.json'] = true,
  ['yarn.lock'] = true,
  ['bun.lock'] = true,
  ['bun.lockb'] = true,
  ['Cargo.lock'] = true,
}

--- Does a tool write this file?
---@param path string
---@return boolean
function M.generated(path)
  return LOCKS[path:match '[^/]+$'] == true or path:match '%.gen%.[cm]?[jt]sx?$' ~= nil or ('/' .. path):find('/_generated/', 1, true) ~= nil
end

---@class seam.Reading one changed file of the list
---@field path string
---@field group string its part, a key of GROUPS
---@field state 'new'|'changed'|'gone'
---@field lines integer the lines of code added and removed, comments and blank lines left out
---@field add integer
---@field del integer
---@field used integer the functions outside it that call into it

---@param m table
---@param C seam.Changes
---@param path string
---@return seam.Reading
local function entry(m, C, path)
  local other = C.others[path]
  if other then
    local group = M.generated(path) and 'generated' or 'other'
    return { path = path, group = group, state = other.state, lines = other.add + other.del, add = other.add, del = other.del, used = 0 }
  end
  local add, del = changes.stat(C, path)
  local e = { path = path, state = C.files[path], add = add, del = del, used = (outline.count(outline.fan(m), 'f:' .. path)) }
  if M.generated(path) then
    e.group, e.lines = 'generated', add + del
    return e
  end
  local a, d = changes.counted(M.bare(changes.key(C, path, 'from')), M.bare(changes.key(C, path, 'to')))
  e.lines = a + d
  -- a file new or gone is that, whatever is in it
  e.group = e.lines == 0 and e.state == 'changed' and 'comments' or index.is_test(path) and 'tests' or 'code'
  return e
end

--- How much there is to check in a file: the lines of code changed, times
--- the functions that call into it and itself.
---@param e seam.Reading
---@return integer
function M.weight(e)
  return e.lines * (1 + e.used)
end

---------------------------------------------------------------- the list

-- the paths of the range the filter lets through, and how many it hides
local function paths(m, C)
  local top, out, hidden = graph.visible(m, 'top'), {}, 0
  for _, list in ipairs { C.list, vim.tbl_keys(C.others) } do
    for _, p in ipairs(list) do
      if top(p) then
        out[#out + 1] = p
      else
        hidden = hidden + 1
      end
    end
  end
  table.sort(out)
  return out, hidden
end

--- The files changed, in the list's order; nil with how many are worked
--- out of how many while it is being made, a piece at a time, `done` called
--- once it is whole.
---@param m table
---@param C seam.Changes
---@param done? fun()
---@return seam.Reading[]|nil, integer, integer
function M.list(m, C, done)
  local L = C.reading
  if not (L and L.m == m and L.visible == m.visible) then
    L = { m = m, visible = m.visible, out = {}, at = 0 }
    L.paths, L.hidden = paths(m, C)
    C.reading = L
  end
  if L.whole then
    return L.out, #L.paths, #L.paths
  end
  local function some()
    local t0 = vim.uv.hrtime()
    while L.at < #L.paths and (vim.uv.hrtime() - t0) / 1e6 < M.BUDGET do
      L.at = L.at + 1
      L.out[L.at] = entry(m, C, L.paths[L.at])
    end
    if L.at < #L.paths then
      return false
    end
    local rank = {}
    for i, g in ipairs(M.GROUPS) do
      rank[g.key] = i
    end
    table.sort(L.out, function(a, b)
      if a.group ~= b.group then
        return rank[a.group] < rank[b.group]
      end
      local wa, wb = M.weight(a), M.weight(b)
      if wa ~= wb then
        return wa > wb
      end
      return a.path < b.path
    end)
    L.whole = true
    return true
  end
  if not L.going and some() then
    return L.out, #L.paths, #L.paths
  end
  if not L.going then
    L.going = true
    local function on()
      -- another range, or the model made again: its own list then
      if changes.get() ~= C or C.reading ~= L then
        return
      end
      if some() then
        if done then
          done()
        end
      else
        vim.defer_fn(on, 5)
      end
    end
    vim.defer_fn(on, 5)
  end
  return nil, L.at, #L.paths
end

--- How many changed files the filter hides from the list.
---@return integer
function M.hidden()
  local C = changes.get()
  return C and C.reading and C.reading.hidden or 0
end

-- a changed file's rows opened: its declarations that changed, in its order
local function decl_rows(m, C, path)
  local out, fns, types = {}, {}, {}
  for _, n in ipairs(m.graph and outline.by_file(m.graph)[path] or {}) do
    if n.kind ~= 'module' then
      fns[n.name] = fns[n.name] or n
    end
  end
  for _, t in ipairs(require('seam.written').types(path) or {}) do
    types[t.name] = t
  end
  for _, d in ipairs((changes.file(C, path) or { list = {} }).list) do
    local n, t = fns[d.name], types[d.name]
    local r
    if not d.state then
      r = nil
    elseif d.state == 'gone' then
      r = { key = 'f:' .. path .. '\n-' .. d.name, kind = 'gone', path = path, name = d.name, decl = d.from }
    elseif n then
      r = { key = 'f:' .. path .. '\n' .. n.id, kind = 'fn', path = path, id = n.id }
    elseif t then
      r = { key = 'f:' .. path .. '\ntype:' .. t.name, kind = 'type', path = path, name = t.name, line = t.line, end_line = t.end_line, decl_kind = t.kind }
    end
    if r then
      r.depth, r.can_open, r.open, r.seen = 1, false, false, false
      r.sign = signs.of(m, r, C)
      r.add, r.del = signs.stat(m, r, C)
      out[#out + 1] = r
    end
  end
  return out
end

local SIGN = { new = '+', changed = '~', gone = '_' }

--- The list as the tree's rows; nil with how far it is while it is made.
---@param m table
---@param o seam.Outline
---@param done? fun()
---@return seam.ORow[]|nil, integer|nil, integer|nil
function M.rows(m, o, done)
  local C = changes.get()
  if not C then
    return {}
  end
  local list, at, n = M.list(m, C, done)
  if not list then
    return nil, at, n
  end
  local out, last, count = {}, nil, {}
  for _, e in ipairs(list) do
    count[e.group] = (count[e.group] or 0) + 1
  end
  for _, e in ipairs(list) do
    local key = 'f:' .. e.path
    local gone, other = e.state == 'gone', C.others[e.path] ~= nil
    local r = {
      key = key,
      kind = gone and not other and 'gone' or other and 'other' or 'file',
      file = gone and not other or nil,
      name = e.path:match '[^/]+$',
      depth = 0,
      path = e.path,
      sign = SIGN[e.state],
      add = e.add,
      del = e.del,
      used = not other and e.used or nil,
      seen = false,
      can_open = not other and e.state == 'changed' and e.group ~= 'comments' and changes.count(C, e.path) > 0,
      group = e.group ~= last and e.group ~= 'code' and e.group or nil,
      in_group = count[e.group],
    }
    last = e.group
    r.open = r.can_open and o.open[key] == true
    out[#out + 1] = r
    if r.open then
      vim.list_extend(out, decl_rows(m, C, e.path))
    end
  end
  return out
end

---------------------------------------------------------------- ticks

local kept = {} ---@type table<string, table<string, integer>> by repo, what was read and when

local function store(root)
  return vim.fn.stdpath 'state' .. '/seam/read/' .. root:gsub('^/', ''):gsub('/', '%%') .. '.json'
end

local function load(root)
  local ok, t = pcall(function()
    return vim.json.decode(table.concat(vim.fn.readfile(store(root)), '\n'))
  end)
  return ok and type(t) == 'table' and t or {}
end

local function ticks(root)
  kept[root] = kept[root] or load(root)
  return kept[root]
end

-- ticks older than this are dropped as the next is made
local KEEP = 90 * 24 * 3600

-- what a file was and is: git's blob at the range's start, and its text now
local function mark(C, path)
  C.read_marks = C.read_marks or {}
  local k = C.read_marks[path]
  if not k then
    local now = 'gone'
    if (C.files[path] or (C.others[path] or {}).state) ~= 'gone' then
      local s = vim.uv.fs_stat(C.root .. '/' .. path)
      local f = s and s.size < 2e6 and io.open(C.root .. '/' .. path, 'rb')
      if f then
        now = vim.fn.sha256(f:read '*a')
        f:close()
      else
        now = s and (s.size .. ':' .. s.mtime.sec) or 'gone'
      end
    end
    k = path .. '\n' .. (C.blobs[path] or 'new') .. ':' .. now
    C.read_marks[path] = k
  end
  return k
end

--- Has the file been ticked off, as it was and as it is?
---@param path string
---@return boolean
function M.is_read(path)
  local C = changes.get()
  if not (C and (C.files[path] or C.others[path])) then
    return false
  end
  local t = ticks(C.root)
  return next(t) ~= nil and t[mark(C, path)] ~= nil
end

--- Tick the file off, or with `on` false take the tick away; what another
--- Neovim ticked meanwhile is kept.
---@param path string
---@param on boolean
function M.tick(path, on)
  local C = changes.get()
  if not C then
    return
  end
  -- its text now, not as it was when the list was made
  C.read_marks = C.read_marks or {}
  C.read_marks[path] = nil
  local t, now = load(C.root), os.time()
  for k, at in pairs(t) do
    if now - at > KEEP then
      t[k] = nil
    end
  end
  t[mark(C, path)] = on and now or nil
  kept[C.root] = t
  local file = store(C.root)
  vim.fn.mkdir(vim.fs.dirname(file), 'p')
  local part = file .. '.' .. vim.uv.os_getpid()
  vim.fn.writefile({ next(t) and vim.json.encode(t) or '{}' }, part)
  vim.uv.fs_rename(part, file)
end

--- How many files of the list are read, of how many.
---@return integer read, integer all
function M.progress()
  local C = changes.get()
  local L = C and C.reading
  local n = 0
  for _, e in ipairs(L and L.whole and L.out or {}) do
    n = n + (M.is_read(e.path) and 1 or 0)
  end
  return n, L and #L.paths or 0
end

--- The path of the changed file row `x` stands for or is in.
---@param x seam.ORow|nil
---@return string|nil
function M.path_of(x)
  local C = changes.get()
  local p = x and x.kind ~= 'dir' and x.key:match '^f:([^\n]*)'
  return p and C and (C.files[p] or C.others[p]) and p or nil
end

--- Is the reading list on the tree?
---@return boolean
function M.on()
  return st.outline ~= nil and st.outline.order == 'read'
end

return M
