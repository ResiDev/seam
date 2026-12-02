-- The model: a repo's index read from its JSON, one model a source, with the
-- filter applied; where indexes live, and making one with treesitter.
local filters = require 'seam.filter'
local st = require 'seam.state'
local types = require 'seam.types'
local M = {}

local ROOT = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h:h')
local LAB = ROOT .. '/lab'

--- Where a repo's index lives: the lab's own sources for its excalidraw copy,
--- else the cache, one directory a repo.
---@param root string
---@return string
function M.dir(root)
  if root == LAB .. '/excalidraw' then
    return LAB .. '/out'
  end
  return vim.fn.stdpath 'cache' .. '/seam/' .. root:gsub('^/', ''):gsub('/', '%%')
end

---@param m table
---@param path string
---@return string # the package, '.' outside every package
function M.pkg_of(m, path)
  local p = m.pkgcache[path]
  if p then
    return p
  end
  p = '.'
  for _, k in ipairs(m.pkgsorted) do
    if path:sub(1, #k + 1) == k .. '/' then
      p = k
      break
    end
  end
  m.pkgcache[path] = p
  return p
end

--- The extractor's format: 3 adds the call graph, `nodes` and their calls;
--- 4 the names taken from libraries, `libs`, and where each is named; 5
--- a library known by the repo's dependencies, not its tsconfig paths;
--- 6 each library use outside a function the top-level declaration
--- holding it, `top`; 7 else the title of the test holding it; 8 each
--- top-level value its own node, `kind = 'value'`, with what it calls; 9
--- each value's and type's `users`, the declarations at a file's top naming
--- it. An index older than this is made again when seam opens.
M.VERSION = 9

--- The format of the repo's treesitter index, 0 when there is none.
---@param root string
---@return integer
function M.version(root)
  local fh = io.open(M.dir(root) .. '/treesitter.json', 'r')
  if not fh then
    return 0
  end
  local s = fh:read '*a'
  fh:close()
  return tonumber(s:match '"version":%s*(%d+)') or 1
end

--- The call graph from the JSON's nodes: what each calls as written, and who
--- calls each, by the caller's path then line.
---@param list table[]
---@return seam.Graph
function M.graph(list)
  local g = { nodes = {}, down = {}, up = {}, memo = {} }
  for _, n in ipairs(list) do
    n.test = M.is_test(n.path)
    g.nodes[n.id] = n
  end
  for _, n in ipairs(list) do
    local down = {}
    for _, c in ipairs(n.calls or {}) do
      if g.nodes[c[1]] then
        down[#down + 1] = { to = c[1], line = c[2], col = c[3] }
        local up = g.up[c[1]] or {}
        g.up[c[1]] = up
        up[#up + 1] = { from = n.id, line = c[2], col = c[3] }
      end
    end
    g.down[n.id] = down
    n.calls = nil
  end
  for _, up in pairs(g.up) do
    table.sort(up, function(a, b)
      local pa, pb = g.nodes[a.from].path, g.nodes[b.from].path
      if pa ~= pb then
        return pa < pb
      end
      return a.line < b.line or (a.line == b.line and a.col < b.col)
    end)
  end
  return g
end

--- A model from a source's JSON, `filter` applied when given, its types hung
--- on from `types.json` beside it.
---@param file string
---@param filter? seam.Filter
---@return table
function M.read(file, filter)
  local fh = assert(io.open(file, 'r'))
  local s = fh:read '*a'
  fh:close()
  local d = vim.json.decode(s, { luanil = { object = true, array = true } })
  local m = {
    version = d.version or 1,
    ms = d.ms or {},
    packages = d.packages or {},
    exports = d.exports or {},
    libs = d.libs, -- nil in an index older than format 4
    byid = {},
    bykey = {},
    contracts = {},
    pkgcache = {},
    ispkg = {},
    pkgsorted = {},
    graph = d.nodes and M.graph(d.nodes) or nil,
    users = d.users or {},
    user_ids = {},
  }
  for id in pairs(m.users) do
    local p, name = id:match '^(.*):%d+:(.*)$'
    m.user_ids[p .. '\n' .. name] = id
  end
  for _, p in ipairs(m.packages) do
    if p ~= '.' and p ~= '' then
      m.pkgsorted[#m.pkgsorted + 1] = p
      m.ispkg[p] = true
    end
  end
  -- longest first, so a nested package wins over the one around it
  table.sort(m.pkgsorted, function(a, b)
    return #a > #b
  end)
  for _, e in ipairs(m.exports) do
    m.byid[e.id] = e
    local key = e.path .. ':' .. e.name
    m.bykey[key] = m.bykey[key] or e
    e.uses = e.uses or {}
    e.deps = e.deps or {}
    e.members = e.members or {}
    e.pkg = M.pkg_of(m, e.path)
    local seen, nf = {}, 0
    for _, u in ipairs(e.uses) do
      if not seen[u.path] then
        seen[u.path] = true
        nf = nf + 1
      end
    end
    e.nusers = nf
    local names, nn = {}, 0
    for _, dp in ipairs(e.deps) do
      if not names[dp.name] then
        names[dp.name] = true
        nn = nn + 1
      end
    end
    e.nbuilt = nn
    if nf > 0 then
      m.contracts[#m.contracts + 1] = e
    end
  end
  if filter then
    filters.apply(filter, m)
  end
  M.attach_types(m, vim.fs.dirname(file))
  return m
end

--- Hang what the TypeScript server said of each callable on a model with a
--- call graph, from `types.json` in `dir`, when it is there.
---@param m table
---@param dir string
function M.attach_types(m, dir)
  if not m.graph then
    return
  end
  local hovers, news = types.read(dir .. '/types.json')
  if hovers then
    types.attach(m, hovers, news)
  end
end

--- Read the repo's indexes, each source's JSON, or only `only`; one that has
--- not changed on disk is kept as it is.
---@param only? string
function M.load(only)
  for _, f in ipairs(vim.fn.glob(M.dir(st.root) .. '/*.json', false, true)) do
    local name = vim.fn.fnamemodify(f, ':t:r')
    if name == 'hues' or name == 'types' or (only and name ~= only) then
      goto continue
    end
    local stat = vim.uv.fs_stat(f)
    local mt = stat and (stat.mtime.sec .. ':' .. stat.size) or ''
    if not st.models[name] or st.models[name].mtime ~= mt then
      local ok, m = pcall(M.read, f, st.filter)
      if ok then
        m.mtime = mt
        st.models[name] = m
      else
        vim.notify('seam: could not read ' .. f .. ': ' .. tostring(m), vim.log.levels.WARN)
      end
    end
    ::continue::
  end
  st.names = vim.tbl_keys(st.models)
  table.sort(st.names)
end

local function stamp(f)
  local s = vim.uv.fs_stat(f)
  return s and (s.mtime.sec .. '.' .. s.mtime.nsec .. ':' .. s.size) or ''
end

local peeked = {}

--- The repo's treesitter model as it is on disk, for looking without
--- opening seam on it: seam's open state untouched, no filter; kept until its
--- index or types change. Nil when the repo has no index.
---@param root string
---@return table|nil
function M.peek(root)
  local dir = M.dir(root)
  local file = dir .. '/treesitter.json'
  local key = stamp(file)
  if key == '' then
    return nil
  end
  key = key .. '|' .. stamp(dir .. '/types.json')
  local p = peeked[root]
  if not (p and p.key == key) then
    p = { key = key, m = M.read(file) }
    peeked[root] = p
  end
  return p.m
end

--- The model of the source shown.
---@return table
function M.model()
  return st.models[st.cur]
end

---@param path string
---@return boolean
function M.is_test(path)
  return (path:find '%.test%.' or path:find '%.spec%.' or path:find '/__tests__/' or ('/' .. path):find '/tests?/') ~= nil
end

--- The path and line of an id, 'path:line:name'.
---@param id string|nil
---@return string|nil
function M.id_path(id)
  return id and id:match '^(.*):%d+:[^:]*$'
end
---@param id string|nil
---@return integer|nil
function M.id_line(id)
  return id and tonumber(id:match ':(%d+):[^:]*$')
end

--- Where what model `a` knows is in `b`, a later index of the same repo: a
--- node's id holds its line, so a function a few lines down has another.
--- The same by file and name; several of one name in a file, in the order of
--- their lines. The function given says the id in `b` of an id of `a`, nil
--- when `b` has nothing for it.
---@param a table
---@param b table
---@return fun(id: string): string|nil
function M.same(a, b)
  local function by(m)
    local t = {}
    for id, n in pairs(m.graph and m.graph.nodes or {}) do
      local k = n.path .. '\0' .. n.name
      t[k] = t[k] or {}
      table.insert(t[k], id)
    end
    for _, ids in pairs(t) do
      table.sort(ids, function(x, y)
        return (M.id_line(x) or 0) < (M.id_line(y) or 0)
      end)
    end
    return t
  end
  local to, map = by(b), {}
  for k, ids in pairs(by(a)) do
    for i, id in ipairs(ids) do
      map[id] = to[k] and to[k][i] or nil
    end
  end
  return function(id)
    return map[id]
  end
end

-- the repos whose types are being asked for, and those whose server would not answer
local asking, refused = {}, {}
-- the repos whose index is being made again behind the screens, each with who waits on it
local refreshing = {}

--- Is the TypeScript server being asked for the repo's types?
---@param root string
---@return boolean
function M.asking_types(root)
  return asking[root] == true
end

--- Did the TypeScript server fail to answer for the repo this session?
---@param root string
---@return boolean
function M.types_refused(root)
  return refused[root] == true
end

--- Ask the TypeScript server what each callable is, in a headless Neovim of
--- its own, writing `types.json` beside the treesitter index; once it lands
--- the loaded models have their types and the screen shown is drawn again.
--- Unless `again`, only when there is no `types.json` yet. A server that
--- will not answer is said once, and not asked again this session unless
--- `again`.
---@param root string
---@param again? boolean
function M.types(root, again)
  local out = M.dir(root)
  if again then
    refused[root] = nil
  end
  if asking[root] or refreshing[root] or not vim.uv.fs_stat(out .. '/treesitter.json') then
    return
  end
  if not again and vim.uv.fs_stat(out .. '/types.json') then
    refused[root] = nil
    -- written while these models were loaded without it
    if st.root == root then
      for _, m in pairs(st.models) do
        if not m.flows then
          M.attach_types(m, out)
        end
      end
    end
    return
  end
  if refused[root] then
    return
  end
  asking[root] = true
  local script = ROOT .. '/scripts/types.lua'
  -- its own file, so two editors asking at once don't take each other's
  local tmp = ('%s/types.json.%d.part'):format(out, vim.uv.os_getpid())
  vim.system({ vim.v.progpath, '--headless', '--clean', '-l', script, root, out .. '/treesitter.json', tmp }, { text = true }, function(res)
    vim.schedule(function()
      asking[root] = nil
      if res.code ~= 0 or not vim.uv.fs_stat(tmp) then
        refused[root] = true
        os.remove(tmp)
        local why = vim.trim(res.stderr or ''):match '[^\n]*$' or ''
        vim.notify('seam: no types, the screens go on without them. ' .. why, vim.log.levels.WARN)
        return
      end
      os.rename(tmp, out .. '/types.json')
      if st.root ~= root then
        return
      end
      for _, m in pairs(st.models) do
        M.attach_types(m, out)
      end
      vim.notify('seam: ' .. (vim.trim(res.stderr or ''):match '[^\n]*$' or 'types'))
      require('seam.screen').types_landed()
    end)
  end)
end

-- treesitter's index of `root` written to `to` in a headless Neovim of its own, then stamped
-- with when it was started: a file written after that is newer than the index, whatever
-- the index read of it
local function extract(root, to, cb)
  local sec, usec = vim.uv.gettimeofday()
  local started = sec + usec / 1e6
  local script = ROOT .. '/scripts/extract.lua'
  vim.system({ vim.v.progpath, '--headless', '--clean', '-l', script, root, to }, { text = true }, function(res)
    vim.schedule(function()
      if res.code == 0 then
        vim.uv.fs_utime(to, started, started)
      end
      cb(res)
    end)
  end)
end

-- a file beside `name` to write it in, this editor's own: put in place whole, by a rename
local function part(root, name)
  return ('%s/%s.%d.part'):format(M.dir(root), name, vim.uv.os_getpid())
end

--- Index a repo with treesitter in a headless Neovim of its own, so the
--- editor stays free; `done` runs once the JSON is written.
---@param root string
---@param done? fun()
function M.index(root, done)
  local out = M.dir(root)
  vim.fn.mkdir(out, 'p')
  local t = vim.uv.hrtime()
  vim.notify('seam: indexing ' .. vim.fn.fnamemodify(root, ':~') .. ' with treesitter…')
  local tmp = part(root, 'treesitter.json')
  extract(root, tmp, function(res)
    if res.code ~= 0 then
      os.remove(tmp)
      vim.notify('seam: indexing failed\n' .. (res.stderr or ''), vim.log.levels.ERROR)
      return
    end
    os.rename(tmp, out .. '/treesitter.json')
    local line = vim.trim((res.stderr or ''):match '[^\n]*$' or '')
    vim.notify(('seam: indexed in %.1f s. %s'):format((vim.uv.hrtime() - t) / 1e9, line))
    if done then
      done()
    end
    M.types(root, true)
  end)
end

--- How many of `paths`, files of the repo, were written since its index was
--- started: the index does not hold them as they are. 0 with no index.
---@param root string
---@param paths string[]
---@return integer
function M.newer(root, paths)
  local s = vim.uv.fs_stat(M.dir(root) .. '/treesitter.json')
  if not s then
    return 0
  end
  local at, n = s.mtime.sec + s.mtime.nsec / 1e9, 0
  for _, p in ipairs(paths) do
    local f = vim.uv.fs_stat(root .. '/' .. p)
    if f and f.mtime.sec + f.mtime.nsec / 1e9 > at then
      n = n + 1
    end
  end
  return n
end

--- Make a repo's index again behind the screens: treesitter's, then the
--- TypeScript server's types of it, each in a file of its own, and both put in
--- place together once both are whole. Until then the index on disk and the
--- models loaded are the ones there were. `done(true)` once they are in
--- place, `done(false)` when treesitter would not, the index as it was;
--- types that would not come leave the ones there were. Asked again while
--- it runs, the one run answers both.
---@param root string
---@param done fun(ok: boolean)
function M.refresh(root, done)
  if refreshing[root] then
    table.insert(refreshing[root], done)
    return
  end
  local waiting = { done }
  refreshing[root] = waiting
  local out = M.dir(root)
  local t = vim.uv.hrtime()
  local ti, tt = part(root, 'treesitter.json'), part(root, 'types.json')
  local function finish(ok)
    refreshing[root] = nil
    for _, f in ipairs(waiting) do
      f(ok)
    end
  end
  extract(root, ti, function(res)
    if res.code ~= 0 then
      os.remove(ti)
      vim.notify('seam: indexing failed, the index is as it was\n' .. (res.stderr or ''), vim.log.levels.ERROR)
      return finish(false)
    end
    local function place(types)
      os.rename(ti, out .. '/treesitter.json')
      if types then
        os.rename(tt, out .. '/types.json')
      end
      -- one short line: it comes unasked, and a long one would stop the editor for <CR>
      vim.notify(('seam: indexed again in %.1f s'):format((vim.uv.hrtime() - t) / 1e9))
      finish(true)
    end
    -- a server that would not answer this session is not asked again; one being asked for
    -- the index there was answers for that one
    if refused[root] or asking[root] then
      return place(false)
    end
    local script = ROOT .. '/scripts/types.lua'
    vim.system({ vim.v.progpath, '--headless', '--clean', '-l', script, root, ti, tt }, { text = true }, function(r)
      vim.schedule(function()
        local ok = r.code == 0 and vim.uv.fs_stat(tt) ~= nil
        if not ok then
          os.remove(tt)
          refused[root] = true
          local why = vim.trim(r.stderr or ''):match '[^\n]*$' or ''
          vim.notify('seam: no types of the new index, the ones there were stay. ' .. why, vim.log.levels.WARN)
        end
        place(ok)
      end)
    end)
  end)
end

return M
