-- What tests what. A test file's tests by their titles, read by treesitter
-- in any version of it; the tests that reach a function, straight or
-- through others, off the index; and the tests the range changed, each
-- against what it was, wherever in the range's files that was.
--
-- Reached is by name: a test that calls the function, or calls what calls
-- it. It is not that the test ran it, nor that it checked what it gives.
local bare = require 'seam.bare'
local changes = require 'seam.changes'
local code = require 'seam.code'
local data = require 'seam.map.data'
local index = require 'seam.index'
local outline = require 'seam.outline'
local M = {}

---------------------------------------------------------------- the tests of a file

local TEST = { it = true, test = true, bench = true }
local SUITE = { describe = true, suite = true }
-- what may follow the name and leave it a test or a suite; `test.step`, `test.use` are neither
local MODS = {
  only = 'only',
  skip = 'skip',
  todo = 'todo',
  fixme = 'skip',
  each = '',
  ['for'] = '',
  prop = '',
  fails = '',
  fail = '',
  concurrent = '',
  sequential = '',
  serial = '',
  parallel = '',
  skipIf = '',
  runIf = '',
  describe = '',
}

---@class seam.Test
---@field id string its titles from the outside in, joined by ` › `; a second of the same, ` #2` after it
---@field title string its own title
---@field suite string the titles it is under, joined; '' at the file's top
---@field path string
---@field line integer where it starts
---@field s integer its comment with it
---@field e integer
---@field text string lines s..e
---@field body string its text after the title, blanks aside, to know it by under another title
---@field expects integer the checks written in it
---@field off 'skip'|'todo'|nil it does not run, by itself or by a suite over it
---@field only boolean|nil

---@class seam.TestFile
---@field tests seam.Test[] in the file's order
---@field suites { s: integer, e: integer, node: TSNode }[] outermost first

local FN = { arrow_function = true, function_expression = true, ['function'] = true, generator_function = true }

-- the name called and the words after it: `it`, { 'each' } of `it.each(rows)('…', fn)`
local function callee(fn, src)
  local mods = {}
  while fn do
    local t = fn:type()
    if t == 'call_expression' then
      fn = fn:field('function')[1]
    elseif t == 'member_expression' then
      mods[#mods + 1] = vim.treesitter.get_node_text(fn:field('property')[1], src)
      fn = fn:field('object')[1]
    else
      return t == 'identifier' and vim.treesitter.get_node_text(fn, src) or nil, mods
    end
  end
  return nil, mods
end

-- the checks in a test's text: `expect(…)`, `expectRow(…)`, `assert.equal(…)`
local function checks(text)
  local n = 0
  for line in (text .. '\n'):gmatch '(.-)\n' do
    if not line:match '^%s*//' and not line:match '^%s*%*' then
      n = n + select(2, line:gsub('%f[%w_]expect[%w_]*%s*[%(<]', '')) + select(2, line:gsub('%f[%w_]assert[%w_.]*%s*%(', ''))
      n = n + select(2, line:gsub('%f[%w_]expect%.soft%s*%(', '')) + select(2, line:gsub('%f[%w_]expect%.poll%s*%(', ''))
    end
  end
  return n
end

--- The tests written in the version of a file read by `key`.
---@param key string
---@param path string
---@return seam.TestFile
function M.read(key, path)
  local P = code.file(key)
  if P.tests then
    return P.tests
  end
  local out = { tests = {}, suites = {} }
  P.tests = out
  local root, src = code.tree(key)
  if not root then
    return out
  end
  local count = {}
  local function text_of(n)
    return vim.treesitter.get_node_text(n, src)
  end
  local function walk(node, titles, off, only)
    for c in node:iter_children() do
      local t = c:named() and c:type()
      local name, mods, args
      if t == 'call_expression' then
        name, mods = callee(c:field('function')[1], src)
        args = c:field('arguments')[1]
      end
      local first, last = args and args:named_child(0), args and args:named_child(args:named_child_count() - 1)
      local suite, test = name and SUITE[name], name and TEST[name]
      for _, w in ipairs(mods or {}) do
        test, suite = test and MODS[w] ~= nil, (suite or w == 'describe') and MODS[w] ~= nil
      end
      suite = suite and args:type() == 'arguments'
      test = test and not suite and args:type() == 'arguments'
      local has = {}
      for _, w in ipairs(mods or {}) do
        has[MODS[w] or ''] = true
      end
      local fn = nil
      for i = 0, args and (suite or test) and args:named_child_count() - 1 or -1 do
        local a = args:named_child(i)
        fn = fn or (FN[a:type()] and a or nil)
      end
      -- `test.skip(isCI, 'why')` in a test's body is no test
      if
        (suite or test)
        and first
        and first ~= fn
        and (fn or has.todo or last ~= first and first:type() == 'string')
        and not (test and not fn and not has.todo)
      then
        local title = text_of(first):gsub('%s+', ' ')
        if first:type() == 'string' or first:type() == 'template_string' then
          title = title:sub(2, -2):gsub('\\(.)', '%1')
        end
        local o, on = off or (has.skip and 'skip') or nil, only or has.only or nil
        if suite then
          out.suites[#out.suites + 1] = { s = c:start() + 1, e = c:end_() + 1, node = c }
          walk(args, vim.list_extend(vim.list_slice(titles), { title }), o, on)
        else
          local suite_name = table.concat(titles, ' › ')
          local id = (suite_name ~= '' and suite_name .. ' › ' or '') .. title
          count[id] = (count[id] or 0) + 1
          id = count[id] > 1 and id .. ' #' .. count[id] or id
          local line, e = c:start() + 1, c:end_() + 1
          local s = line
          -- the comment over it: `/** … */`, or lines of `//`
          while (P.lines[s - 1] or ''):match '^%s*//' do
            s = s - 1
          end
          s = s == line and code.doc_start(key, line) or s
          local text = table.concat(P.lines, '\n', s, e)
          local after = vim.treesitter.get_node_text(c, src):sub(select(3, first:end_()) - select(3, c:start()) + 1)
          out.tests[#out.tests + 1] = {
            id = id,
            title = title,
            suite = suite_name,
            path = path,
            line = line,
            s = s,
            e = e,
            text = text,
            body = (after:gsub('%s+', '')),
            expects = checks(text),
            off = has.todo and 'todo' or o,
            only = on,
          }
        end
      elseif not (t and (t == 'import_statement' or t == 'comment' or t == 'string')) then
        walk(c, titles, off, only)
      end
    end
  end
  walk(root, {}, nil, nil)
  return out
end

-- is `name` a word of `text`?
local function names(text, name)
  return text:find('%f[%w_$]' .. vim.pesc(name) .. '%f[^%w_$]') ~= nil
end

local DECL = { function_declaration = true, lexical_declaration = true, variable_declaration = true }

-- the tests line `line` is part of: the one it is in; else, what sets tests
-- up, those of the suite it is in, or of the file, that name what is
-- declared there, or all of them
local function find_line(key, path, line)
  local f = M.read(key, path)
  for _, t in ipairs(f.tests) do
    if t.line <= line and line <= t.e then
      return { t }, false
    end
  end
  local s, e, suite = 1, math.huge, nil
  for _, d in ipairs(f.suites) do
    if d.s <= line and line <= d.e then
      s, e, suite = d.s, d.e, d.node
    end
  end
  local all = vim.tbl_filter(function(t)
    return s <= t.line and t.e <= e
  end, f.tests)
  -- the name declared in the suite around the line, `function board()` or `const db = …`
  local root, src = code.tree(key)
  local from = suite or root
  local src_line = code.file(key).lines[line] or ''
  local col = #src_line:match '^%s*'
  local n = from and from:named_descendant_for_range(line - 1, col, line - 1, math.max(col, #src_line - 1))
  local name
  while n and n:id() ~= from:id() do
    if DECL[n:type()] then
      local d = n:type() == 'function_declaration' and n or n:named_child(0)
      local nm = d and d:field('name')[1]
      name = nm and nm:type() == 'identifier' and vim.treesitter.get_node_text(nm, src) or name
    end
    n = n:parent()
  end
  if name then
    local by = vim.tbl_filter(function(t)
      return names(t.text, name)
    end, all)
    if #by > 0 then
      return by, true
    end
  end
  return all, true
end

---@return seam.Test[], boolean set_up
local function at_line(key, path, line)
  local f = M.read(key, path)
  f.at = f.at or {}
  if not f.at[line] then
    f.at[line] = { find_line(key, path, line) }
  end
  return unpack(f.at[line])
end

---------------------------------------------------------------- the tests that reach a function

---@class seam.Reach a place in a test file that leads to a function
---@field path string
---@field line integer|nil
---@field name string|nil without a line: the test file's own value that leads there, by its name
---@field hops integer the functions between
---@field top string|nil the function called from the test file, an id; nil from the function's own
---@field helper string|nil the test file's own function that calls it, or one of another test file, `shared`
---@field shared string|nil the other file

-- what names `id`: each the node it is in, or a line outside every one
local function up(m, id)
  local g, out = m.graph, {}
  for _, e in ipairs(g.up[id] or {}) do
    out[#out + 1] = { node = g.nodes[e.from], line = e.line }
  end
  local n = g.nodes[id]
  if n and n.kind == 'value' then
    for _, h in ipairs(m.users and m.users[id] or {}) do
      if g.nodes[h] then
        out[#out + 1] = { node = g.nodes[h], line = g.nodes[h].line }
      end
    end
    local x = m.byid and m.byid[id]
    for _, u in ipairs(x and x.uses or {}) do
      if index.is_test(u.path) then
        local o = data.owner(m, u.path, u.line)
        if not o or o.kind == 'module' then
          out[#out + 1] = { node = { path = u.path, kind = 'module', test = true }, line = u.line }
        end
      end
    end
  end
  return out
end

--- The places in test files that lead to `id`, the nearest first, each
--- test file's line once.
---@param m table
---@param id string
---@return seam.Reach[]
function M.reach(m, id)
  m.tested = m.tested or {}
  local got = m.tested[id]
  if got then
    return got
  end
  got = {}
  m.tested[id] = got
  local start = m.graph.nodes[id]
  if not start then
    return got
  end
  local seen, said = { [id] = true }, {}
  local function put(x)
    local k = x.path .. ':' .. (x.line or x.name)
    if not said[k] then
      said[k] = true
      got[#got + 1] = x
    end
  end
  local level = { { id = id, hops = 0, top = not start.test and id or nil } }
  while #level > 0 do
    local next_level, i = {}, 1
    -- a test file's own functions stand between nothing: the same level
    while level[i] do
      local at = level[i]
      for _, u in ipairs(up(m, at.id)) do
        local n = u.node
        if n.test then
          if n.kind == 'module' then
            put { path = n.path, line = u.line, hops = at.hops, top = at.top, helper = at.helper, shared = at.from ~= n.path and at.from or nil }
          elseif not seen[n.id] then
            seen[n.id] = true
            -- the nearest to the function names what set the test up
            local x = { id = n.id, hops = at.hops, top = at.top, helper = at.helper or n.name, from = at.from or n.path }
            level[#level + 1] = x
            if n.kind == 'value' then
              -- its uses in its own file the index does not hold
              put { path = n.path, name = n.name, hops = at.hops, top = at.top, helper = n.name }
            end
          end
        elseif n.kind ~= 'module' and not seen[n.id] then
          seen[n.id] = true
          next_level[#next_level + 1] = { id = n.id, hops = at.hops + 1, top = n.id }
        end
      end
      i = i + 1
    end
    level = next_level
  end
  return got
end

---@class seam.TestOf a test that reaches a function
---@field test seam.Test
---@field hops integer
---@field top string|nil
---@field helper string|nil
---@field set_up boolean|nil it is what sets the test up that leads there
---@field shared string|nil it is set up by the function `helper` of this other test file, many tests' one: it need not be about the function at all

--- The tests that reach `id`, those that call it first.
---@param m table
---@param id string
---@param only? fun(path: string): boolean the test files asked about, all without it
---@return seam.TestOf[]
function M.of(m, id, only)
  local out, at = {}, {}
  for _, r in ipairs(M.reach(m, id)) do
    if not only or only(r.path) then
      local tests, set_up
      if r.line then
        tests, set_up = at_line(r.path, r.path, r.line)
      else
        tests = vim.tbl_filter(function(t)
          return names(t.text, r.name)
        end, M.read(r.path, r.path).tests)
      end
      for _, t in ipairs(tests) do
        local had = at[t]
        if had then
          had.set_up = had.set_up and set_up or nil
          had.shared = had.shared and r.shared
        else
          at[t] = { test = t, hops = r.hops, top = r.top, helper = r.helper, set_up = set_up or nil, shared = r.shared }
          out[#out + 1] = at[t]
        end
      end
    end
  end
  table.sort(out, function(a, b)
    if a.hops ~= b.hops then
      return a.hops < b.hops
    elseif (a.shared == nil) ~= (b.shared == nil) then
      return a.shared == nil
    elseif a.test.path ~= b.test.path then
      return a.test.path < b.test.path
    end
    return a.test.line < b.test.line
  end)
  return out
end

-- a value made by a call, `query({ … })`, `setup(…)`: it does something, which a constant does not
local function made_by_call(n)
  local lines = code.file(n.path).lines
  local text = table.concat(lines, '\n', math.max(1, n.line), math.min(#lines, n.end_line or n.line))
  return text:find '=[^=>][%s%w_$.<>]*%(' ~= nil
end

--- What a file has to be tested: its functions, and its values made by a
--- call, a Convex function or a machine; in the file's order.
---@param m table
---@param path string
---@return seam.Node[]
function M.subjects(m, path)
  local out = {}
  for _, n in ipairs(m.graph and outline.by_file(m.graph)[path] or {}) do
    if n.kind ~= 'module' and (n.kind ~= 'value' or made_by_call(n)) then
      out[#out + 1] = n
    end
  end
  return out
end

---------------------------------------------------------------- the tests the range changed

---@class seam.TestChange a test at both ends of the range
---@field path string the file it is in now, or was in
---@field state 'new'|'gone'|'changed'|nil nil when the same
---@field from seam.Test|nil
---@field to seam.Test|nil
---@field add integer
---@field del integer
---@field note string|nil what of the change to look at first: 'gone', 'skipped', 'fewer checks', 'renamed'
---@field moved string|nil the file it was in, when another

local function made(from, to)
  local c = { path = (to or from).path, from = from, to = to }
  c.add, c.del = changes.counted(from and from.text or '', to and to.text or '')
  local moved = from and to and from.path ~= to.path
  c.moved = moved and from.path or nil
  if not from then
    c.state = 'new'
    c.note = to.off == 'todo' and 'todo' or to.off and 'skipped' or nil
  elseif not to then
    c.state, c.note = 'gone', 'gone'
  elseif from.text ~= to.text or from.off ~= to.off or from.title ~= to.title then
    c.state = 'changed'
    c.note = to.off and not from.off and (to.off == 'todo' and 'todo' or 'skipped')
      or to.expects < from.expects and 'fewer checks'
      or from.title ~= to.title and 'renamed'
      or nil
  end
  if to and to.only and not (from and from.only) then
    c.note = 'only'
  end
  return c
end

-- pairs of `gone` and `new` one `key` says are the same test, where it says so of one of each
local function pair(gone, new, key)
  local G, N, out = {}, {}, {}
  for list, by in pairs { [gone] = G, [new] = N } do
    for _, t in ipairs(list) do
      local k = key(t)
      if k then
        by[k] = by[k] == nil and t or false
      end
    end
  end
  for k, g in pairs(G) do
    if g and N[k] then
      out[g], out[N[k]] = N[k], g
    end
  end
  return out
end

local KEYS = {
  function(t)
    return t.id
  end,
  function(t)
    -- a body of a line or so many tests may have
    return #t.body > 60 and t.body or nil
  end,
  function(t)
    return #t.title > 12 and t.title or nil
  end,
}

-- what a version of a file imports: each name, and the path it is from
local function imports(key, path)
  local f = M.read(key, path)
  if not f.imports then
    f.imports = {}
    local text = table.concat(code.file(key).lines, '\n')
    for list, spec in text:gmatch 'import%s+([^;\'"]-)%s+from%s+[\'"]([^\'"]+)[\'"]' do
      for w in list:gmatch '[%a_$][%w_$]*' do
        f.imports[w] = spec
      end
    end
  end
  return f.imports
end

--- The tests of `path`, a changed test file, at both ends of the range; none where it is not there.
---@param C seam.Changes
---@param path string
---@return seam.Test[] from, seam.Test[] to
function M.both(C, path)
  local ka, kb = changes.key(C, path, 'from'), changes.key(C, path, 'to')
  return ka and M.read(ka, path).tests or {}, kb and M.read(kb, path).tests or {}
end

--- Every test in the range's changed test files, paired with what it was:
--- by its titles, else by its body, else by its own title; in its own file
--- first, then across them. Made once a range.
---@param C seam.Changes
---@return table<string, seam.TestChange[]> by the file it is in, in its order, those gone after
function M.changed(C)
  if C.tests then
    return C.tests
  end
  local gone, new, by = {}, {}, {}
  local function match(G, N, key)
    local p = pair(G, N, key)
    for _, t in ipairs(N) do
      if p[t] then
        by[t.path][#by[t.path] + 1] = made(p[t], t)
      end
    end
    local function left(list)
      return vim.tbl_filter(function(t)
        return not p[t]
      end, list)
    end
    return left(G), left(N)
  end
  for _, path in ipairs(C.list) do
    if index.is_test(path) then
      by[path] = {}
      local G, N = M.both(C, path)
      for _, key in ipairs(KEYS) do
        G, N = match(G, N, key)
      end
      vim.list_extend(gone, G)
      vim.list_extend(new, N)
    end
  end
  for _, key in ipairs(KEYS) do
    gone, new = match(gone, new, key)
  end
  for _, t in ipairs(gone) do
    table.insert(by[t.path], made(t, nil))
  end
  for _, t in ipairs(new) do
    table.insert(by[t.path], made(nil, t))
  end
  for _, list in pairs(by) do
    table.sort(list, function(a, b)
      if (a.to == nil) ~= (b.to == nil) then
        return a.to ~= nil
      end
      return (a.to or a.from).line < (b.to or b.from).line
    end)
  end
  -- each test that changed by what it is now and by what it was
  local now, was = {}, {}
  for _, list in pairs(by) do
    for _, c in ipairs(list) do
      if c.state then
        now[c.to or false], was[c.from or false] = c, c
      end
    end
  end
  -- the test files as they were, with those of their tests that changed
  local from = {}
  for path in pairs(by) do
    local key = changes.key(C, path, 'from')
    if key then
      from[#from + 1] = {
        imports = imports(key, path),
        tests = vim.tbl_filter(function(t)
          return was[t] ~= nil
        end, M.read(key, path).tests),
      }
    end
  end
  C.tests, C.tests_now, C.tests_was, C.tests_from = by, now, was, from
  return by
end

--- The tests of `path` that changed, those to look at first on top: gone,
--- no longer run, checking less; then the rest in the file's order. For reading only.
---@param C seam.Changes
---@param path string
---@return seam.TestChange[]
function M.changed_in(C, path)
  local FIRST = { gone = 1, skipped = 2, todo = 2, only = 2, ['fewer checks'] = 3 }
  local by = M.changed(C)
  C.tests_in = C.tests_in or {}
  if C.tests_in[path] then
    return C.tests_in[path]
  end
  local out, at = {}, {}
  for i, c in ipairs(by[path] or {}) do
    if c.state then
      out[#out + 1], at[c] = c, i
    end
  end
  table.sort(out, function(a, b)
    local ra, rb = FIRST[a.note] or 9, FIRST[b.note] or 9
    return ra < rb or (ra == rb and at[a] < at[b])
  end)
  C.tests_in[path] = out
  return out
end

--- The tests the range changed that call `id` now, or where none does, call
--- what calls it; and those that named it at the range's start. One further
--- off, or only set up with it by what many tests share, is not about it.
---@param m table
---@param C seam.Changes
---@param id string
---@return seam.TestChange[]
function M.changed_of(m, C, id)
  C.tests_of = C.tests_of or {}
  if C.tests_of[id] then
    return C.tests_of[id]
  end
  local by, out, seen = M.changed(C), {}, {}
  local now, was = C.tests_now, C.tests_was
  local function put(c)
    if c and not seen[c] then
      seen[c] = true
      out[#out + 1] = c
    end
  end
  local direct = false
  for _, t in
    ipairs(M.of(m, id, function(path)
      return by[path] ~= nil
    end))
  do
    -- nearest first: past a changed test that calls it, one that calls a caller says
    -- nothing more, and what everything calls would count every test
    if t.hops > 1 or (t.hops == 1 and direct) then
      break
    end
    local c = not t.shared and now[t.test]
    if c then
      put(c)
      direct = direct or t.hops == 0
    end
  end
  local n = m.graph.nodes[id]
  local module = n.path:match '([^/]+)%.[^/]*$'
  local word = module .. '.' .. n.name
  local dotted = n.kind == 'value' and '%f[%w_$]' .. vim.pesc(word) .. '%f[^%w_$]'
  for _, f in ipairs(C.tests_from) do
    local spec = f.imports[n.name]
    -- by its own name, from its own file; or by its module's, `api.decks.list`
    local own = spec and (spec:match '[^/]+$' or ''):gsub('%.[jt]sx?$', '') == (module == 'index' and n.path:match '([^/]+)/[^/]+$' or module)
    for _, t in ipairs((own or dotted) and f.tests or {}) do
      if (own and names(t.text, n.name)) or (dotted and t.text:find(word, 1, true) and t.text:find(dotted)) then
        put(was[t])
      end
    end
  end
  table.sort(out, function(a, b)
    if a.path ~= b.path then
      return a.path < b.path
    end
    return (a.to or a.from).line < (b.to or b.from).line
  end)
  C.tests_of[id] = out
  return out
end

---@class seam.Tested how the code changed in a file, or in one function, is tested
---@field of integer the functions whose code changed, more than a comment
---@field none integer those of them no test reaches
---@field changed integer the tests changed that reach one of them
---@field new integer those of them that are new

--- How what the range changed in `path` is tested; in `id` alone with it.
---@param m table
---@param C seam.Changes
---@param path string
---@param id? string
---@return seam.Tested
function M.say(m, C, path, id)
  local d, out, seen = changes.file(C, path), { of = 0, none = 0, changed = 0, new = 0 }, {}
  for _, n in ipairs(id and { m.graph.nodes[id] } or M.subjects(m, path)) do
    local c = d and d.by[n.name]
    if c and c.state and c.state ~= 'gone' and not bare.only_said(C, path, c) then
      out.of = out.of + 1
      out.none = out.none + (#M.reach(m, n.id) == 0 and 1 or 0)
      for _, t in ipairs(M.changed_of(m, C, n.id)) do
        if not seen[t] then
          seen[t] = true
          out.changed = out.changed + 1
          out.new = out.new + (t.state == 'new' and 1 or 0)
        end
      end
    end
  end
  return out
end

return M
