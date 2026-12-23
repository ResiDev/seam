-- A range that ends at a commit, whatever is checked out: a review of a branch commit by commit
-- (tests/lib/repo.lua, 'commits'), read on the screen, its lines, notes and threads those of each
-- commit while the files on disk are the last one's; and the range picked by hand.
--   nvim --headless --clean -l tests/range.lua
-- Exits 0 when nothing failed.
local here = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h')
local child = dofile(here .. '/lib/child.lua')
local repo = dofile(here .. '/lib/repo.lua')

local failed, checks = 0, 0
local c

local function expect(ok, what, got)
  checks = checks + 1
  if not ok then
    failed = failed + 1
    io.stdout:write(('FAIL %s%s\n'):format(what, got and ('\n' .. tostring(got)) or ''))
  end
end

local function press(...)
  for _, key in ipairs { ... } do
    expect(c:type(key), key .. ' waits for another key')
    c:settle()
    local look = c:look()
    expect(#look.wrong == 0, key .. ' went wrong', table.concat(look.wrong, '\n'))
  end
  return (table.concat(c:screen(), '\n'):gsub('  +', ' '))
end

local function has(screen, text, what)
  expect(screen:find(text, 1, true) ~= nil, what .. ': no ' .. text, screen)
end
local function hasnt(screen, text, what)
  expect(screen:find(text, 1, true) == nil, what .. ': has ' .. text, screen)
end
local function on(text)
  c:to(text)
  c:settle()
end
local function row()
  return c:lua "local b = require('seam.state').review return (b.rows[vim.fn.line '.'] or {}).key"
end

local dir = vim.fn.tempname()
repo.make(dir, 'commits')
c = child.new { cwd = dir, cols = 170, rows = 60 }
c:open(dir)
c:lua "vim.cmd 'Seam review .reviews/commits.json'"
c:settle()

-- a section is of its commit
on 'You can ask'
local s = press()
has(s, 'export function has(id: string)', 'the first commit')
hasnt(s, '{ ...card }', 'the first commit')
on 'A copy is kept'
s = press()
has(s, '13 cards.set(card.id, { ...card });', 'the second, by its own numbers')
hasnt(s, 'structuredClone', 'the second')
hasnt(s, 'holds', 'the second')
has(s, 'export const brief', 'a file the last commit deleted, there in the second')
hasnt(s, 'brief.ts not found', 'and it is known')
on 'All of it is copied'
s = press()
has(s, '16 cards.set(card.id, structuredClone(card));', 'the last')
has(s, 'brief.ts deleted', 'the last')

-- its threads are on its lines, not said again in the others
has(press '3', 'Is a shallow copy enough?', 'the threads')
expect(
  c:lua [[local d, st = require 'seam.review.doc', require 'seam.state'
    local doc = st.review.doc
    return table.concat(vim.tbl_map(function(sec) return #d.section_threads(doc, sec) end, doc.sections), ' ')]] == '1 1 0',
  'a thread is counted in its own section alone'
)
expect(c:lua [[local d, st = require 'seam.review.doc', require 'seam.state'
    local out = {}
    for _, t in ipairs(st.review.doc.threads) do
      out[#out + 1] = ('%s %s %s'):format(d.thread_range(t), tostring(d.adrift(t)), tostring((d.thread_range(t, t.file))))
    end
    return table.concat(out, ', ')]] == '13 false nil, 17 false 20', 'where a thread is in its commit, and on disk')
press '2'

-- a step is the declaration as the commit had it, its note on its line
on 'It is copied'
s = press()
has(s, 'a shallow one', 'a note on a line that is not on disk')
has(s, '{ ...card }', 'the step')
hasnt(s, 'no longer in the file', 'the step')

-- code goes to the file on disk, on the same line, the changes shown the section's
on 'It is copied'
s = press 'J'
has(s, 'structuredClone(card)', 'the code screen has the file as it is')
expect(c:lua "local r = require('seam.state').range return r.to ~= nil and r.from ~= r.to", 'and shows the changes of the section')
press 'K'
on 'You can ask'
s = press 'J'
expect(c:lua "return require('seam.state').screen" == 'code', 'a file of a commit opens')
press 'K'
-- a file gone since has nothing to open, though its commit has it
on 'A copy is kept'
press 'l'
c:lua "vim.fn.search 'export const brief'"
s = press 'J'
expect(c:lua "return require('seam.state').screen" == 'review', 'a file gone since does not open')
has(s, 'brief.ts is not on disk', 'and says why')
press 'K'

-- a thread started on a commit's line is on that line of that commit
c:lua "require('seam.state').review.goal_folds = nil"
on 'A copy is kept'
press 'l'
c:lua "vim.fn.search '{ [.][.][.]card }'"
expect(c:lua [[local st, inline = require 'seam.state', require 'seam.review.inline'
    local _, a = inline.target_at(st.rwin.pane, st.rbuf.pane)
    return a.lines[1] .. ' ' .. a.from .. ' ' .. a.section]] == '13 cards.set(card.id, { ...card }); two', 'the line a thread is started on')
press 'K'

-- L and H stay at the level they are pressed at
on 'You can ask'
expect(row() == 'grp:one-a', 'on a group', row())
press 'L'
expect(row() == 'grp:two-a', 'L on a group: the next group, in the next section', row())
press 'L'
expect(row() == 'grp:two-b', 'then the next in it', row())
press('L', 'L')
expect(row() == 'grp:one-a', 'round the end', row())
press 'H'
expect(row() == 'grp:three-a', 'H: the one before, round', row())
on '1. Ask for a card'
press 'L'
expect(row() == 'sec:two', 'L on a section: the next section', row())
press 'H'
expect(row() == 'sec:one', 'and H back', row())
on 'It is copied'
press 'L'
expect(row() == 'chunk:three-a:1:src/store.ts', 'L on a member: the next member, over the titles', row())
press 'H'
expect(row() == 'chunk:two-b:1:src/store.ts', 'and H back', row())

-- the tree with such a range: the files of the commit alone
c:lua "require('seam.screen').show()"
c:settle()
local two = repo.git(dir, 'rev-parse', 'HEAD~1')
c:lua(("require('seam.screen').set_range { from = '%s^', to = '%s' } require('seam.state').diff = true"):format(two, two))
c:settle()
s = press 'gc'
has(s, two:sub(1, 7) .. '^ → ' .. two:sub(1, 7), 'the head says both ends')
has(s, 'brief.ts', 'a file of the commit')
on 'store.ts'
s = press()
has(s, '13 cards.set(card.id, { ...card });', 'the diff is the commit’s')
hasnt(s, 'structuredClone', 'not what came after')
press('j', 'o', 'D', 'D', 'gc')

-- picked by hand: some commits selected, those alone
press('F', 'f')
s = press()
has(s, 'the selected commits alone', 'the picker')
if s:find('▸ left', 1, true) then
  on 'left'
  press 'l'
end
on 'Keep a copy'
press('V', '<CR>')
expect(
  c:lua "local r = require('seam.state').range return r.from .. ' ' .. r.to" == two .. '^ ' .. two,
  'a commit picked alone',
  c:lua "return vim.inspect(require('seam.state').range)"
)

-- each end picked alone, the other staying
local function range()
  return c:lua "local r = require('seam.state').range return r.from:sub(1, 7) .. (r.from:match '%^$' or '') .. ' ' .. (r.to or 'now'):sub(1, 7)"
end
local three = repo.git(dir, 'rev-parse', 'HEAD')
local one = repo.git(dir, 'rev-parse', 'HEAD~2')
local function to_commit(text)
  if not press():find(text, 1, true) then
    on 'left'
    press 'l'
  end
  on(text)
end
s = press 't'
has(s, 'up to', 'the list for the end')
to_commit 'Clone it instead'
press '<CR>'
expect(range() == two:sub(1, 7) .. '^ ' .. three:sub(1, 7), 't: the end moves, the start stays', range())
s = press 'f'
has(s, 'from', 'the list for the start')
to_commit 'Clone it instead'
press '<CR>'
expect(range() == two:sub(1, 7) .. ' ' .. three:sub(1, 7), 'f: the start moves, the end stays', range())
press('f', 't')
has(press(), 'up to', 't in the list: the other end')
to_commit 'Keep a copy'
s = press '<CR>'
expect(range() == two:sub(1, 7) .. '^ ' .. two:sub(1, 7), 'an end before the start: that commit alone', range())
press 't'
on 'the working tree, as it is now'
press '<CR>'
expect(range() == two:sub(1, 7) .. '^ now', 'the end back at the working tree', range())
press 'x'
expect(range() == 'HEAD now', 'x: both back', range())
expect(one ~= two, 'three commits')
press '<Esc>'

c:close()
vim.fn.delete(dir, 'rf')
io.stdout:write(('range: %d checks, %d failures\n'):format(checks, failed))
os.exit(failed == 0 and 0 or 1)
