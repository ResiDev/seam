-- What a person meets in a repository that is not tidy, on the screen they see it on: seam opened
-- on one of awkward files (tests/lib/repo.lua) in a Neovim with a screen (tests/lib/child.lua).
-- Each part starts from the tree, and nothing it does may leave an error.
--   nvim --headless --clean -l tests/awkward.lua
-- Exits 0 when nothing failed.
local here = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h')
local child = dofile(here .. '/lib/child.lua')
local repo = dofile(here .. '/lib/repo.lua')

local failed, checks = 0, 0
local c, dir, part

local function expect(ok, what, got)
  checks = checks + 1
  if not ok then
    failed = failed + 1
    io.stdout:write(('FAIL %s: %s%s\n'):format(part, what, got and ('\n' .. got) or ''))
  end
end

-- keys pressed one after another, seam left to finish after each; what is on the screen then
local function press(...)
  for _, key in ipairs { ... } do
    if not c:type(key) then
      expect(false, key .. ' waits for another key')
      c:type '<Esc>'
    end
    c:settle()
    local look = c:look()
    expect(#look.wrong == 0, key .. ' went wrong', table.concat(look.wrong, '\n'))
  end
  return table.concat(c:screen(), '\n')
end

-- `text` on one row of it, the gaps between its columns as one space
local function has(screen, text, what)
  expect(screen:gsub('  +', ' '):find(text, 1, true) ~= nil, what .. ': no ' .. text, screen)
end

local function on(text)
  c:to(text)
  c:settle()
end

-- what is known landed (types, git's answer, a review): the screen a person reads stays as it is
local function stays(what)
  local function seen()
    return table.concat(c:screen(), '\n')
      .. '\ncursor '
      .. c:lua "return vim.fn.line '.' .. (require('seam.state').screen == 'code' and ',' .. vim.fn.col '.' or '')"
  end
  local was = seen()
  c:lua "require('seam.screen').types_landed()"
  c:settle()
  local is = seen()
  expect(was == is, what .. ' moved', was .. '\n\nis now\n\n' .. is)
end

local function check(what, fn)
  part = what
  local ok, err = pcall(fn)
  expect(ok, 'stopped', tostring(err))
  -- the tree again, whatever was left open
  c:type '<Esc><Esc><Esc>'
  c:settle()
  c:lua "vim.cmd 'silent! fclose!' require('seam.screen').show()"
  c:settle()
  c:look()
end

dir = vim.fn.tempname()
repo.make(dir)
c = child.new { cwd = dir, cols = 150, rows = 40 }

check('opened with no TypeScript server, 150 columns wide', function()
  c:open(dir)
  press 'j'
end)

check('a count typed in one go, no review chosen', function()
  local function line()
    return c:lua 'return vim.fn.line "."'
  end
  press('gg', '3j')
  expect(line() == 4, '3j goes three down', 'on line ' .. line())
  press('gg', '12j')
  expect(line() == 13, '12j goes twelve', 'on line ' .. line())
  press 'gg'
  for _, key in ipairs { '1', '2', 'j' } do
    c:rpc('nvim_input', key)
    vim.wait(5)
  end
  expect(line() == 13, 'and one key after the other', 'on line ' .. line())
end)

check('a submodule ticked off in the changes', function()
  press 'gc'
  on 'sub  '
  has(press 'x', '1 of 21 read', 'it counts as read')
  on 'sub  '
  press('x', 'gc')
end)

check('a declaration on line 1, the line after it changed, with the diff on', function()
  press 'D'
  on 'noeol.ts'
  has(press('l', 'j'), '1 export const noeol = 1;', 'its line')
  press 'D'
end)

check('a review not shaped as one', function()
  repo.write(dir, '.reviews/odd.json', { '{ "title": "Odd", "sections": [ 1, {} ], "threads": [ {} ] }' })
  repo.write(
    dir,
    '.reviews/nulls.json',
    { '{ "title": "Nulls", "sections": [], "diff": null, "threads": [ { "id": 1, "file": null, "lines": null, "title": null, "messages": [] } ] }' }
  )
  press('j', 'k')
  has(press 'gr', 'Nulls', 'the others are there to choose')
  os.remove(dir .. '/.reviews/odd.json')
  os.remove(dir .. '/.reviews/nulls.json')
end)

check('names of wide characters', function()
  -- a row wider than the tree is an error of its own; what is after the name is still there
  has(press '+', '…', 'the name is cut')
  has(press 'gc', '… +1 -1 0', 'and its lines are counted')
  press 'gc'
end)

check('the tabs with a review chosen', function()
  press 'gr'
  has(press '<CR>', ' 1 Tree 2 Changes 3 Threads', 'all of them')
  press 'gr'
  press 'x'
end)

check('the pane scrolled when types land', function()
  press('gg', '<M-j>')
  stays 'the pane'
end)

check('the tree scrolled when types land', function()
  c:resize(150, 16)
  on 'long.ts'
  press('+', '<C-e>', '<C-e>')
  stays 'the tree'
  press '-'
  c:resize(150, 40)
end)

check('the code scrolled when types land', function()
  on 'store.ts'
  c:resize(150, 16)
  press('J', '12j', '9<C-e>')
  stays 'the code'
  press 'K'
  c:resize(150, 40)
end)

check('the cursor in the pane beside the code when types land', function()
  on 'store.ts'
  press('J', '<C-w>l', '3j')
  stays 'the cursor'
  -- and the other way about, the pane scrolled from the code
  press('<Esc>', '<M-j>')
  stays 'the pane'
  on 'find('
  has(press 'gu', 'uses of find()', 'the walk')
  press('<C-w>l', 'gg')
  stays 'the cursor in the uses'
  press('<Esc>', 'K')
  press('<Esc>', 'K')
end)

check('the terminal another size', function()
  local function sized(what)
    for _, cols in ipairs { 190, 120, 150 } do
      c:resize(cols, 40)
      c:settle()
      stays(what .. ' at ' .. cols)
    end
  end
  on 'store.ts'
  -- its pane on the Map, whose folders are over one another or beside
  for _ = 1, 4 do
    if table.concat(c:screen(), '\n'):find 'folder · type · library' then
      break
    end
    press '<Tab>'
  end
  has(table.concat(c:screen(), '\n'), 'folder · type · library', 'the Map')
  sized 'the tree'
  press 'J'
  sized 'the code'
  press('K', 'gr', '<CR>', '3')
  sized 'the threads'
  press('<CR>', 'gp')
  local function share()
    return c:lua "local st = require 'seam.state' return vim.api.nvim_win_get_width(st.rwin.info.pane) / vim.o.columns"
  end
  local was = share()
  c:resize(190, 40)
  c:settle()
  expect(math.abs(share() - was) < 0.02, 'the pane beside a thread has its share', was .. ' then ' .. share())
  c:resize(150, 40)
  press('gp', '<Esc>', 'gr', 'x')
end)

check('in the pane beside a thread when its file is edited above', function()
  local file = dir .. '/src/store.ts'
  local was = table.concat(vim.fn.readfile(file), '\n')
  press('gr', '<CR>', '3', '<CR>', 'gp', '<C-w>l')
  has(table.concat(c:screen(), '\n'), '/store.ts:8 used by', 'the function the thread is in')
  repo.write(dir, 'src/store.ts', { '// one more line', was })
  c:lua "require('seam.screen').ask_changes()"
  c:settle()
  has(press 'j', '/store.ts:9 used by', 'and still, a line further down')
  repo.write(dir, 'src/store.ts', { was })
  c:lua "require('seam.screen').ask_changes()"
  press('<Esc>', 'gp', '<Esc>', 'gr', 'x')
end)

check('the row under the last thread', function()
  press('gr', '<CR>', '3', 'G')
  local screen = table.concat(c:screen(), '\n')
  expect(not screen:find 'No threads match', 'there are threads', screen)
  press('gr', 'x')
end)

check('a thread in a file with a long name', function()
  local file = dir .. '/.reviews/kept.json'
  local kept = table.concat(vim.fn.readfile(file), '\n')
  local r = vim.json.decode(kept)
  local wide = 'src/とても長い名前のファイル、まだまだ続くよ、どこまでも.ts'
  table.insert(r.threads, { id = 9, file = wide, lines = { 3, 3 }, label = 'question', messages = { { author = 'agent', text = 'This?' } } })
  repo.write(dir, '.reviews/kept.json', { vim.json.encode(r) })
  press('gr', '<CR>')
  has(press '3', '…:3 · 1 msg', 'its name is cut and not what is after it')
  repo.write(dir, '.reviews/kept.json', { kept })
  press('gr', 'x')
end)

check('the last thread of the filter answered while it is read', function()
  press('gr', '<CR>', '3', 'f', '<C-w>l', 'G', 'zt')
  local file = dir .. '/.reviews/kept.json'
  local kept = table.concat(vim.fn.readfile(file), '\n')
  local r = vim.json.decode(kept)
  for _, th in ipairs(r.threads) do
    th.status = 'resolved'
  end
  repo.write(dir, '.reviews/kept.json', { vim.json.encode(r) })
  c:lua "vim.api.nvim_exec_autocmds('FocusGained', {})"
  c:settle()
  local screen = table.concat(c:screen(), '\n')
  expect(screen:find('│  No threads match the current filter', 1, true), 'what is said then is all in sight', screen)
  repo.write(dir, '.reviews/kept.json', { kept })
  press('<C-w>h', 'f', 'f', 'f', 'f', 'gr', 'x')
end)

check('into the pane while it is hidden', function()
  on 'store.ts'
  press('J', 'gp')
  local was = table.concat(c:screen(), '\n')
  local is = press '<C-w>l'
  expect(was == is, 'the code has the screen still', is)
  -- and with seam closed and opened since
  press('K', 'q', ':Seam<CR>')
  on 'store.ts'
  was = press 'J'
  is = press '<C-w>l'
  expect(was == is, 'and has it still, opened again', is)
  press('gp', 'K')
end)

check('a file removed while seam is open', function()
  os.remove(dir .. '/src/types.ts')
  local screen = press('gg', 'R')
  local n = 0
  for line in vim.gsplit(screen, '\n') do
    n = n + (line:find '^_.*%Wtypes%.ts' and 1 or 0)
  end
  expect(n == 1, 'it is there once, as gone', screen)
  repo.git(dir, 'checkout', '--', 'src/types.ts')
  press 'R'
end)

check('seam opened again, a changed file removed since', function()
  local file = dir .. '/src/store.ts'
  local was = table.concat(vim.fn.readfile(file), '\n')
  -- on the folder's code
  press 'gg'
  for _ = 1, 4 do
    if c:lua "return require('seam.state').view.at" ~= 'Code' then
      press '<Tab>'
    end
  end
  press('R', 'v', 'q')
  os.remove(file)
  -- drawn before git has said what changed since
  for _, key in ipairs { ':Seam<CR>', 'gg', 't', '<M-j>' } do
    c:type(key)
  end
  has(press '<M-k>', 'src/crlf.ts', 'the others are there')
  press('t', 'v')
  repo.write(dir, 'src/store.ts', { was })
  press 'R'
end)

check('a commit made while seam is open', function()
  local own = dir .. '-commit'
  vim.fn.mkdir(own, 'p')
  repo.git(own, 'init', '-q')
  repo.write(own, 'a.ts', { 'export const a = 1', 'export const b = 1' })
  repo.git(own, 'add', '.')
  repo.git(own, 'commit', '-qm', 'one')
  repo.write(own, 'a.ts', { 'export const a = 2', 'export const b = 1' })
  repo.git(own, 'add', '.')
  repo.write(own, 'a.ts', { 'export const a = 2', 'export const b = 2' })
  c:open(own)
  has(press 'gc', 'a.ts +2 -2', 'both lines before it')
  repo.git(own, 'commit', '-qm', 'two')
  has(press 'R', 'a.ts +1 -1', 'after it only what is not in it')
  vim.fn.delete(own, 'rf')
end)

check('a folder of a repository', function()
  c:open(dir .. '/src')
  has(press 'gc', 'store.ts +5 -1', 'a file against what it was')
  has(table.concat(c:screen(), '\n'), 'review/', 'the files there are from the folder')
end)

check('nothing committed yet', function()
  local none = dir .. '-none'
  repo.make(none, 'none')
  repo.git(none, 'add', 'src/store.ts')
  c:open(none)
  local screen = press 'gc'
  has(screen, 'store.ts +28', 'a file added is new')
  has(screen, 'gone.ts +5', 'and one git does not know')
  vim.fn.delete(none, 'rf')
end)

c:close()
vim.fn.delete(dir, 'rf')
io.stdout:write(('awkward: %d checks, %d failures\n'):format(checks, failed))
vim.cmd(failed == 0 and 'qa!' or 'cquit 1')
