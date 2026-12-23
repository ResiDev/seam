-- How much is done for a key on a range of many files: counted, not timed, as a busy machine makes
-- times lie. On a repo made here with git, a file of thousands of changed lines among some tens of
-- small ones, seam opened on it and driven by its keys: what is worked out once stays so, and what is
-- out of view is not worked out at all.
--   nvim --headless --clean -l tests/work.lua
-- Exits 0 when nothing failed.
local root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h')
vim.opt.runtimepath:prepend(root)
for _, d in ipairs { 'CACHE', 'STATE' } do
  vim.env['XDG_' .. d .. '_HOME'] = vim.fn.tempname()
end
vim.g.seam_reindex = false
local api = vim.api

local failures, checks = {}, 0
local function ok(got, what, n)
  checks = checks + 1
  if not got then
    failures[#failures + 1] = what
    io.stdout:write(('FAIL %s  (%s)\n'):format(what, vim.inspect(n):gsub('%s+', ' ')))
  end
end

---------------------------------------------------------------- the repo

local repo = vim.fn.tempname()
local function write(path, lines)
  vim.fn.mkdir(vim.fs.dirname(repo .. '/' .. path), 'p')
  vim.fn.writefile(lines, repo .. '/' .. path)
end
local function git(...)
  local r = vim.system({ 'git', '-C', repo, '-c', 'user.name=t', '-c', 'user.email=t@t', ... }, { text = true }):wait()
  assert(r.code == 0, r.stderr)
end
-- `n` functions of ten lines, two of each changed when `to`; one name in three is a constant's
local function code_of(n, to)
  local out = {}
  for i = 1, n do
    vim.list_extend(out, {
      ('/** What %d does. */'):format(i),
      i % 3 == 0 and ('export const value%d = {'):format(i) or ('export function name%d(from: number): number {'):format(i),
      i % 3 == 0 and '  one: 1,' or '  const one = from + 1;',
      i % 3 == 0 and ('  two: %d,'):format(to and i + 1 or i) or ('  const two = one * %d;'):format(to and i + 1 or i),
      i % 3 == 0 and '  three: 3,' or '  const three = two - one;',
      i % 3 == 0 and ('  four: "%s",'):format(to and 'after' or 'before') or ('  const four = three %s two;'):format(to and '+' or '-'),
      i % 3 == 0 and '  five: 5,' or '  return four;',
      i % 3 == 0 and '};' or '}',
      '',
    })
  end
  return out
end
local BIG, FAR, SMALL = 'src/big.ts', 'src/far.ts', 60
for _, to in ipairs { false, true } do
  write(BIG, code_of(300, to))
  -- one changed at both ends alone
  local far = code_of(300, false)
  far[4], far[#far - 5] = to and '  const one = from + 2;' or far[4], to and '  two: 0,' or far[#far - 5]
  write(FAR, far)
  for i = 1, SMALL do
    write(('src/part%d/small%d.ts'):format(i % 6, i), code_of(4, to))
  end
  write('src/a.test.ts', { "import { name1 } from './big';", "it('counts', () => {", ('  expect(name1(1)).toBe(%d);'):format(to and 2 or 1), '});' })
  if not to then
    git('init', '-q')
    git('add', '.')
    git('commit', '-q', '-m', 'a')
  end
end

---------------------------------------------------------------- what is counted

local code, changes, diff, outline, reading, st =
  require 'seam.code', require 'seam.changes', require 'seam.diff', require 'seam.outline', require 'seam.reading', require 'seam.state'
local n = {}
local function count(name, m, k, much)
  local f = m[k]
  m[k] = function(...)
    n[name] = (n[name] or 0) + (much and much(...) or 1)
    return f(...)
  end
end
count('diffs', diff, 'layout')
count('marks', api, 'nvim_buf_set_extmark')
count('rows', reading, 'rows')
count('compared', changes, 'compare')
count('lines', require 'seam.draw', 'row')
require('seam.pane').DELAY = 0
-- nothing ahead: what a key costs with nothing ready
local warm, tail = require 'seam.warm', require 'seam.tail'
local idle = warm.IDLE
warm.IDLE, tail.IDLE = 1e9, 1e9

local function wait(what, f)
  assert(vim.wait(20000, f, 5), 'never: ' .. what)
end
-- what the key did, by what is counted
local function press(keys)
  n = {}
  api.nvim_feedkeys(vim.keycode(keys), 'mx', false)
  api.nvim_exec_autocmds('CursorMoved', { buffer = api.nvim_get_current_buf() })
  vim.cmd 'redraw'
  return setmetatable(n, {
    __index = function()
      return 0
    end,
  })
end
local function on(path)
  local i = assert(outline.find(st.orows, 'f:' .. path), 'no row for ' .. path)
  api.nvim_win_set_cursor(st.owin.tree, { i, 0 })
  return press '<Ignore>'
end
local function pane_lines()
  return api.nvim_buf_line_count(st.obuf.pane)
end

---------------------------------------------------------------- the list

require('seam').start(repo)
wait('the changes', function()
  return st.owin ~= nil and changes.get() ~= nil
end)
local got = press 'gc'
ok(got.compared == 0, 'gc on more files than are there soon: the key itself looks at none of them', got)
local worst, C = 0, assert(changes.get())
local more = reading.rows
reading.rows = function(...)
  local was = n.compared or 0
  local rows = more(...)
  worst = math.max(worst, (n.compared or 0) - was)
  return rows
end
wait('the list', function()
  return C.reading and C.reading.whole and #st.orows > SMALL
end)
reading.rows = more
ok(worst == 0, 'the list once whole has nothing left to compare, a file at a time done before', worst)

---------------------------------------------------------------- the big file

got = on(BIG)
ok(pane_lines() > 1500, 'the big file is in the pane', pane_lines())
-- some three screens of rows have marks, with those of the tree, the heads and the code's colours
ok(got.marks > 0 and got.marks < 3500, "a big file's rows are coloured where they are seen, not all of them", got)
ok(got.diffs == 1, 'and laid out once', got)

on 'src/part1/small1.ts'
got = on(BIG)
ok(got.diffs == 0, 'come back to, its diff is known', got)
ok(got.lines < 300, 'and its rows are', got)

press 'o'
press 'o'
got = press 'o'
ok(got.diffs == 0 and got.lines < 300, 'o and back: nothing of it made again', got)
press 'o'

got = press 'v'
ok(got.rows == 1, 'a kind left out: the list is made once for the key', got)
ok(got.diffs > 0, 'the declarations of the kinds that are on are diffed', got)
press 'v'
got = press 'v'
ok(got.diffs == 0, 'and once', got)
press 'v'

---------------------------------------------------------------- code in view alone

on(FAR)
local read = vim.tbl_count(code.file(FAR).caps)
ok(read > 5 and read < 60, "the code's colours are read for the lines in view, not for those folded between them", read)

---------------------------------------------------------------- a file written since: nothing kept is shown

local text = code_of(300, true)
text[2] = 'export function name1(since: number): number {'
write(BIG, text)
code.reset()
got = false
changes.ask(repo, function()
  got = true
end)
wait('git again', function()
  return got
end)
wait('the list again', function()
  return reading.rows(require('seam.index').model(), st.outline) ~= nil
end)
require('seam.screen_tree').redraw(true)
on(BIG)
ok(
  table.concat(api.nvim_buf_get_lines(st.obuf.pane, 0, 10, false), '\n'):find 'since: number' ~= nil,
  'a file written since is shown as it is now',
  api.nvim_buf_get_lines(st.obuf.pane, 0, 4, false)
)

---------------------------------------------------------------- ahead

warm.IDLE = 0
warm.changes(changes.get())
wait('what is made ahead', function()
  return warm.left() == 0
end)
got = on 'src/part2/small2.ts'
ok(got.diffs == 0, 'while you were idle the diffs of the first files were made', got)
warm.IDLE = idle

vim.fn.delete(repo, 'rf')
io.stdout:write(('work: %d checks, %d failures\n'):format(checks, #failures))
vim.cmd(#failures == 0 and 'qa!' or 'cquit 1')
