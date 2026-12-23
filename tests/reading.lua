-- The reading list, on a small repo written here with git: which part of
-- the list each changed file is in, the order in a part, a comment a tool
-- reads kept as code, the rows, and ticks: kept on disk, gone once the file
-- changes again.
--   nvim -l tests/reading.lua
-- Exits 0 when nothing failed.
local root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h')
vim.opt.runtimepath:prepend(root)
-- the ticks in a folder of this run's own
vim.env.XDG_STATE_HOME = vim.fn.tempname()
local changes = require 'seam.changes'
local code = require 'seam.code'
local index = require 'seam.index'
local st = require 'seam.state'

local failures, checks = {}, 0
local function eq(got, want, what)
  checks = checks + 1
  if not vim.deep_equal(got, want) then
    failures[#failures + 1] = what .. ': want ' .. vim.inspect(want):gsub('%s+', ' ') .. '  (got ' .. vim.inspect(got):gsub('%s+', ' ') .. ')'
    io.stdout:write('FAIL ' .. failures[#failures] .. '\n')
  end
end

local repo = vim.fn.tempname()
local function write(path, ...)
  vim.fn.mkdir(vim.fs.dirname(repo .. '/' .. path), 'p')
  vim.fn.writefile({ ... }, repo .. '/' .. path)
end
local function git(...)
  local r = vim.system({ 'git', '-C', repo, '-c', 'user.name=t', '-c', 'user.email=t@t', ... }, { text = true }):wait()
  assert(r.code == 0, r.stderr)
end
vim.fn.mkdir(repo, 'p')
git('init', '-q')
write('src/used.ts', 'export function used(): number {', '  return 1;', '}')
write('src/big.ts', 'export function big(): number {', '  return 1;', '}')
write('src/said.ts', '/** What it was. */', 'export const said = 1; // one', '', 'export const more = 2;')
write('src/lint.ts', '// eslint-disable-next-line no-var', 'export var lint = 1;')
write('src/view.tsx', 'export const V = () => (', '  <p>', '    {/* before */}', '    hi', '  </p>', ');')
write('src/text.ts', 'export const url = "http://a";')
write('src/a.test.ts', 'export const t = 1;')
write('src/routes.gen.ts', 'export const r = 1;')
write('src/left.ts', 'export const left = 1;')
write('src/same.ts', 'export const same = 1;')
write('notes.md', 'one', 'two')
write('pnpm-lock.yaml', 'a: 1')
git('add', '.')
git('commit', '-q', '-m', 'a')

-- one line in the file four functions call; three in the one nobody does
write('src/used.ts', 'export function used(): number {', '  return 2;', '}')
write('src/big.ts', 'export function big(): number {', '  const a = 1;', '  const b = 2;', '  return a + b;', '}')
write('src/said.ts', '/**', ' * What it is.', ' */', 'export const said = 1;', 'export const more = 2; /* two */')
write('src/lint.ts', '// eslint-disable-next-line prefer-const', 'export var lint = 1;')
write('src/view.tsx', 'export const V = () => (', '  <p>', '    {/* after */}', '    hi', '  </p>', ');')
write('src/text.ts', 'export const url = "http://b";')
write('src/a.test.ts', 'export const t = 2;')
write('src/routes.gen.ts', 'export const r = 2;')
vim.fn.delete(repo .. '/src/left.ts')
write('src/new.ts', '// only this')
write('notes.md', 'one', 'three', 'four')
write('pnpm-lock.yaml', 'a: 2')
write('style.css', 'a {}')

local function node(id, calls_)
  local path, line, name = id:match '^(.*):(%d+):(.*)$'
  return { id = id, name = name, kind = 'function', path = path, line = tonumber(line), end_line = tonumber(line) + 2, calls = calls_ or {} }
end
local USED = 'src/used.ts:1:used'
local nodes = { node(USED), node 'src/big.ts:1:big' }
for i = 1, 4 do
  nodes[#nodes + 1] = node('src/callers.ts:' .. i * 10 .. ':c' .. i, { { USED, i * 10 + 1, 3 } })
end
local m = { graph = index.graph(nodes), exports = {}, users = {}, user_ids = {}, ispkg = {}, pkgsorted = {}, pkgcache = {} }

local reading = require 'seam.reading'
local function ask()
  local landed = false
  code.root = repo
  code.reset()
  changes.ask(repo, function()
    landed = true
  end)
  assert(vim.wait(10000, function()
    return landed
  end, 10))
  local C = assert(changes.get())
  assert(not C.err, C.err)
  local list = reading.list(m, C)
  if not list then
    vim.wait(10000, function()
      list = reading.list(m, C)
      return list ~= nil
    end, 10)
  end
  return assert(list), C
end
st.root = repo
local list, C = ask()

local got = {}
for _, e in ipairs(list) do
  got[#got + 1] = e.group .. ' ' .. e.path
end
eq(got, {
  'code src/used.ts',
  'code src/big.ts',
  'code src/lint.ts',
  'code src/text.ts',
  'code src/left.ts',
  'code src/new.ts',
  'tests src/a.test.ts',
  'other notes.md',
  'other style.css',
  'generated pnpm-lock.yaml',
  'generated src/routes.gen.ts',
  'comments src/said.ts',
  'comments src/view.tsx',
}, 'every file git names, each part in its order: the most changed times used first')
eq({ list[1].used, list[1].lines, list[2].lines }, { 4, 2, 4 }, 'what the order is made of: who calls in, and the lines of code changed')
eq(
  { C.others['notes.md'].add, C.others['notes.md'].del, C.others['style.css'].state },
  { 2, 1, 'new' },
  "a file that is not TypeScript: git's own count, and one git does not track"
)
eq({ list[13].add, list[13].del }, { 1, 1 }, 'a comment changed still counts its lines on its row')

local o = { order = 'read', open = {}, flat = true }
local rows = reading.rows(m, o)
eq(
  { #rows, rows[1].kind, rows[1].name, rows[1].sign, rows[1].can_open },
  { 13, 'file', 'used.ts', '~', true },
  'a row a file, one with changed functions to open to'
)
eq(
  { rows[1].group, rows[7].group, rows[8].group, rows[8].in_group, rows[9].group },
  { nil, 'tests', 'other', 2, nil },
  'the first row of each part but code has its title, and how many are in it'
)
eq(
  { rows[5].kind, rows[5].sign, rows[8].kind, rows[12].can_open },
  { 'gone', '_', 'other', false },
  'a file gone, one not TypeScript, and one of comments with nothing to open'
)
o.open['f:src/used.ts'] = true
rows = reading.rows(m, o)
eq({ rows[2].kind, rows[2].id, rows[2].depth }, { 'fn', USED, 1 }, 'opened, the functions that changed in it')
eq(reading.path_of(rows[2]), 'src/used.ts', 'and one of them stands for its file')
eq(reading.path_of { kind = 'file', key = 'f:src/same.ts' }, nil, 'a file that did not change stands for none')

-- by folder: each part its own
local function tree_of(open)
  local f = { order = 'read', open = open or {} }
  return vim.tbl_map(function(x)
    return (x.group and '[' .. x.group .. ' ' .. x.in_group .. '] ' or '')
      .. string.rep('  ', x.depth)
      .. (x.kind == 'dir' and x.path .. '/' or x.name or x.id:match '%w+$')
  end, reading.rows(m, f)),
    reading.rows(m, f),
    f
end
local by_folder, frows, fo = tree_of()
eq(by_folder, {
  'src/',
  '  big.ts',
  '  left.ts',
  '  lint.ts',
  '  new.ts',
  '  text.ts',
  '  used.ts',
  '[tests 1] src/',
  '  a.test.ts',
  '[other 2] notes.md',
  'style.css',
  '[generated 2] src/',
  '  routes.gen.ts',
  'pnpm-lock.yaml',
  '[comments 2] src/',
  '  said.ts',
  '  view.tsx',
}, 'the files of each part in their folders, as the tree has them')
eq(#frows[1].files, 6, 'a folder stands for the files of its part alone')
eq({ frows[1].sign, frows[8].files }, { '~', { 'src/a.test.ts' } }, 'and says that they changed')
eq({ frows[1].add, frows[1].del }, {
  vim.iter(frows):slice(2, 7):fold(0, function(n, x)
    return n + x.add
  end),
  vim.iter(frows):slice(2, 7):fold(0, function(n, x)
    return n + x.del
  end),
}, 'and how many lines')
eq({ #tree_of { ['d:src'] = false }, #tree_of { ['d:tests:src'] = false } }, { #by_folder - 6, #by_folder - 1 }, 'closed in one part, open in the others')
eq(tree_of({ ['f:src/used.ts'] = true })[8], '    used', 'a file opened in its folder')
fo.open['d:src'] = false
eq({ reading.reveal(fo, 'src/big.ts'), fo.open['d:src'], fo.cursor }, { true, nil, 'f:src/big.ts' }, 'a file gone to, its folder open')
eq(reading.reveal(fo, 'src/same.ts'), false, 'one that did not change is not there to go to')

-- f t v e: what a file opens to, and the files with nothing of it in one closed row a part
local function all_of(shows, open, folders)
  local f = { order = 'read', flat = not folders, open = open or {}, shows = shows }
  local rs = reading.rows(m, f)
  return vim.tbl_map(function(x)
    return (x.group and '[' .. x.group .. ' ' .. x.in_group .. '] ' or '')
      .. string.rep('  ', x.depth)
      .. (x.rest or x.kind == 'dir' and x.path .. '/' or x.name or x.id:match '%w+$')
  end, rs),
    rs,
    f
end
eq(
  #all_of({ f = true, t = true, v = true }, { ['f:src/used.ts'] = true }),
  14,
  'every kind: every file, the function changed in the one open, and no row of others'
)
eq(all_of({ f = true }, { ['f:src/used.ts'] = true }), {
  'used.ts',
  '  used',
  'big.ts',
  '4 more files, no functions changed',
  '[tests 1] 1 file, no functions changed',
  '[other 2] 2 files',
  '[generated 2] 2 files, no functions changed',
  '[comments 2] view.tsx',
  '1 more file, no functions changed',
}, 'functions alone: the files with one that changed, the others of each part in a row that says why')
eq(all_of({})[1], '6 files', 'no kind on: nothing to say why')
local TESTS = 'd:rest-tests:'
local opened, ors, of = all_of({ f = true }, { [TESTS] = true }, true)
local at = vim.iter(ipairs(ors)):find(function(_, x)
  return x.key == TESTS
end)
eq(
  { opened[at], opened[at + 1], opened[at + 2], ors[at + 2].whole, ors[at + 2].can_open },
  { '[tests 1] 1 file, no functions changed', '  src/', '    a.test.ts', true, true },
  'opened: its files in their folders, each with every kind'
)
eq(ors[at].files, { 'src/a.test.ts' }, 'closed or not, it stands for them')
eq(vim.tbl_contains(all_of { v = true }, '[tests 1] a.test.ts'), true, 'a test file with a constant that changed is no other')
eq(
  { reading.reveal(of, 'src/lint.ts'), of.open['d:rest-code:'], of.cursor, of.shows },
  { true, true, 'f:src/lint.ts', { f = true } },
  'gone to by name, one left out: its row opened, the kinds as they were'
)
eq(
  { vim.tbl_contains(reading.keys(m, of, true), TESTS), vim.tbl_contains(reading.keys(m, of, false), TESTS) },
  { false, true },
  'zR leaves the row closed, zM closes it'
)

-- ticks
eq({ reading.is_read 'src/used.ts', reading.progress() }, { false, 0, 13 }, 'nothing read at first')
reading.tick('src/used.ts', true)
reading.tick('notes.md', true)
reading.tick('src/left.ts', true)
eq({ reading.is_read 'src/used.ts', reading.progress() }, { true, 3, 13 }, 'ticked, code, notes and a file gone alike')
eq({ reading.all_read { files = { 'src/used.ts', 'src/left.ts' } }, reading.all_read(frows[1]) }, { true, false }, 'a folder is read when each of its files is')
ask()
eq({ reading.progress() }, { 3, 13 }, 'asked again with nothing written since, the ticks stand')
write('src/used.ts', 'export function used(): number {', '  return 3;', '}')
ask()
eq({ reading.is_read 'src/used.ts', reading.is_read 'notes.md' }, { false, true }, 'the file changed after it was read: to read again, the others as they were')
write('src/used.ts', 'export function used(): number {', '  return 2;', '}')
ask()
eq(reading.is_read 'src/used.ts', true, 'and put back as it was read, it is read')
do
  local by, starts = require('seam.codediff').marks 'src/used.ts'
  eq({ by, starts }, { { [2] = 'change' }, { 2 } }, "a file ticked, the code's own changed lines are still its lines")
end
reading.tick('src/used.ts', false)
eq({ reading.is_read 'src/used.ts', reading.progress() }, { false, 2, 13 }, 'a tick taken away')

-- what another Neovim sees, and does meanwhile
local function other(lua)
  local r = vim
    .system({
      vim.v.progpath,
      '--headless',
      '--clean',
      '--cmd',
      'set rtp^=' .. root,
      '-c',
      ([[lua local st, c = require 'seam.state', require 'seam.changes'; st.root = %q; local ok; c.ask(st.root, function() ok = true end); vim.wait(9000, function() return ok end, 10); local r = require 'seam.reading'; %s]]):format(
        repo,
        lua
      ),
      '-c',
      'qa!',
    }, { text = true, env = { XDG_STATE_HOME = vim.env.XDG_STATE_HOME } })
    :wait(15000)
  return vim.trim((r.stdout or '') .. (r.stderr or ''))
end
eq(other "io.stdout:write(tostring(r.is_read 'notes.md'), ' ', tostring(r.is_read 'src/used.ts'))", 'true false', 'read in one Neovim, read in the next')
other "r.tick('style.css', true)"
reading.tick('src/big.ts', true)
eq(
  other "io.stdout:write(tostring(r.is_read 'style.css'), ' ', tostring(r.is_read 'src/big.ts'))",
  'true true',
  'two at once: neither loses what the other ticked'
)

-- one after another, a long folder after its file's name: its nearest end, cut once
do
  write('src/routes/chats/parts/reader/createPdfPlace.ts', 'export const place = 1;')
  ask()
  local o = require('seam.outline').new()
  o.order, o.flat = 'read', true
  local buf = vim.api.nvim_create_buf(false, true)
  require('seam.draw.outline').rows(buf, m, o, reading.rows(m, o) or {})
  local line = vim.iter(vim.api.nvim_buf_get_lines(buf, 0, -1, false)):find(function(l)
    return l:find('createPdfPlace', 1, true)
  end)
  eq(line:match 'Place%.ts  (%S+)', '…chats/parts/reader', 'the folder it is in is read')
end

-- all of it committed: the list says where the changes are, and nothing over them
do
  git('add', '-A')
  git('commit', '-q', '-m', 'b')
  ask()
  local o = require('seam.outline').new()
  o.order = 'read'
  local buf = vim.api.nvim_create_buf(false, true)
  local odraw = require 'seam.draw.outline'
  odraw.rows(buf, m, o, reading.rows(m, o) or {})
  eq(
    vim.api.nvim_buf_get_lines(buf, 0, -1, false),
    { '  nothing changed from HEAD to the working tree', '', '  F f picks a branch or a commit to start from' },
    'nothing to read'
  )
  eq(odraw.titles(o):find 'read' or odraw.titles(o):find 'tests', nil, 'no titles over it')
end

vim.fn.delete(repo, 'rf')
vim.fn.delete(vim.env.XDG_STATE_HOME, 'rf')
io.stdout:write(('reading: %d checks, %d failures\n'):format(checks, #failures))
vim.cmd(#failures == 0 and 'qa!' or 'cquit 1')
