-- What seam does a part at a time, on a repository written here of FILES
-- files, all changed: the index made again from the files written since,
-- the same as one made of them all; a folder's diff drawn as far as the
-- pane shows, the rest as it is scrolled to, as ]c asks, or while idle.
--   nvim -l tests/long.lua
-- Exits 0 when nothing failed.
local api = vim.api
local here = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h')
vim.opt.runtimepath:prepend(here)
local tmp = vim.fn.tempname()
vim.env.XDG_CACHE_HOME = tmp .. '/cache'

local failures, checks = {}, 0
local function eq(got, want, what)
  checks = checks + 1
  if not vim.deep_equal(got, want) then
    failures[#failures + 1] = what
    io.stdout:write('FAIL ' .. what .. ': want ' .. vim.inspect(want):gsub('%s+', ' ') .. '  (got ' .. vim.inspect(got):gsub('%s+', ' ') .. ')\n')
  end
end
local function ok(x, what)
  eq(x and true or false, true, what)
end

local FILES = 130
local repo = tmp .. '/repo'
local function write(path, text)
  vim.fn.mkdir(vim.fs.dirname(repo .. '/' .. path), 'p')
  vim.fn.writefile(vim.split(text, '\n'), repo .. '/' .. path)
end
local function git(...)
  local r = vim.system({ 'git', '-C', repo, '-c', 'user.name=t', '-c', 'user.email=t@t', ... }):wait()
  assert(r.code == 0, r.stderr)
end
local function body(i, n)
  local out = {
    'import { add' .. (i % FILES + 1) .. " } from './f" .. (i % FILES + 1) .. "'",
    "import * as lib from 'left-pad'",
    '',
    'export type Kind' .. i .. ' = { n: number }',
  }
  out[#out + 1] = ('export function add%d(x: Kind%d) {'):format(i, i)
  for k = 1, 12 do
    out[#out + 1] = ('  const v%d = x.n + %d'):format(k, k * n)
  end
  out[#out + 1] = ('  lib.pad(v1); return add%d({ n: v1 })'):format(i % FILES + 1)
  out[#out + 1] = '}'
  return table.concat(out, '\n')
end
write('package.json', '{ "name": "long", "dependencies": { "left-pad": "1" } }')
write('.gitignore', 'node_modules\n.other')
-- another checkout of the repo kept inside it, as git leaves it out
write('.other/package.json', '{ "name": "long" }')
for i = 1, FILES do
  write(('src/f%d.ts'):format(i), body(i, 1))
end
git('init', '-q')
git('add', '.')
git('commit', '-qm', 'one')

---------------------------------------------------------------- the index

local index = require 'seam.index'
-- no TypeScript server here
index.types = function() end
vim.notify = function() end

local function extract(out, scans)
  local r = vim.system({ vim.v.progpath, '--headless', '--clean', '-l', here .. '/scripts/extract.lua', repo, out, scans }, { text = true }):wait()
  assert(r.code == 0, r.stderr)
  local d = vim.json.decode(table.concat(vim.fn.readfile(out), '\n'))
  local ms = d.ms
  d.ms = nil
  return d, ms
end
local kept = tmp .. '/scans'
local one, ms = extract(tmp .. '/a.json', kept)
eq(ms.read, FILES, 'the first index reads every file')
eq({ #one.nodes, #one.libs, one.packages }, { FILES, 1, { 'src' } }, 'each function, the library, the package')
eq(#one.libs[1].uses, FILES, "each use of the library's name")
local again, ms2 = extract(tmp .. '/b.json', kept)
eq({ ms2.read, vim.deep_equal(one, again) }, { 0, true }, 'nothing written: nothing read, the same index')

-- one changed, one new, one gone
write('src/f3.ts', '// moved down\n' .. body(3, 1))
write('src/new.ts', "import { add3 } from './f3'\nexport const g = () => add3({ n: 1 })")
vim.fn.delete(repo .. '/src/f9.ts')
local part, ms3 = extract(tmp .. '/c.json', kept)
local whole = extract(tmp .. '/d.json')
eq(ms3.read, 2, 'only the file changed and the new one are read')
ok(vim.deep_equal(part, whole), 'the index from what was kept is the one made of every file')
local ids = {}
for _, n in ipairs(part.nodes) do
  ids[n.id] = true
end
eq({ ids['src/f3.ts:6:add3'], ids['src/f9.ts:5:add9'], ids['src/new.ts:2:g'] }, { true, nil, true }, 'moved, gone and new are where they are now')
eq(vim.fn.readfile(tmp .. '/c.json', '', 1)[1]:match '^{"version":(%d+)', tostring(index.VERSION), 'the version is the first thing in the file')

---------------------------------------------------------------- a folder's diff

for i = 1, FILES do
  write(('src/f%d.ts'):format(i), body(i, 2))
end
local st = require 'seam.state'
local pane = require 'seam.pane'
local tail = require 'seam.tail'
local changes = require 'seam.changes'
local draw = require 'seam.draw'
pane.DELAY = 0
-- nothing drawn unless asked for, until the end
tail.IDLE = 1e9
require('seam').start(repo)
vim.wait(20000, function()
  return changes.get() ~= nil
end, 5)
eq(#changes.get().list, FILES + 1, 'git says every file changed')
-- the row of the folder
api.nvim_win_set_cursor(st.owin.tree, { 1, 0 })
eq(st.orows[1].key, 'd:src', 'the tree begins with the folder')
pane.toggle_diff()

local buf, win = st.obuf.pane, st.owin.pane
local function lines()
  return api.nvim_buf_line_count(buf)
end
local function last()
  return api.nvim_buf_get_lines(buf, -2, -1, false)[1]
end
local h = api.nvim_win_get_height(win)
local first = lines()
ok(first >= 3 * h and first < 5 * h, 'a few screens are drawn, not every file')
local left = tonumber(last():match '⋯ (%d+) more files')
ok(left and left > 30, 'the last row says how many files are left')

-- scrolled near the end
api.nvim_win_call(win, function()
  vim.cmd 'normal! G'
end)
require('seam.screen').paint()
ok(lines() >= first + h, 'scrolled near the end, more is drawn')
ok(tonumber(last():match '⋯ (%d+) more files') < left, 'and fewer are left')

-- drawn again where it was
local view = api.nvim_win_call(win, vim.fn.winsaveview)
pane.redraw()
eq(api.nvim_win_call(win, vim.fn.winsaveview).topline, view.topline, 'drawn again, it is scrolled where it was')

-- ]c through every change of every file, and round to the first
api.nvim_set_current_win(win)
api.nvim_win_set_cursor(win, { 1, 0 })
local seen, n = {}, 0
repeat
  pane.next_place(1, 'change')
  local l = api.nvim_win_get_cursor(win)[1]
  local again_ = seen[l]
  seen[l] = true
  n = n + 1
until again_ or n > 5000
ok(not tail.left(buf), ']c goes on into what was not drawn, until there is no more')
local files = {}
for i = 1, lines() do
  local at = draw.meta(buf, i).at
  if at then
    files[at.path] = true
  end
end
eq(vim.tbl_count(files), FILES + 1, 'and every changed file is there')
eq(#pane.stops 'change', n - 1, 'no change was passed over')
eq(last():match 'more file', nil, 'with no row counting the rest')
local all = api.nvim_buf_get_lines(buf, 0, -1, false)

-- by itself, while no key is pressed
api.nvim_set_current_win(st.owin.tree)
pane.show(pane.subject())
eq(lines(), first, 'shown again from the top, a few screens')
tail.stop()
tail.IDLE, tail.ROWS = 0, 1e9
pane.show(pane.subject())
vim.wait(5000, function()
  return not tail.left(buf)
end, 5)
eq(api.nvim_buf_get_lines(buf, 0, -1, false), all, 'idle, the rest is drawn, the same rows')

-- another row meanwhile
pane.show(pane.subject())
ok(tail.left(buf), 'begun again')
pane.show(st.orows[2])
local now = lines()
vim.wait(100)
eq({ tail.left(buf), lines() }, { false, now }, 'the pane on something else, nothing is added to it')

vim.fn.delete(tmp, 'rf')
io.stdout:write(('long: %d checks, %d failures\n'):format(checks, #failures))
vim.cmd(#failures == 0 and 'qa!' or 'cquit 1')
