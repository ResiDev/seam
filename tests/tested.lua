-- What tests what, on a small repo written here with git and indexed by
-- scripts/extract.lua: the tests of a file by their titles; those that
-- reach a function, straight, by a helper, by what sets them up, through
-- others and through an object of modules; the tests a range changed, each
-- against what it was; and what the reading list and the Tests view say.
--   nvim -l tests/tested.lua
-- Exits 0 when nothing failed.
local root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h')
vim.opt.runtimepath:prepend(root)
vim.env.XDG_STATE_HOME = vim.fn.tempname()
local changes = require 'seam.changes'
local code = require 'seam.code'
local index = require 'seam.index'
local st = require 'seam.state'
local tested = require 'seam.tested'

local failures, checks = {}, 0
local function eq(got, want, what)
  checks = checks + 1
  if not vim.deep_equal(got, want) then
    failures[#failures + 1] = what .. ': want ' .. vim.inspect(want):gsub('%s+', ' ') .. '  (got ' .. vim.inspect(got):gsub('%s+', ' ') .. ')'
    io.stdout:write('FAIL ' .. failures[#failures] .. '\n')
  end
end

local repo = vim.fn.tempname()
local function write(path, text)
  vim.fn.mkdir(vim.fs.dirname(repo .. '/' .. path), 'p')
  vim.fn.writefile(vim.split(vim.trim(text), '\n'), repo .. '/' .. path)
end
local function git(...)
  local r = vim.system({ 'git', '-C', repo, '-c', 'user.name=t', '-c', 'user.email=t@t', ... }, { text = true }):wait()
  assert(r.code == 0, r.stderr)
end
vim.fn.mkdir(repo, 'p')
git('init', '-q')

write('package.json', '{ "name": "t" }')
write(
  'src/sum.ts',
  [[
export function sum(a: number, b: number) {
  return a + b;
}
export function total(xs: number[]) {
  return start(xs).reduce(sum, 0);
}
function start(xs: number[]) {
  return xs;
}
/** Not tested. */
export function lonely() {
  return 1;
}
export const LIMIT = 10;
]]
)
write(
  'src/sum.test.ts',
  [[
import { describe, expect, it, test } from 'vitest';
import { sum, total } from './sum';
import { makeRow } from './support.test';

const cases = [1, 2];

function add(n: number) {
  return sum(n, 1);
}

describe('sum', () => {
  // what it is for
  it('adds two', () => {
    expect(sum(1, 2)).toBe(3);
    expect(sum(2, 2)).toBe(4);
  });
  it('adds one by a helper', () => {
    expect(add(1)).toBe(2);
  });
  describe('of a list', () => {
    const board = () => total([1, 2]);
    it("takes the board's rows", () => {
      expect(board()).toBe(3);
    });
    it('is set up by nothing', () => {
      expect(1).toBe(1);
    });
  });
  it.each(cases)('counts %s', (n) => {
    expect(n).toBeGreaterThan(0);
  });
});
it('has a row', () => {
  expect(makeRow()).toBe(3);
});
test.todo('one day');
test('is going away with a long enough body to be known by', () => {
  expect(total([5, 6, 7, 8, 9])).toBe(35);
});
test('moves to the other file', () => {
  expect(total([1, 2, 3, 4, 5, 6, 7, 8, 9])).toBe(45);
});
]]
)
write(
  'src/support.test.ts',
  [[
import { sum } from './sum';
export function makeRow() {
  return sum(1, 2);
}
]]
)
-- a Convex backend, its `_generated` not there, and an object of modules
write(
  'convex/decks/queries.ts',
  "import { sum } from '../../src/sum';\nexport const list = query({ handler: () => sum(1, 2) });\nexport const other = query({ handler: () => 1 });"
)
write(
  'convex/decks/list.test.ts',
  "import { api } from '../_generated/api';\nit('lists them', async () => {\n  expect(await t.query(api.decks.queries.list, {})).toEqual([]);\n});"
)
write('src/backend/cards.ts', 'export const all = query(() => []);')
write('src/backend/api.ts', "import * as cards from './cards';\nexport const api = references({ cards });")
write('src/backend/cards.test.ts', "import { api } from './api';\nit('gives all', () => {\n  expect(run(api.cards.all)).toEqual([]);\n});")
git('add', '.')
git('commit', '-q', '-m', 'a')

local function indexed()
  local out = vim.fn.tempname()
  local r = vim.system({ vim.v.progpath, '--headless', '--clean', '-l', root .. '/scripts/extract.lua', repo, out }, { text = true }):wait()
  assert(r.code == 0, r.stderr)
  local m = index.made(table.concat(vim.fn.readfile(out), '\n'))
  code.root = repo
  code.reset()
  return m
end
st.root = repo
local m = indexed()
eq(m.version, index.VERSION, 'the index as seam reads it')

---------------------------------------------------------------- the tests of a file

local T = 'src/sum.test.ts'
local function ids(tests)
  return vim.tbl_map(function(t)
    return t.id .. (t.off and ' (' .. t.off .. ')' or '')
  end, tests)
end
local tests = tested.read(T, T).tests
eq(ids(tests), {
  'sum › adds two',
  'sum › adds one by a helper',
  "sum › of a list › takes the board's rows",
  'sum › of a list › is set up by nothing',
  'sum › counts %s',
  'has a row',
  'one day (todo)',
  'is going away with a long enough body to be known by',
  'moves to the other file',
}, 'each test by its titles, one of a table and a todo too')
eq({ tests[1].line, tests[1].s, tests[1].e, tests[1].expects }, { 13, 12, 16, 2 }, 'where it is, the comment over it with it, and the checks in it')

---------------------------------------------------------------- the tests that reach a function

local function id(path, name)
  for k, n in pairs(m.graph.nodes) do
    if n.path == path and n.name == name then
      return k
    end
  end
end
local function reached(path, name)
  return vim.tbl_map(function(x)
    return ('%d %s%s%s%s'):format(
      x.hops,
      x.test.title,
      x.helper and ' by ' .. x.helper or '',
      x.shared and ' of ' .. x.shared or '',
      x.set_up and ' set up' or ''
    )
  end, tested.of(m, id(path, name)))
end
eq(reached('src/sum.ts', 'sum'), {
  '0 adds two',
  '0 adds one by a helper by add',
  '0 has a row by makeRow of src/support.test.ts',
  '1 lists them',
  "1 takes the board's rows set up",
  '1 is going away with a long enough body to be known by',
  '1 moves to the other file',
}, 'those that call it, by a helper of their file, set up by one of another; then those through what calls it')
eq(reached('src/sum.ts', 'total'), {
  "0 takes the board's rows set up",
  '0 is going away with a long enough body to be known by',
  '0 moves to the other file',
}, "what a suite declares is of the tests that name it, not of all the suite's")
eq(reached('src/sum.ts', 'lonely'), {}, 'one no test reaches')
eq(reached('convex/decks/queries.ts', 'list'), { '0 lists them' }, "a Convex function by its module's path, `api` not in git")
eq(reached('convex/decks/queries.ts', 'other'), {}, 'and not the one beside it')
eq(reached('src/backend/cards.ts', 'all'), { '0 gives all' }, 'one named through an object of modules')
eq(
  vim.tbl_map(function(n)
    return n.name
  end, tested.subjects(m, 'src/sum.ts')),
  { 'sum', 'total', 'start', 'lonely' },
  'what a file has to be tested: no constant'
)

---------------------------------------------------------------- what the range changed

local lines = vim.fn.readfile(repo .. '/' .. T)
local text = table.concat(lines, '\n')
local function swap(a, b)
  local s, e = text:find(a, 1, true)
  assert(s, a)
  text = text:sub(1, s - 1) .. b .. text:sub(e + 1)
end
swap('    expect(sum(2, 2)).toBe(4);\n', '')
swap("it('adds one by a helper'", "it.skip('adds one by a helper'")
swap('expect(board()).toBe(3)', 'expect(board()).toBe(1 + 2)')
swap("it('is set up by nothing', () => {\n      expect(1)", "it('is set up by nobody', () => {\n      expect(1)")
swap("it('has a row'", "it('has a new row', () => {\n  expect(1).toBe(1);\n});\nit('has a row'")
text = text:sub(1, text:find("test('is going away", 1, true) - 1)
write(T, text)
write(
  'src/more.test.ts',
  "import { total } from './sum';\ntest('moves to the other file', () => {\n  expect(total([1, 2, 3, 4, 5, 6, 7, 8, 9])).toBe(45);\n});"
)
local sum = table.concat(vim.fn.readfile(repo .. '/src/sum.ts'), '\n')
sum = sum:gsub('return a %+ b', 'return b + a'):gsub('Not tested', 'Never tested')
write('src/sum.ts', sum)
write(
  'convex/decks/queries.ts',
  "import { sum } from '../../src/sum';\nexport const list = query({ handler: () => sum(1, 2) });\nexport const other = query({ handler: () => 2 });"
)
m = indexed()

local function ask()
  local landed = false
  changes.ask(repo, function()
    landed = true
  end)
  assert(vim.wait(10000, function()
    return landed
  end, 10))
  return assert(changes.get())
end
local C = ask()
local function said(list)
  return vim.tbl_map(function(c)
    return c.state .. ' ' .. (c.to or c.from).title .. (c.note and ': ' .. c.note or '') .. (c.moved and ' from ' .. c.moved or '')
  end, list)
end
eq(said(tested.changed_in(C, T)), {
  'gone is set up by nothing: gone',
  'gone is going away with a long enough body to be known by: gone',
  'changed adds one by a helper: skipped',
  'changed adds two: fewer checks',
  "changed takes the board's rows",
  'new is set up by nobody',
  'new has a new row',
}, 'what a test file lost first; one with a short body under another title is not guessed at')
eq(said(tested.changed_in(C, 'src/more.test.ts')), {}, 'one moved whole to another file did not change')
eq({ tested.changed(C)['src/more.test.ts'][1].moved }, { T }, 'and is known from where')
eq(said(tested.changed_of(m, C, id('src/sum.ts', 'sum'))), {
  'changed adds two: fewer checks',
  'changed adds one by a helper: skipped',
}, 'of a function, those that call it, and with one of them not those that call its caller')
eq(
  said(tested.changed_of(m, C, id('src/sum.ts', 'total'))),
  { "changed takes the board's rows", 'gone is going away with a long enough body to be known by: gone' },
  'and one that did, gone'
)
eq(said(tested.changed_of(m, C, id('src/sum.ts', 'start'))), { "changed takes the board's rows" }, 'where none calls it, those that call its caller')
eq(tested.say(m, C, 'src/sum.ts'), { of = 1, none = 0, changed = 2, new = 0 }, 'of a file, the functions whose code changed: not the one whose comment did')
eq(tested.say(m, C, 'convex/decks/queries.ts'), { of = 1, none = 1, changed = 0, new = 0 }, 'one changed that no test reaches')

---------------------------------------------------------------- the reading list

local reading = require 'seam.reading'
local list
vim.wait(5000, function()
  list = reading.list(m, C)
  return list ~= nil
end, 5)
vim.wait(5000, function()
  return vim.iter(list):all(function(e)
    return e.tests ~= nil
  end)
end, 5)
local words = {}
for _, e in ipairs(list) do
  words[e.path] = e.tests and e.tests.text or '-'
end
eq(words, {
  ['src/sum.ts'] = '2 changed',
  ['convex/decks/queries.ts'] = 'none',
  ['src/sum.test.ts'] = '2 gone',
  ['src/more.test.ts'] = 'moved',
}, 'the column of the list')
local rows = reading.rows(m, { order = 'read', flat = true, open = { ['f:' .. T] = true, ['f:src/sum.ts'] = true } })
local opened = {}
for _, r in ipairs(rows) do
  if r.depth == 1 then
    opened[#opened + 1] = r.kind .. ' ' .. (r.name or m.graph.nodes[r.id].name) .. ' ' .. (r.tests and r.tests.text or '-')
  end
end
eq(opened, {
  'fn sum 2 changed',
  'fn lonely comment',
  'test is set up by nothing gone',
  'test is going away with a long enough body to be known by gone',
  'test adds one by a helper skipped',
  'test adds two fewer checks',
  "test takes the board's rows -",
  'test is set up by nobody -',
  'test has a new row -',
}, 'opened: each function changed and how it is tested, each test changed and what became of it')

local sum_key = 'f:src/sum.ts\n' .. id('src/sum.ts', 'sum')
opened = {}
for _, r in ipairs(reading.rows(m, { order = 'read', flat = true, open = { ['f:src/sum.ts'] = true, [sum_key] = true } })) do
  if r.depth == 2 then
    opened[#opened + 1] = r.kind .. ' ' .. r.name .. ' ' .. (r.tests and r.tests.text or '-')
    st.outline = { order = 'read' }
    eq({ r.path, reading.path_of(r) }, { T, 'src/sum.ts' }, 'a test under a function is in the test file, read with the function')
  elseif r.kind == 'fn' then
    opened[#opened + 1] = m.graph.nodes[r.id].name .. (r.can_open and ' opens' or '')
  end
end
eq(opened, { 'sum opens', 'test adds two fewer checks', 'test adds one by a helper skipped', 'lonely' }, 'a function opened: the tests that changed with it')

---------------------------------------------------------------- the view

local view = require 'seam.views.tests'
local function drawn(row, display)
  local out = {}
  view.draw(out, row, m, display, { width = 100 })
  return vim.tbl_map(function(r)
    return (r:text():gsub('%s+$', ''))
  end, out)
end
local function has(t, s)
  for _, l in ipairs(t) do
    if l:find(s, 1, true) then
      return true
    end
  end
  return false
end
st.diff = nil
local d = drawn({ kind = 'fn', id = id('src/sum.ts', 'sum') }, 'all')
eq(d[1], ' 2 tests call it, 3 more through other functions', 'of a function, how many call it')
eq(
  { has(d, '~ ▸ adds two'), has(d, 'by add()'), has(d, '1 test set up with it, by makeRow()'), has(d, 'total()   2 tests') },
  { true, true, true, true },
  'each with its sign, how it gets there, and those through others by what they call'
)
eq(drawn({ kind = 'fn', id = id('src/sum.ts', 'lonely') }, 'all'), { ' no test reaches it' }, 'and one of none')
st.diff = true
d = drawn({ kind = 'fn', id = id('src/sum.ts', 'sum') }, 'changed')
eq(d, {
  ' 2 tests changed   2 tests call it, 3 more through other functions',
  '',
  ' sum.test.ts  src',
  '  sum',
  '~ ▸ adds two  -1  1 check, it had 2',
  '~ ▸ adds one by a helper  +1  -1  skipped, it does not run',
}, 'with the diff on, those that changed, a line each, and why to look')
local function test_of(row, display, title)
  local out = {}
  view.draw(out, row, m, display, { width = 100 })
  for _, l in ipairs(out) do
    if l.meta.head and l:text():find(title, 1, true) then
      return l.meta
    end
  end
end
local two = test_of({ kind = 'fn', id = id('src/sum.ts', 'sum') }, 'changed', 'adds two')
eq({ two.open, two.change, two.go.line }, { false, true, 13 }, 'closed, where ]c stops and J goes')
view.kept().open[two.test] = true
d = drawn({ kind = 'fn', id = id('src/sum.ts', 'sum') }, 'changed')
eq({ has(d, '~ ▾ adds two'), has(d, 'expect(sum(2, 2)).toBe(4);') }, { true, false }, 'one opened, its diff under it, the line taken out counted')
st.removed = true
d = drawn({ kind = 'fn', id = id('src/sum.ts', 'sum') }, 'changed')
eq(
  { has(d, '~ ▾ adds two'), has(d, 'expect(sum(2, 2)).toBe(4);'), has(d, "skip('adds one") },
  { true, true, false },
  'with the removed lines too, that line; the other test still a line'
)
st.removed = nil
view.kept().open, view.kept().all = { [two.test] = false }, true
d = drawn({ kind = 'fn', id = id('src/sum.ts', 'sum') }, 'changed')
eq({ has(d, '~ ▸ adds two'), has(d, "skip('adds one") }, { true, true }, 'all open but one closed by hand')
st.diff = nil
view.kept().open = {}
d = drawn({ kind = 'file', path = T }, 'all')
eq({ has(d, '▾ adds two'), has(d, 'calls  sum()'), has(d, 'expect(sum(1, 2)).toBe(3);') }, { true, true, true }, 'the diff off, its code, and what it calls')
view.kept().all = false
eq(has(drawn({ kind = 'file', path = T }, 'all'), 'expect('), false, 'closed, only the titles')
st.diff = true
d = drawn({ kind = 'file', path = 'convex/decks/queries.ts' }, 'changed')
eq({ d[1], d[2] }, { ' changed, and no test reaches', '  other' }, 'of a file, first the code changed that no test reaches')
d = drawn({ kind = 'file', path = T }, 'changed')
eq(d[1], ' 2 tests gone, 3 changed, 2 new   8 tests in the file now', 'of a test file, what became of its tests')

---------------------------------------------------------------- what tests say, read first

local views = require 'seam.views'
local reading = require 'seam.reading'
local sv = views.new()
local file, code = { kind = 'file', path = T }, { kind = 'file', path = 'src/sum.ts' }
local function tab(row)
  return views.shown(row, sv).name
end
eq({ tab(file), tab(code) }, { 'Tests', 'Code' }, 'a test file opens on what its tests say, a file of code on its code')
views.step(file, sv, 1)
eq({ tab(file) ~= 'Tests', tab(code) }, { true, 'Code' }, 'another tab chosen on it is for tests alone')
sv = views.new()
sv.at = 'Outline'
eq({ tab(file), tab(code) }, { 'Tests', 'Outline' }, 'and one chosen on code for code alone')

local o = { order = 'read', open = {} }
local rows
vim.wait(5000, function()
  rows = reading.rows(m, o)
  return rows ~= nil
end, 10)
local part, over
for _, r in ipairs(rows) do
  part = r.group or part
  if part == 'tests' and r.kind == 'dir' then
    over = over or r
  end
end
eq(tab(over), 'Tests', 'a folder of the tests of the changes to read too')
d = drawn(over, 'changed')
eq(
  { has(d, 'tests gone'), has(d, 'sum.test.ts  src'), has(d, '~ ▸ adds two'), has(d, 'expect(') },
  { true, true, true, false },
  'every test changed under it, by what it says'
)

-- a title is whole, however narrow it is read
local long = 'keeps the card that the reader opened last where it was when the window is made narrow'
local narrow = {}
view.titles(narrow, { to = { suite = 'sum', title = long } }, 30)
local text = vim.tbl_map(function(r)
  return vim.trim(r:text())
end, narrow)
eq({ text[1], #text > 4, table.concat(text, ' ', 2) }, { 'sum', true, long .. ' ' }, 'its rows, one under the other')
local buf = vim.api.nvim_create_buf(false, true)
require('seam.draw.outline').rows(buf, m, { order = 'read', open = {}, shows = { f = true, t = true, v = true } }, {
  { key = 'a', kind = 'test', path = T, name = long, line = 13, depth = 2, sign = '~', add = 1, del = 1, change = {} },
})
local got = { (vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1]:match '^~%s+(.-)%s+%+1%s+%-1') }
for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, -1, 0, -1, { details = true, type = 'virt_lines' })) do
  for _, l in ipairs(mark[4].virt_lines) do
    got[#got + 1] = l[2][1]
  end
end
eq({ #got > 1, table.concat(got, ' ') }, { true, long }, 'and in the list, the rest of it under its row')

vim.fn.delete(repo, 'rf')
vim.fn.delete(vim.env.XDG_STATE_HOME, 'rf')
io.stdout:write(('tested: %d checks, %d failures\n'):format(checks, #failures))
vim.cmd(#failures == 0 and 'qa!' or 'cquit 1')
