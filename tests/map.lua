-- The Map as data, on a graph written by hand: what a function calls and
-- reaches, the folders and files the Map names, the calls across an edge;
-- both ways, by folder and file; the flow; what a type's takers give.
--   nvim -l tests/map.lua
-- Exits 0 when nothing failed.
local root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h')
vim.opt.runtimepath:prepend(root)
local index = require 'seam.index'
local data = require 'seam.map.data'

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
local function texts(rows)
  return vim.tbl_map(function(r)
    return (r:text():gsub('%s+$', ''))
  end, rows)
end
local function has(rows, s)
  for _, t in ipairs(texts(rows)) do
    if t:find(s, 1, true) then
      return true
    end
  end
  return false
end

-- two packages. run() calls a b c d e, in that order; a calls a1..a5, a1
-- calls run back; b and c are in pa/src/st, d at pa's top, e in pb; a test
-- and pb's main call run; b calls c.
local function id(path, line, name)
  return path .. ':' .. line .. ':' .. name
end
local RUN, A, B, C, D, E =
  id('pa/src/run/run.ts', 10, 'run'),
  id('pa/src/run/up.ts', 1, 'a'),
  id('pa/src/st/s.ts', 1, 'b'),
  id('pa/src/st/s.ts', 9, 'c'),
  id('pa/src/top.ts', 1, 'd'),
  id('pb/src/x.ts', 1, 'e')
local A1, A2, A3, A4, A5 =
  id('pa/src/run/up.ts', 10, 'a1'),
  id('pa/src/run/up.ts', 20, 'a2'),
  id('pa/src/run/up.ts', 30, 'a3'),
  id('pa/src/run/up.ts', 40, 'a4'),
  id('pa/src/run/up.ts', 50, 'a5')
local TEST, MAIN = id('pa/src/run/run.test.ts', 3, 't'), id('pb/src/main.ts', 0, '')
local function node(nid, calls_, kind)
  local path, line, name = nid:match '^(.*):(%d+):(.*)$'
  local cs = {}
  for i, c in ipairs(calls_ or {}) do
    cs[i] = { c, tonumber(line) + i, 3 }
  end
  return { id = nid, name = name, kind = kind or 'function', path = path, line = tonumber(line), end_line = tonumber(line) + 8, calls = cs }
end
local m = {
  graph = index.graph {
    node(RUN, { A, B, C, D, E, A }),
    node(A, { A1, A2, A3, A4, A5 }),
    node(A1, { RUN }),
    node(A2),
    node(A3),
    node(A4),
    node(A5),
    node(B, { C }),
    node(C),
    node(D),
    node(E),
    node(TEST, { RUN }),
    node(MAIN, { RUN }, 'module'),
  },
  exports = {},
  ispkg = { pa = true, pb = true },
  pkgsorted = { 'pa', 'pb' },
  pkgcache = {},
}

-- the facts
eq(data.calls(m, RUN), { A, B, C, D, E }, 'run calls each once, in the order first written')
local callers, tests = data.callers(m, RUN)
eq({ callers, tests }, { { A1, MAIN }, { TEST } }, 'who calls run: tests apart')
eq(data.reach(m, RUN), 10, 'run reaches every function under it, itself not counted')
eq(data.reach(m, A1), 10, 'a1 reaches run and all it reaches, a1 not counted')
eq(data.reach(m, B), 1, 'b reaches c')
eq(data.where(m, 'pa/src/st/s.ts', RUN), 'st/', 'a folder in the same package from its src/')
eq(data.where(m, 'pa/src/top.ts', RUN), 'pa/src/ files', "the package's top")
eq(data.where(m, 'pb/src/x.ts', RUN), 'pb/src/', 'another package from its name')
eq(data.short(m, 'pa/src/run/run.ts', 'pa/src/x'), 'run/run.ts', 'a file in the same package')
eq(data.short(m, 'pb/src/x.ts', 'pa/src/x'), 'pb/src/x.ts', 'a file in another package')
-- the names taken from libraries: each use in the innermost function, the
-- libraries used most first, then their names used most, tests last
m.libs = {
  { library = 'clsx', name = 'clsx', uses = { { path = 'pa/src/run/run.ts', line = 15, col = 3 } } },
  {
    library = 'react',
    name = 'useRef',
    uses = { { path = 'pa/src/run/run.ts', line = 14, col = 3 } },
  },
  {
    library = 'react',
    name = 'useState',
    uses = {
      { path = 'pa/src/run/run.ts', line = 12, col = 3 },
      { path = 'pa/src/run/up.ts', line = 2, col = 5 },
      { path = 'pa/src/run/up.ts', line = 12, col = 1 },
      { path = 'pa/src/run/up.ts', line = 100, col = 1, top = 'list' },
    },
  },
  { library = 'vitest', name = 'it', uses = { { path = 'pa/src/run/run.test.ts', line = 4, col = 1 } } },
}
eq(data.owner(m, 'pa/src/run/up.ts', 12).id, A1, 'a use is in the function whose lines hold it')
eq(data.owner(m, 'pa/src/run/up.ts', 100), nil, 'past every function, in none')
local function libs(inside)
  return vim.tbl_map(function(l)
    return l.library .. ' ' .. l.name .. ' ' .. #l.uses
  end, data.libraries(m, inside))
end
local within_run = data.within 'pa/src/run'
eq(
  libs(function(p)
    return within_run(p)
  end),
  { 'react useState 4', 'react useRef 1', 'clsx clsx 1', 'vitest it 1' },
  'a folder: react used most, its names used most first, a test last'
)
eq(
  vim.tbl_map(function(u)
    return u.id
  end, data.libraries(m, within_run)[1].uses),
  { RUN, A, A1 },
  'each use with the function it is in'
)
local past = data.libraries(m, within_run)[1].uses[4]
eq({ past.id, past.top }, { nil, 'list' }, 'outside every function, the declaration holding it')
eq(
  libs(function(p, l)
    return p == 'pa/src/run/run.ts' and l >= 10 and l <= 18
  end),
  { 'react useRef 1', 'react useState 1', 'clsx clsx 1' },
  "a function: only its lines'"
)
local into, out = data.crossing(m, data.within 'pa/src/st')
eq(#into, 2, 'into st/: run calls b and c')
eq(#out, 0, 'st/ calls nothing outside')
into, out = data.crossing(m, data.within 'pa/src/run/run.ts')
eq(
  vim.tbl_map(function(e)
    return e.from
  end, into),
  { A1, MAIN },
  "into run.ts: a1 and main's top level, the test left out"
)
eq(#out, 5, 'out of run.ts: a b c d e')

-- both ways: each side a folder, its files, each file's names after it
local both = require 'seam.map.both'
local function it(folder, path, name)
  return { folder = folder, path = path, segs = { { name, 'SeamMapFn' } } }
end
local L = both.side(
  { it('st/', 'a/st/s.ts', 'b'), it('ck/', 'a/ck/c.ts', 'c'), it('st/', 'a/st/s.ts', 'b2'), it('st/', 'a/st/t.ts', 'd') },
  40,
  { side = 'left' }
)
rows = both.draw(L, both.side({ it('up/', 'a/up/u.ts', 'u') }, 40, { side = 'right' }), { { 'mid', 'SeamBold' } })
eq(texts(rows), {
  ' st/',
  '   s.ts  b  b2 ╶┐',
  '   t.ts  d ╶────┤             up/',
  '                ├──╴mid ╶──────╴u.ts  u',
  ' ck/            │',
  '   c.ts  c ╶────┘',
}, 'both ways: the folders with the most first, an empty row between them, a file a line, its names after it, joined to the centre')
local many = {}
for i = 1, 60 do
  many[i] = it('st/', 'a/st/s.ts', 'f' .. i)
end
local function widest(lines)
  local n = 0
  for _, l in ipairs(lines) do
    local w = l.indent or 0
    for _, s in ipairs(l.segs) do
      w = w + vim.api.nvim_strwidth(s[1])
    end
    n = math.max(n, w)
  end
  return n
end
local cut = both.side(many, 50, { side = 'left' })
expect(#cut > 2, 'no cap: a side with room lists every name', #cut)
expect(widest(cut) <= 50, 'names wrap to the room', widest(cut))
-- after a long file name the names keep their room, the line going on right
local long_file = 'a/st/' .. string.rep('x', 40) .. '.ts'
local longs = vim.tbl_map(function(i)
  return it('st/', long_file, 'f' .. i)
end, { 1, 2, 3, 4, 5, 6, 7, 8 })
local past = both.side(longs, 50, { side = 'left' })
eq(#past, 2, 'names after a long file name not squeezed: the eight on one line')
expect(widest(past) > 50, 'a line past the room goes on right', widest(past))
eq({ both.rooms(10, 80, 100, 10) }, { 10, 68 }, 'the narrower side what it needs, the wider the rest')
local cv = require('seam.map.canvas').new()
cv:put(0, 0, string.rep('x', 300))
cv:h(300, 302, 0)
eq(texts(cv:rows(1)), { ' ' .. string.rep('x', 300) .. '╶─╴' }, 'the canvas cuts nothing: a long row goes on right, no …')

-- which groups close to fit: the fewest names first, never one opened by hand
local fold = require 'seam.map.fold'
local function grp(key, lines, n)
  return { key = key, lines = lines, n = n }
end
local three = { grp('a', 10, 9), grp('b', 4, 3), grp('c', 6, 5) }
eq(fold.closed(three, 20, {}), {}, 'fits: nothing closed')
eq(fold.closed(three, 17, {}), { b = true }, 'too tall: the fewest names closed first, until it fits')
eq(fold.closed(three, 12, {}), { b = true, c = true }, 'taller still: the next fewest too')
eq(fold.closed(three, 11, { b = true }), { a = true }, 'one opened by hand is never closed; c, closed on the way, fits again once a is')
eq(fold.closed({ grp('big', 30, 20), grp('small', 3, 2) }, 10, {}), { big = true }, 'one too tall for the pane does not close the others')
eq(fold.closed(three, 17, { b = true }), {}, 'opening one closes no other: it counts as its one line')
eq(fold.closed(three, 1, {}), { a = true, b = true, c = true }, 'no room: every group still its one line')
eq(fold.closed({ grp('x', 2, 1), grp('y', 2, 1) }, 3, {}), { y = true }, 'among equals the later closes first')

eq(fold.closed(three, 20, { a = false }), { a = true }, 'closed by hand, though it fits')
eq(fold.closed(three, 20, {}, 'shut'), { a = true, b = true, c = true }, 'all closed, though they fit')
eq(fold.closed(three, 20, { b = true }, 'shut'), { a = true, c = true }, 'all closed but the one opened by hand since')
eq(fold.closed(three, 1, {}, 'open'), {}, 'all open, though they do not fit')
eq(fold.closed(three, 1, { c = false }, 'open'), { c = true }, 'all open but the one closed by hand since')

-- what is in a group says which, for za, wherever on it the cursor is
local shared = { kind = 'fn', id = 'x' }
local tagged = fold.inside({ { 'a', 'H', shared }, { '  ' }, { 'b', 'H', shared, from = true } }, 'left:st/')
eq(tagged[1][3], { kind = 'fn', id = 'x', group = 'left:st/' }, 'a name says its group')
eq(shared, { kind = 'fn', id = 'x' }, 'the piece given is left as it was')
expect(tagged[1][3] == tagged[3][3] and tagged[2][3] == nil and tagged[3].from, 'one name in two pieces is still one; a gap stands for nothing')

-- a side past its budget: its smallest folders closed to a line, named,
-- with how many names in how many files
local tall = {}
for i = 1, 6 do
  tall[#tall + 1] = it('big/', 'a/big/b' .. i .. '.ts', 'g' .. i)
end
tall[#tall + 1] = it('small/', 'a/small/s.ts', 's1')
tall[#tall + 1] = it('small/', 'a/small/t.ts', 's2')
local function side_texts(lines)
  return vim.tbl_map(function(l)
    return string.rep(' ', l.indent or 0) .. table.concat(vim.tbl_map(function(s)
      return s[1]
    end, l.segs))
  end, lines)
end
eq(side_texts(both.side(tall, 40, { side = 'left', budget = 9 })), {
  'big/',
  '  b1.ts  g1',
  '  b2.ts  g2',
  '  b3.ts  g3',
  '  b4.ts  g4',
  '  b5.ts  g5',
  '  b6.ts  g6',
  '',
  '▸ small/  2 names in 2 files',
}, 'a side too tall: the folder with fewest names closed to its line')
local opened = both.side(tall, 40, { side = 'left', budget = 9, open = { ['left:small/'] = true } })
eq(#opened, 11, 'opened by hand: shown whole, taller than the budget')
local closed = both.side(tall, 40, { side = 'left', budget = 9 })
eq(closed[#closed].segs[1][3], { fold = 'left:small/', label = 'small/' }, 'the closed line opens its folder')

eq(side_texts(both.side(tall, 40, { side = 'left', all = 'shut' })), {
  '▸ big/  6 names in 6 files',
  '',
  '▸ small/  2 names in 2 files',
}, 'every folder closed')
-- the order: folders the most names first or A to Z; in them files A to Z,
-- in each its names A to Z whatever their case, a test's after
local mixed = {
  it('b/', 'a/b/z.ts', 'zed'),
  it('b/', 'a/b/Y.ts', 'why'),
  it('b/', 'a/b/z.ts', 'Abe'),
  it('a/', 'a/a/x.ts', 'ex'),
}
mixed[5] = vim.tbl_extend('force', it('b/', 'a/b/z.ts', 'aTest'), { last = true })
eq(side_texts(both.side(mixed, 40, { side = 'left' })), {
  'b/',
  '  Y.ts  why',
  '  z.ts  Abe  zed  aTest',
  '',
  'a/',
  '  x.ts  ex',
}, 'the folder with the most names first, its files and names A to Z')
eq(side_texts(both.side(mixed, 40, { side = 'left', by_name = true }))[1], 'a/', 'by name: the folders A to Z')

-- the flow: the calls above under their heads, a line down through them
-- into the row, from its name on down to its callers' heads
local flow = require 'seam.map.flow'
local function c(s)
  return { { s } }
end
rows = flow.draw({
  {
    head = c 's/',
    items = { { cols = { c 's.ts:12', c 'b' }, tail = c '(A)   →  B' }, { cols = { c '    :14', c 'cc' }, tail = c '()   nothing' } },
  },
  { head = c 'k/', items = { { cols = { c 'c.ts:20', c 'd' }, tail = c '(B, A)   →  C' } } },
}, { segs = { { '(A)' }, { ' → ' }, { 'mid' }, { ' → ' }, { 'C' } }, from = 3 }, {
  { head = c 'u/', items = { { cols = { c 'u.ts:3', c 'u' }, tail = c '(C)' } } },
}, { width = 80 })
eq(
  texts(rows),
  {
    '  ┌─ s/',
    '  │    s.ts:12  b    (A)   →  B',
    '  │        :14  cc   ()   nothing',
    '  │',
    '  ├─ k/',
    '  │    c.ts:20  d    (B, A)   →  C',
    '  │',
    '  └──▶ (A) → mid → C',
    '              │',
    '         ┌────┘',
    '         │',
    '         └─ u/',
    '              u.ts:3  u   (C)',
  },
  'the flow: heads on the line down into the row, an empty row between them, where and the name in columns, the signature after, the callers from its name, under the row'
)
-- a signature too long for the pane goes on under itself, nothing cut
local long = flow.wrap(c '(Alpha, Beta, Gamma, Delta)   →  Epsilon', 16)
eq(
  vim.tbl_map(function(l)
    return table.concat(vim.tbl_map(function(s)
      return s[1]
    end, l))
  end, long),
  { '(Alpha, Beta,', 'Gamma, Delta)', '→  Epsilon' },
  'a line too long breaks between words, nothing cut'
)
-- a row too long goes on right of the line falling from its name
rows = flow.draw({}, {
  segs = { { '(A)' }, { ' → ' }, { 'mid' }, { ' → ' }, { 'Alpha Beta Gamma Delta' } },
  from = 3,
}, { { head = c 'u/', items = { { cols = { c 'u.ts:3', c 'u' } } } } }, { width = 20 })
eq(texts(rows), {
  ' (A) → mid → Alpha',
  '        │ Beta Gamma',
  '        │ Delta',
  '        │',
  '   ┌────┘',
  '   │',
  '   └─ u/',
  '        u.ts:3  u',
}, "the row's lines under its name go on right of the line from it")
-- by folder an empty row between files
rows = flow.draw({
  { head = c 's/', items = { { cols = { c 'a.ts:1', c 'a' } }, { gap = true, cols = { c 'b.ts:2', c 'b' } } } },
}, { segs = c 'mid' }, {}, { width = 80 })
eq(texts(rows), {
  '  ┌─ s/',
  '  │    a.ts:1  a',
  '  │',
  '  │    b.ts:2  b',
  '  │',
  '  └──▶ mid',
}, 'an empty row between files')
-- a flow taller than the pane: both sides share it, the group with the
-- fewest names closed to its head and count
local function items_of(prefix, n)
  local out = {}
  for i = 1, n do
    out[i] = { cols = { c(prefix .. i) } }
  end
  return out
end
local tops = { { head = c 'a/', items = items_of('a', 5) }, { head = c 'b/', items = items_of('b', 2), files = 2 } }
local bots = { { head = c 'u/', items = items_of('u', 3) } }
rows = flow.draw(tops, { segs = c 'mid' }, bots, { width = 80 })
expect(has(rows, 'b1') and not has(rows, '▸'), 'a flow that fits: nothing closed', texts(rows))
rows = flow.draw(tops, { segs = c 'mid' }, bots, { width = 80, height = 17 })
eq(texts(rows), {
  '  ┌─ a/',
  '  │    a1',
  '  │    a2',
  '  │    a3',
  '  │    a4',
  '  │    a5',
  '  │',
  '  ├─ ▸ b/  2 names in 2 files',
  '  │',
  '  └──▶ mid ──┐',
  '             │',
  '             │',
  '             └─ u/',
  '                  u1',
  '                  u2',
  '                  u3',
}, 'a flow too tall: the group with fewest names closed to a line, every head still named')
rows = flow.draw(tops, { segs = c 'mid' }, bots, { width = 80, height = 17, open = { ['left:b/'] = true } })
expect(has(rows, 'b2') and not has(rows, '▸'), 'a group opened by hand stays open', texts(rows))

-- a type's flow: In makes Model by mk; Model taken by tk1 giving Out, tk2
-- giving Model back, tk3 a boolean; Out taken by o1 giving In
local function sig(params, ret)
  local ps = {}
  for i, t in ipairs(params) do
    ps[i] = { name = 'p' .. i, type = t }
  end
  return { params = ps, ret = ret, text = '' }
end
local MK, TK1, TK2, TK3, O1 =
  id('pa/src/t.ts', 1, 'mk'), id('pa/src/t.ts', 2, 'tk1'), id('pa/src/t.ts', 3, 'tk2'), id('pa/src/t.ts', 4, 'tk3'), id('pa/src/t.ts', 5, 'o1')
local tm = {
  graph = index.graph { node(MK), node(TK1), node(TK2), node(TK3), node(O1) },
  sigs = {
    [MK] = sig({ 'In' }, 'Model'),
    [TK1] = sig({ 'Model' }, 'Out'),
    [TK2] = sig({ 'Model' }, 'Model'),
    [TK3] = sig({ 'Model' }, 'boolean'),
    [O1] = sig({ 'Out' }, 'In'),
  },
  flows = {
    Model = { gives = { MK, TK2 }, takes = { { id = TK1 }, { id = TK2 }, { id = TK3 } }, decls = {} },
    Out = { gives = { TK1 }, takes = { { id = O1 } }, decls = {} },
    In = { gives = { O1 }, takes = { { id = MK } }, decls = {} },
  },
  ispkg = { pa = true },
  pkgsorted = { 'pa' },
  pkgcache = {},
}
eq({ data.gives(tm, TK1) }, { 'Out', true }, 'tk1 gives Out, a repo type')
eq({ data.gives(tm, TK3) }, { 'boolean', false }, 'tk3 gives a boolean')
io.stdout:write(('map: %d checks, %d failures\n'):format(checks, #failures))
os.exit(#failures == 0 and 0 or 1)
