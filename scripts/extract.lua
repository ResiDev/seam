-- nvim --headless --clean -l extract.lua <repo> <out.json> [<facts>]
-- The treesitter index of a TypeScript repo: every export, the files that
-- use it and the names it is built from, resolved through relative paths,
-- every tsconfig's `paths` and workspace packages by name; and the call
-- graph: each function, component and class, each top-level value, and each
-- file's top, with the callables it names; each value and type with the
-- declarations naming it; and each name taken from a library, a package from
-- outside the repo, with every place it is named.
--
-- In two parts. scan.lua reads one file and says what is in it, from its
-- text alone. The link here puts the files together, and parses nothing. So
-- a file's scan is good until the file is written: with `<facts>`, a file to
-- keep the scans in, only the files written since are read again.
local repo, out, facts_file = arg[1], arg[2], arg[3]
local function now()
  return vim.uv.hrtime()
end
local function ms(t)
  return math.floor((now() - t) / 1e6)
end
local T0 = now()
local timing = {}
local function sh(cmd)
  return vim.fn.systemlist { 'sh', '-c', 'cd ' .. vim.fn.shellescape(repo) .. ' && ' .. cmd }
end

-- The repo's files by name. Git answers from its own index, and leaves out
-- what the repo ignores: its libraries, and the other checkouts of it kept
-- in a folder of its own, whose packages are not this repo's. Without git,
-- a walk that never enters node_modules.
local listed = vim.fn.systemlist { 'git', '-C', repo, '-c', 'core.quotepath=off', 'ls-files', '--cached', '--others', '--exclude-standard' }
if vim.v.shell_error ~= 0 then
  listed = sh "find . \\( -name node_modules -o -name dist -o -name .git \\) -prune -o -type f -print | sed 's|^./||'"
end
local files, stats, package_files, tsconfigs = {}, {}, {}, {}
local is_file = {}
for _, f in ipairs(listed) do
  local base = f:match '[^/]+$' or f
  local ts = (f:match '%.tsx?$' or f:match '%.[mc]ts$') and not f:match '%.d%.[mc]?ts$'
  local config = base == 'package.json' and package_files or base:match '^tsconfig.*%.json$' and tsconfigs
  if (ts or config) and not is_file[f] then
    local stat = vim.uv.fs_stat(repo .. '/' .. f)
    if stat and stat.type == 'file' then
      if ts then
        files[#files + 1], stats[f], is_file[f] = f, stat, true
      else
        config[#config + 1] = f
      end
    end
  end
end

local function jsonc(path)
  local fh = io.open(repo .. '/' .. path, 'r')
  if not fh then
    return nil
  end
  local s = fh:read '*a'
  fh:close()
  local out, i, n, instr = {}, 1, #s, false
  while i <= n do
    local c = s:sub(i, i)
    if instr then
      out[#out + 1] = c
      if c == '\\' then
        out[#out + 1] = s:sub(i + 1, i + 1)
        i = i + 1
      elseif c == '"' then
        instr = false
      end
    elseif c == '"' then
      instr = true
      out[#out + 1] = c
    elseif s:sub(i, i + 1) == '//' then
      while i <= n and s:sub(i, i) ~= '\n' do
        i = i + 1
      end
      out[#out + 1] = '\n'
    elseif s:sub(i, i + 1) == '/*' then
      local e = s:find('*/', i + 2, true) or n
      i = e + 1
    else
      out[#out + 1] = c
    end
    i = i + 1
  end
  local text = table.concat(out):gsub(',(%s*[}%]])', '%1')
  local ok, j = pcall(vim.json.decode, text, { luanil = { object = true, array = true } })
  return ok and type(j) == 'table' and j or nil
end

local function norm(p)
  local parts = {}
  for seg in p:gmatch '[^/]+' do
    if seg == '..' then
      table.remove(parts)
    elseif seg ~= '.' then
      parts[#parts + 1] = seg
    end
  end
  return table.concat(parts, '/')
end
local function dir_of(p)
  local d = vim.fs.dirname(p)
  return (d == '.' or d == '') and '' or d
end
local function join(d, p)
  return norm(d == '' and p or (d .. '/' .. p))
end
local function try(p)
  p = norm(p)
  local base = p:gsub('%.[mc]?js$', ''):gsub('%.jsx$', '')
  for _, c in ipairs { p, base .. '.ts', base .. '.tsx', base .. '.mts', base .. '.cts', base .. '/index.ts', base .. '/index.tsx' } do
    if is_file[c] then
      return c
    end
  end
end

-- workspace packages: a directory with a package.json is a package; and
-- every package any of them depends on
local workspace, pkgdirs, deps = {}, {}, {}
for _, pj in ipairs(package_files) do
  local j = jsonc(pj)
  local dir = dir_of(pj)
  if j and dir ~= '' then
    pkgdirs[#pkgdirs + 1] = dir
  end
  for _, field in ipairs { 'dependencies', 'devDependencies', 'peerDependencies', 'optionalDependencies' } do
    if j and type(j[field]) == 'table' then
      for name in pairs(j[field]) do
        deps[name] = true
      end
    end
  end
  if j and j.name then
    local entries = {}
    local function add(e)
      if type(e) == 'string' then
        entries[#entries + 1] = e
      end
    end
    add(j.source)
    add(j.types)
    add(j.typings)
    add(j.module)
    add(j.main)
    if type(j.exports) == 'table' then
      local dot = j.exports['.'] or j.exports
      if type(dot) == 'string' then
        add(dot)
      elseif type(dot) == 'table' then
        add(dot.source)
        add(dot.types)
        add(dot.import)
        add(dot.default)
      end
    end
    workspace[j.name] = { dir = dir, entries = entries }
  end
end
table.sort(pkgdirs, function(a, b)
  return #a > #b
end)
local function package_of(p)
  for _, d in ipairs(pkgdirs) do
    if p:sub(1, #d + 1) == d .. '/' then
      return d
    end
  end
  return p:match '^([^/]+)/' or '.'
end
local function in_workspace(w, rest)
  if rest then
    return try(join(w.dir, 'src/' .. rest)) or try(join(w.dir, rest))
  end
  for _, e in ipairs(w.entries) do
    local hit = try(join(w.dir, e))
      or try(join(w.dir, (e:gsub('^%./', ''):gsub('^dist/', 'src/'):gsub('^lib/', 'src/'):gsub('^build/', 'src/'):gsub('%.d%.ts$', ''))))
    if hit then
      return hit
    end
  end
  return try(join(w.dir, 'src/index')) or try(join(w.dir, 'index'))
end

-- every tsconfig's paths, following `extends`; a file uses the nearest one that has any
local configs = {}
local function load_config(path, depth)
  local j = jsonc(path)
  if not j then
    return {}
  end
  local co = j.compilerOptions or {}
  local res = {}
  if type(j.extends) == 'string' and (depth or 0) < 5 then
    local ext = j.extends:sub(1, 1) == '.' and join(dir_of(path), j.extends) or nil
    if ext and not ext:match '%.json$' then
      ext = ext .. '.json'
    end
    if ext then
      res = load_config(ext, (depth or 0) + 1)
    end
  end
  if co.paths then
    local base = co.baseUrl and join(dir_of(path), co.baseUrl) or dir_of(path)
    res = { base = base, paths = co.paths }
  elseif co.baseUrl and res.paths then
    res = { base = join(dir_of(path), co.baseUrl), paths = res.paths }
  end
  return res
end
for _, tc in ipairs(tsconfigs) do
  local c = load_config(tc)
  if c.paths then
    local list = {}
    for k, v in pairs(c.paths) do
      if type(v) == 'table' and type(v[1]) == 'string' then
        list[#list + 1] = { pat = k, to = join(c.base, v[1]) }
      end
    end
    table.sort(list, function(a, b)
      return #a.pat > #b.pat
    end)
    local d = dir_of(tc)
    if not configs[d] or tc:match '/tsconfig%.json$' or tc == 'tsconfig.json' then
      configs[d] = list
    end
  end
end
local function paths_for(file)
  local d = dir_of(file)
  while true do
    if configs[d] then
      return configs[d]
    end
    if d == '' then
      return {}
    end
    d = dir_of(d)
  end
end

-- the file an import names; `check`, in place of `try`, makes of a path what is asked of it
local function resolve_spec(from, spec, check)
  local try = check or try
  if spec:sub(1, 1) == '.' then
    return try(join(dir_of(from), spec))
  end
  for _, m in ipairs(paths_for(from)) do
    if m.pat:sub(-1) == '*' then
      local pre = m.pat:sub(1, -2)
      if spec:sub(1, #pre) == pre then
        local hit = try((m.to:gsub('%*', (spec:sub(#pre + 1):gsub('%%', '%%%%')))))
        if hit then
          return hit
        end
      end
    elseif spec == m.pat then
      local hit = try(m.to)
      if hit then
        return hit
      end
    end
  end
  for name, w in pairs(workspace) do
    if spec == name then
      return in_workspace(w)
    elseif spec:sub(1, #name + 1) == name .. '/' then
      return in_workspace(w, spec:sub(#name + 2))
    end
  end
end

-- Node's own modules, named with or without `node:`
local BUILTIN = {}
for _, n in ipairs {
  'assert',
  'async_hooks',
  'buffer',
  'child_process',
  'cluster',
  'crypto',
  'dgram',
  'dns',
  'events',
  'fs',
  'http',
  'http2',
  'https',
  'module',
  'net',
  'os',
  'path',
  'perf_hooks',
  'process',
  'querystring',
  'readline',
  'stream',
  'string_decoder',
  'timers',
  'tls',
  'tty',
  'url',
  'util',
  'v8',
  'vm',
  'worker_threads',
  'zlib',
} do
  BUILTIN[n] = true
end
local in_modules = {}

-- the library an import that resolves to no repo file names: `@scope/name`
-- or `name`, its subpath left off, when a package.json of the repo depends
-- on it, it is in node_modules, or it is Node's own; nil else, a path the
-- repo's own build resolves, or a workspace package
local function library_of(spec)
  if spec:match '^[./]' then
    return nil
  end
  if spec:match '^node:' then
    return spec
  end
  local lib = spec:match '^(@[^/]+/[^/]+)' or spec:match '^([^/]+)'
  if not lib or workspace[lib] then
    return nil
  end
  if in_modules[lib] == nil then
    in_modules[lib] = vim.uv.fs_stat(repo .. '/node_modules/' .. lib) ~= nil
  end
  return (deps[lib] or in_modules[lib] or BUILTIN[lib]) and lib or nil
end

-- the format of a scan: raised when scan.lua comes to say more of a file, or says it otherwise
local FACTS = 2

-- the scans kept from the last run, each good while its file has the time and size it was read at
local function kept()
  local fh = facts_file and io.open(facts_file, 'rb')
  if not fh then
    return {}
  end
  local s = fh:read '*a'
  fh:close()
  local ok, d = pcall(vim.mpack.decode, s)
  return ok and type(d) == 'table' and d.format == FACTS and d.scans or {}
end

local t = now()
local F = {} -- path -> seam.Scan
local scans, stale = kept(), {}
for path in pairs(scans) do
  scans[path] = is_file[path] and scans[path] or nil
end
local function stamp(path)
  local s = stats[path]
  return ('%d.%d:%d'):format(s.mtime.sec, s.mtime.nsec, s.size)
end
for _, path in ipairs(files) do
  if not (scans[path] and scans[path].stamp == stamp(path)) then
    stale[#stale + 1] = path
  end
end

local HERE = vim.fs.dirname(vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p'))
-- a process is worth its start from this many files on
local SHARE = 60

-- the scans of `paths`, read in as many processes as they are worth, at most half the cores and six
local function scan_apart(paths)
  local n = math.min(math.floor(#paths / SHARE), math.floor(#vim.uv.cpu_info() / 2), 6)
  local got = {}
  if n < 2 then
    return got
  end
  local jobs = {}
  for i = 1, n do
    local share = {}
    for k = i, #paths, n do
      share[#share + 1] = paths[k]
    end
    local list = vim.fn.tempname()
    vim.fn.writefile(share, list)
    local cmd = { vim.v.progpath, '--headless', '--clean', '-l', HERE .. '/scan.lua', repo, list, list .. '.out' }
    jobs[i] = { out = list .. '.out', run = vim.system(cmd) }
  end
  for _, job in ipairs(jobs) do
    local fh = job.run:wait().code == 0 and io.open(job.out, 'rb')
    if fh then
      for path, sc in pairs(vim.mpack.decode(fh:read '*a')) do
        got[path] = sc
      end
      fh:close()
    end
  end
  return got
end

local apart, scan = scan_apart(stale), nil
for _, path in ipairs(stale) do
  -- a few files, or a process that failed: read here
  if not apart[path] then
    scan = scan or dofile(HERE .. '/scan.lua')
    apart[path] = scan(repo, path)
  end
  scans[path] = { stamp = stamp(path), scan = apart[path] }
end
for _, path in ipairs(files) do
  F[path] = scans[path].scan
end
if facts_file and #stale > 0 then
  -- whole or not at all: another editor may be reading it
  local part = facts_file .. '.' .. vim.uv.os_getpid()
  local fh = io.open(part, 'wb')
  if fh then
    fh:write(vim.mpack.encode { format = FACTS, scans = scans })
    fh:close()
    os.rename(part, facts_file)
  end
end
timing.scan, timing.read = ms(t), #stale

-- the exports, one record a declaration however many names it is exported by
t = now()
local EXPORTS = {} -- id -> export record
local LIST = {}
local NAMED_BY = {} -- path -> { exported name -> export }
for _, path in ipairs(files) do
  local names = {}
  NAMED_BY[path] = names
  for _, x in ipairs(F[path].exports) do
    local id = path .. ':' .. x.line .. ':' .. x.name
    if not EXPORTS[id] then
      EXPORTS[id] = {
        id = id,
        name = x.name,
        kind = x.kind,
        path = path,
        line = x.line,
        end_line = x.end_line,
        members = x.members,
        uses = {},
        deps = {},
        _range = x.range,
      }
      LIST[#LIST + 1] = EXPORTS[id]
    end
    names[x.as] = EXPORTS[id]
  end
end

-- resolve (file, exported name) to an export, through barrels
local memo = {}
local function find(path, name, depth)
  depth = depth or 0
  if not path or depth > 12 then
    return nil
  end
  local key = path .. '\0' .. name
  if memo[key] ~= nil then
    return memo[key] or nil
  end
  memo[key] = false
  local f = F[path]
  local hit = f and NAMED_BY[path][name]
  if not hit and f then
    for _, r in ipairs(f.reexports) do
      if r.star then
        -- `export *` leaves the default behind
        hit = name ~= 'default' and find(resolve_spec(path, r.spec), name, depth + 1) or nil
      elseif r.as == name and r.name ~= '*' then
        hit = find(resolve_spec(path, r.spec), r.name, depth + 1)
      end
      if hit then
        break
      end
    end
  end
  memo[key] = hit or false
  return hit
end

-- the Convex function a scan names by `convex:<import path>\n<module>`: the
-- modules are the files of the folder `_generated` is in
local function convex_fn(from, ns, name)
  local spec, module = ns:match '^convex:(.-)\n(.*)$'
  local dir = resolve_spec(from, spec, function(p)
    p = norm(p):match '^(.-)_generated/api'
    return p and (p == '' or vim.uv.fs_stat(repo .. '/' .. p) ~= nil) and p or nil
  end)
  return dir and find(try(dir .. module), name)
end
-- the one a scan names by `object:<import>\n<module>`, `api.library.list`:
-- the file `api` is declared in has `import * as library`
local function object_fn(from, bound, ns, name)
  local as, module = ns:match '^object:(.-)\n(.*)$'
  local at = bound[as]
  local im = at and at.path ~= from and F[at.path].imports[module]
  return im and im.spec and im.name == '*' and find(resolve_spec(at.path, im.spec), name) or nil
end

local CALLABLE = { ['function'] = true, component = true, class = true }
local function is_test(path)
  return (path:find '%.test%.' or path:find '%.spec%.' or path:find '/__tests__/' or path:find '/tests/') ~= nil
end
local NODES = {}
-- a value's or type's id -> the set of ids of the declarations at a file's
-- top that name it, itself left out
local USERS = {}
local NAMED = { const = true, type = true, interface = true, enum = true }
local LIBS = {} -- `library\nname` -> { library, name, uses }

local nuses = 0
for _, path in ipairs(files) do
  local f = F[path]
  local bound = {} -- local name -> export
  local ns = {} -- local namespace -> target path
  local libs = {} -- local name -> library
  for localname, im in pairs(f.imports) do
    if im.spec then
      local target = resolve_spec(path, im.spec)
      libs[localname] = not target and library_of(im.spec) or nil
      if target then
        if im.name == '*' then
          ns[localname] = target
        else
          bound[localname] = find(target, im.name)
        end
      end
    end
  end
  local own = {} -- same-file top-level names -> the export, or where it is declared
  for name, top in pairs(f.top) do
    own[name] = NAMED_BY[path][name] or { id = path .. ':' .. top.line .. ':' .. name, kind = top.kind, path = path }
  end
  local at_row = {}
  for name, top in pairs(f.top) do
    for r = top.span[1], top.span[3] do
      at_row[r] = at_row[r] and at_row[r] < own[name].id and at_row[r] or own[name].id
    end
  end

  local hits = {}
  for i, ref in ipairs(f.refs) do
    local txt, r, c = ref[1], ref[2], ref[3]
    local hit
    if ref[7] then
      if ref[7]:sub(1, 7) == 'convex:' then
        hit = convex_fn(path, ref[7], txt)
      elseif ref[7]:sub(1, 7) == 'object:' then
        hit = object_fn(path, bound, ref[7], txt)
      else
        hit = ns[ref[7]] and find(ns[ref[7]], txt)
      end
    else
      hit = bound[txt] or own[txt]
    end
    hits[i] = hit or false
    if hit and hit.path ~= path then
      hit.uses[#hit.uses + 1] = { path = path, line = r + 1, col = c + 1, role = ref[4] }
      nuses = nuses + 1
    end
    local by = hit and NAMED[hit.kind] and at_row[r]
    if by and by ~= hit.id then
      USERS[hit.id] = USERS[hit.id] or {}
      USERS[hit.id][by] = true
    end
    local lib = ref[8] and libs[txt]
    if lib then
      local k = lib .. '\n' .. ref[8]
      LIBS[k] = LIBS[k] or { library = lib, name = ref[8], uses = {} }
      table.insert(LIBS[k].uses, { path = path, line = r + 1, col = c + 1, top = ref[9] })
    end
  end

  -- the places named within a range, in order: each ref, and what it names
  local function within(range, each)
    local refs = f.refs
    local lo, hi = 1, #refs + 1
    while lo < hi do
      local mid = math.floor((lo + hi) / 2)
      local ref = refs[mid]
      if ref[2] < range[1] or (ref[2] == range[1] and ref[3] < range[2]) then
        lo = mid + 1
      else
        hi = mid
      end
    end
    for i = lo, #refs do
      local ref = refs[i]
      if ref[2] > range[3] or (ref[2] == range[3] and ref[3] >= range[4]) then
        return
      end
      each(ref, hits[i])
    end
  end

  -- deps: names inside each exported declaration, every place each is named
  local told = {}
  for _, x in ipairs(f.exports) do
    local e = NAMED_BY[path][x.as]
    if not told[e] then
      told[e] = true
      within(e._range, function(ref, hit)
        if hit and not ref[7] and ref[1] ~= e.name then
          e.deps[#e.deps + 1] = { name = ref[1], line = ref[2] + 1, col = ref[3] + 1, target = hit.id }
        end
      end)
    end
  end
  -- calls: each callable named in a value position, in source order
  local function calls_in(range, calls)
    within(range, function(ref, hit)
      if hit and CALLABLE[hit.kind] and not ref[5] and (ref[7] or not ref[6]) then
        calls[#calls + 1] = { hit.id, ref[2] + 1, ref[3] + 1 }
      end
    end)
    return calls
  end
  for name, top in pairs(f.top) do
    local kind = CALLABLE[top.kind] and top.kind or top.kind == 'const' and 'value'
    if kind then
      local id = path .. ':' .. top.line .. ':' .. name
      NODES[#NODES + 1] = {
        id = id,
        name = name,
        kind = kind,
        path = path,
        line = top.line,
        end_line = top.end_line,
        exported = EXPORTS[id] ~= nil,
        calls = calls_in(top.span, {}),
      }
    end
  end
  local calls = {}
  for _, range in ipairs(f.loads) do
    calls_in(range, calls)
  end
  if #calls > 0 or is_test(path) then
    NODES[#NODES + 1] = { id = path .. ':0:', name = '', kind = 'module', path = path, line = 0, end_line = f.last, exported = false, calls = calls }
  end
end
timing.link = ms(t)
timing.total = ms(T0)

local pkgs, seen = {}, {}
for _, p in ipairs(files) do
  local k = package_of(p)
  if not seen[k] then
    seen[k] = true
    pkgs[#pkgs + 1] = k
  end
end
table.sort(pkgs)
local exports = {}
for _, e in ipairs(LIST) do
  e._range = nil
  exports[#exports + 1] = e
end
table.sort(exports, function(a, b)
  return a.id < b.id
end)
local libs = vim.tbl_values(LIBS)
table.sort(libs, function(a, b)
  return a.library < b.library or (a.library == b.library and a.name < b.name)
end)
for _, l in ipairs(libs) do
  table.sort(l.uses, function(a, b)
    return a.path < b.path or (a.path == b.path and (a.line < b.line or (a.line == b.line and a.col < b.col)))
  end)
end
local users = {}
for id, set in pairs(USERS) do
  users[id] = vim.tbl_keys(set)
  table.sort(users[id])
end
local fh = assert(io.open(out, 'w'))
table.sort(NODES, function(a, b)
  return a.id < b.id
end)
local json = vim.json.encode {
  source = 'treesitter',
  repo = repo,
  ms = timing,
  packages = pkgs,
  exports = exports,
  nodes = NODES,
  users = users,
  libs = libs,
  notes = { 'imports resolved by relative path and tsconfig paths only; a local that shadows an imported or top-level name still counts' },
}
-- the version first: seam reads it from the start of the file, without the rest
fh:write('{"version":10,' .. json:sub(2))
fh:close()
local used = 0
for _, e in ipairs(exports) do
  if #e.uses > 0 then
    used = used + 1
  end
end
io.stderr:write(
  ('treesitter: %d files, %d exports, %d used outside their file, %d uses, %d callables; %s\n'):format(
    #files,
    #exports,
    used,
    nuses,
    #NODES,
    vim.inspect(timing):gsub('%s+', ' ')
  )
)
