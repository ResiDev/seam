-- The uses of a function, a value and a type as a walk's stops, on a model written by hand:
-- one stop a call, by file then line, tests last; a value's and a type's from the places
-- other files name them and the declarations of their own file; what the filter keeps out
-- counted; and where the walk says it is, in the head.
--   nvim -l tests/uses.lua
-- Exits 0 when nothing failed.
local root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h')
vim.opt.runtimepath:prepend(root)
local draw = require 'seam.draw'
local index = require 'seam.index'
local uses = require 'seam.uses'
local walk = require 'seam.walk'

local failures, checks = {}, 0
local function expect(ok, what, got)
  checks = checks + 1
  if not ok then
    failures[#failures + 1] = what .. (got ~= nil and ('  (got ' .. vim.inspect(got):gsub('%s+', ' ') .. ')') or '')
    io.stdout:write('FAIL ' .. failures[#failures] .. '\n')
  end
end
local function eq(got, want, what)
  expect(vim.deep_equal(got, want), what .. ': want ' .. vim.inspect(want):gsub('%s+', ' '), got)
end
-- each stop as the pane's list says it: where, then what it sits in, a test marked
local function said(stops)
  return vim.tbl_map(function(sp)
    local p = sp.place
    return ('%s:%d%s  %s%s'):format(p.path, p.line, p.col and (':' .. p.col) or '', sp.label, sp.dim and '  (test)' or '')
  end, stops)
end

local function id(path, line, name)
  return path .. ':' .. line .. ':' .. name
end
-- a node, its calls each `{ to, line, col }` as the index writes them, `col` 1-based
local function node(nid, calls, kind, last)
  local path, line, name = nid:match '^(.*):(%d+):(.*)$'
  return { id = nid, name = name, kind = kind or 'function', path = path, line = tonumber(line), end_line = last or (tonumber(line) + 9), calls = calls }
end

-- save() is called twice by run() and once by <Card>, by boot's file as it loads, by a
-- test, and by itself; LIMIT is a value of store.ts that run.ts names twice and store.ts's
-- own save() and LATER name; nothing calls idle().
local SAVE, IDLE, LIMIT, LATER = id('src/store.ts', 10, 'save'), id('src/store.ts', 30, 'idle'), id('src/store.ts', 3, 'LIMIT'), id('src/store.ts', 5, 'LATER')
local RUN, CARD, BOOT, TEST = id('src/run/run.ts', 20, 'run'), id('src/card/Card.tsx', 4, 'Card'), id('src/boot.ts', 0, ''), id('src/store.test.ts', 0, '')
local function model()
  local m = {
    graph = index.graph {
      node(SAVE, { { SAVE, 15, 5 } }),
      node(IDLE),
      node(LIMIT, nil, 'value', 3),
      node(LATER, nil, 'value', 5),
      node(RUN, { { SAVE, 27, 9 }, { SAVE, 22, 3 }, { SAVE, 27, 30 } }),
      node(CARD, { { SAVE, 8, 11 } }, 'component'),
      node(BOOT, { { SAVE, 2, 1 } }, 'module', 40),
      node(TEST, { { SAVE, 6, 3 } }, 'module', 40),
    },
    exports = {
      {
        id = LIMIT,
        name = 'LIMIT',
        kind = 'const',
        path = 'src/store.ts',
        uses = { { path = 'src/run/run.ts', line = 25, col = 7, role = 'read' }, { path = 'src/run/run.ts', line = 21, col = 12, role = 'read' } },
      },
      {
        id = id('src/model.ts', 2, 'Shelf'),
        name = 'Shelf',
        kind = 'interface',
        path = 'src/model.ts',
        line = 2,
        uses = {
          { path = 'src/run/run.ts', line = 20, col = 21, role = 'type' },
          { path = 'src/card/props.ts', line = 3, col = 10, role = 'type' },
        },
      },
    },
    users = {
      [LIMIT] = { LATER, RUN, SAVE },
      [id('src/model.ts', 2, 'Shelf')] = { RUN, id('src/card/props.ts', 2, 'Props'), id('src/model.ts', 9, 'Shelves') },
    },
    user_ids = {},
    byid = {},
    bykey = {},
    ispkg = {},
    pkgsorted = {},
    pkgcache = {},
  }
  for _, e in ipairs(m.exports) do
    m.byid[e.id] = e
    m.bykey[e.path .. ':' .. e.name] = e
  end
  return m
end
local m = model()
local fn = { kind = 'fn', id = SAVE }

-- a function: every call
eq(uses.name(m, fn), 'save()', 'a function is said as it is called')
eq(said((uses.stops(m, fn))), {
  'src/boot.ts:2:0  boot.ts',
  'src/card/Card.tsx:8:10  <Card>',
  'src/run/run.ts:22:2  run()',
  'src/run/run.ts:27:8  run()',
  'src/run/run.ts:27:29  run()',
  'src/store.ts:15:4  save()',
  'src/store.test.ts:6:2  store.test.ts  (test)',
}, "one stop a call, by file then line then where on the line, a call at a file's top named by the file, the test last")
local first = uses.stops(m, fn)[3].place
eq({ first.id, first.name }, { RUN, 'save' }, 'a stop holds the function the call sits in, and the name used')
eq(uses.stops(m, fn)[1].place.id, nil, 'a call as a file loads sits in no function')
eq(said((uses.stops(m, { kind = 'fn', id = IDLE }))), {}, 'a function nothing calls has no stops')
eq(uses.walk(m, { kind = 'fn', id = 'src/gone.ts:1:gone' }), nil, 'what the index does not know has no walk')

-- the filter: what used by hides is counted, not shown
local filtered = model()
filtered.visible = function(path, col)
  return not (col == 'used' and path:find '^src/run/')
end
local stops, hidden = uses.stops(filtered, fn)
eq({ #stops, hidden }, { 4, 3 }, 'the calls the filter hides from used by are counted apart')

-- a value: each place another file names it, and the declarations of its own file
local value = { kind = 'fn', id = LIMIT }
eq(uses.name(m, value), 'LIMIT', 'a value is said by its name')
eq(said((uses.stops(m, value))), {
  'src/run/run.ts:21:11  run()',
  'src/run/run.ts:25:6  run()',
  'src/store.ts:5  LATER',
  'src/store.ts:10  save()',
}, 'a value: other files where they name it; its own file, a stop a declaration on its first line')
local function named(path, line, name)
  expect(path == 'src/store.ts' and name == 'LIMIT', "the lines are asked of the declarations in the value's own file", { path, line, name })
  return line == 10 and { { line = 12, col = 9 }, { line = 14, col = 2 } } or {}
end
eq(said((uses.stops(m, value, { named = named }))), {
  'src/run/run.ts:21:11  run()',
  'src/run/run.ts:25:6  run()',
  'src/store.ts:5  LATER',
  'src/store.ts:12:9  save()',
  'src/store.ts:14:2  save()',
}, 'with the file read, a stop each place the declaration writes the name')

-- a type: where it is named, and the functions that give or take it without naming it
local ty = { kind = 'type', name = 'Shelf', path = 'src/model.ts' }
eq(said((uses.stops(m, ty))), {
  'src/card/props.ts:3:9  props.ts',
  'src/model.ts:9  model.ts',
  'src/run/run.ts:20:20  run()',
}, 'a type: each place another file names it, a declaration of its own file; in a type, by the file')
local function holder(path, line)
  return path == 'src/card/props.ts' and line == 3 and 'Props' or nil
end
eq(said((uses.stops(m, ty, { holder = holder })))[1], 'src/card/props.ts:3:9  Props', 'with the file read, a use in a type is named by the type')
m.flows = { Shelf = { name = 'Shelf', decls = { m.exports[2] }, gives = { IDLE, RUN }, takes = { { id = CARD, param = 'p' }, { id = CARD, param = 'q' } } } }
eq(said((uses.stops(m, ty))), {
  'src/card/Card.tsx:4  <Card>',
  'src/card/props.ts:3:9  props.ts',
  'src/model.ts:9  model.ts',
  'src/run/run.ts:20:20  run()',
  'src/store.ts:30  idle()',
}, 'a type: the functions that give or take it without writing its name, once each, on their own line; one that writes it is the place it writes it')
m.flows.Shelf.decls[2] = { name = 'Shelf', path = 'src/other.ts' }
eq(#uses.stops(m, ty), 3, 'two types of one name: whose makers and takers they are is not known, and none is a stop')
eq(uses.at(m, 'src/card/props.ts', 3, 9).id, id('src/model.ts', 2, 'Shelf'), 'the export named at a place in another file')
eq(uses.at(m, 'src/card/props.ts', 3, 2), nil, 'no export is named off a name')

-- the walk, and what its head says
local w = uses.walk(m, fn)
eq({ w.kind, w.of, w.word, w.one, #w.stops, w.hidden }, { 'uses', 'uses of save()', 'use', 'use of save()', 7, 0 }, "the walk of a function's uses")
local function head(at)
  w.at = at
  local r = draw.row()
  walk.head(r, w, 120)
  return r:text()
end
eq(head(4), '   │   uses of save()  ›  run()   4/7', 'the head: what the walk is of, the stop, which of how many')
eq(head(7), '   │   uses of save()  ›  store.test.ts   7/7', 'the head on the last stop')

io.stdout:write(('uses: %d checks, %d failures\n'):format(checks, #failures))
os.exit(#failures == 0 and 0 or 1)
