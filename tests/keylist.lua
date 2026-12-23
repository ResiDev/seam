-- `?`: the keys an entry lists, the list narrowed by what is typed, one
-- pressed from it; and every key of the screens described where Neovim lists
-- them.
--   nvim -l tests/keylist.lua
-- Exits 0 when nothing failed.
local api = vim.api
local root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h')
vim.opt.runtimepath:prepend(root)
local hints = require 'seam.hints'
local keylist = require 'seam.keylist'

local failures, checks = {}, 0
local function eq(got, want, what)
  checks = checks + 1
  if not vim.deep_equal(got, want) then
    failures[#failures + 1] = what
    io.stdout:write('FAIL ' .. what .. ': want ' .. vim.inspect(want):gsub('%s+', ' ') .. '  (got ' .. vim.inspect(got):gsub('%s+', ' ') .. ')\n')
  end
end

eq(keylist.split ']c [c', { ']c', '[c' }, 'two keys')
eq(keylist.split 'za / zc / <Tab>', { 'za', 'zc', '<Tab>' }, 'with slashes')
eq(keylist.split '/', { '/' }, 'the search key')
eq(keylist.split 'v / V then c', {}, 'no one key to press')

local GROUPS = {
  { 'This row', { { 'l', 'open it: a folder, a file' }, { 'L H', "the next or previous file's row" }, { 'gu', 'its uses' } } },
  { 'Fold the tree', { { '-', 'close a layer everywhere' }, { 'zM zR', 'close every folder' } } },
  { 'The tree', { { ']c [c', 'the next and previous change' }, { 'gc', 'the changes to read' } } },
}
local entries = keylist.entries(GROUPS)
local function found(q)
  return vim.tbl_map(function(e)
    return e.keys
  end, keylist.match(entries, q))
end
eq(#found '', 7, 'nothing typed: every key')
eq(found 'fold', { '-', 'zM zR', 'l' }, 'the group of that word first, then a part of a word')
eq(found 'next change', { ']c [c' }, 'every word has to be there')
eq(found 'CLOSE', { '-', 'zM zR' }, 'whatever its case')
eq(found 'gc', { 'gc' }, 'a key, by its name')
eq(found('H')[1], 'L H', 'a key typed is first')
eq(found 'nothing such', {}, 'none')

-- described, by the same words
local buf = api.nvim_create_buf(false, true)
api.nvim_set_current_buf(buf)
local pressed = {}
for _, k in ipairs { 'l', ']c', '[c', 'zM', 'x' } do
  vim.keymap.set('n', k, function()
    pressed[#pressed + 1] = k
  end, { buffer = buf, nowait = true, silent = true })
end
hints.describe(buf, GROUPS)
local function desc(k)
  local a = vim.fn.maparg(k, 'n', false, true)
  return { a.desc, a.nowait }
end
eq({ desc 'l', desc '[c', desc 'x' }, { { 'open it: a folder, a file', 1 }, { 'the next and previous change', 1 }, { nil, 1 } }, 'each key says what it does')
vim.cmd 'normal l'
eq(pressed, { 'l' }, 'and still does it')

-- open, narrowed, one pressed
hints.open(GROUPS)
eq({ keylist.is_open(), #keylist.state().keys }, { true, 7 }, 'open on every key')
api.nvim_buf_set_lines(0, 0, -1, false, { 'fold' })
api.nvim_exec_autocmds('TextChangedI', { buffer = api.nvim_get_current_buf() })
eq(keylist.state(), { sel = 1, keys = { '-', 'zM zR', 'l' } }, 'typed in, narrowed')
api.nvim_buf_set_lines(0, 0, -1, false, { 'every folder' })
keylist.press()
eq({ keylist.is_open(), api.nvim_get_current_buf() == buf }, { false, true }, 'pressed: closed, the cursor back')
vim.wait(50)
api.nvim_feedkeys('', 'x', false)
eq(pressed, { 'l', 'zM' }, 'the first of its keys pressed there')

-- the real screens: every key listed that is a key is mapped, or Vim's own
local OWN = { j = true, k = true }
for _, kind in ipairs { 'tree' } do
  local tree = require 'seam.screen_tree'
  local st = require 'seam.state'
  st.names = {}
  local groups = tree.all_keys()
  local b = api.nvim_create_buf(false, true)
  local real = require('seam.draw').scratch
  require('seam.draw').scratch = function(name)
    return name == 'tree' and b or api.nvim_create_buf(false, true)
  end
  tree.init()
  require('seam.draw').scratch = real
  local missing = {}
  api.nvim_buf_call(b, function()
    for _, e in ipairs(keylist.entries(groups)) do
      for _, k in ipairs(keylist.split(e.keys)) do
        if not OWN[k] and vim.fn.maparg(k, 'n', false, true).buffer ~= 1 then
          missing[#missing + 1] = k
        end
      end
    end
  end)
  eq(missing, {}, 'on the ' .. kind .. ' every key listed is there')
  hints.describe(b, groups)
  local silent = {}
  for _, map in ipairs(api.nvim_buf_get_keymap(b, 'n')) do
    if not map.desc then
      silent[#silent + 1] = map.lhs
    end
  end
  table.sort(silent)
  -- K does nothing on the tree, S is listed with a second source
  eq(silent, { 'K', 'S' }, 'and every key there is listed')
end

-- the status line of a window too narrow for every key
do
  vim.o.columns = 60
  local line = hints.status('here', { { 'x', 's' }, { '<Tab>', '<M-j> <M-k>' }, { 'q' } }, 0):gsub('%%#%w+#', '')
  eq(line:match 'x read it.*' or line, 'x read it   s order  │  <Tab> view ', 'the last keys are dropped, not the group they are in')
end

io.stdout:write(('keylist: %d checks, %d failures\n'):format(checks, #failures))
vim.cmd(#failures == 0 and 'qa!' or 'cquit 1')
