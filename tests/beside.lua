-- The code screen's pane beside the code it is about: the Map in Code's place, so it never
-- shows what the left does, the diff on or off; Code again on the next name.
--   nvim -l tests/beside.lua
-- Exits 0 when nothing failed.
local root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h')
vim.opt.runtimepath:prepend(root)
local changed = require 'seam.views.changed'
local index = require 'seam.index'
local st = require 'seam.state'
local views = require 'seam.views'

local failures, checks = {}, 0
local function eq(got, want, what)
  checks = checks + 1
  if not vim.deep_equal(got, want) then
    failures[#failures + 1] = what
    io.stdout:write('FAIL ' .. what .. ': want ' .. vim.inspect(want):gsub('%s+', ' ') .. '  (got ' .. vim.inspect(got):gsub('%s+', ' ') .. ')\n')
  end
end

local ID = 'src/a.ts:1:save'
local m = {
  graph = index.graph { { id = ID, name = 'save', kind = 'function', path = 'src/a.ts', line = 1, end_line = 5, calls = {} } },
}
index.model = function()
  return m
end
st.screen = 'code'

local own = { kind = 'fn', id = ID, path = 'src/a.ts', key = 'f:src/a.ts\n' .. ID, own = true }
local other = { kind = 'fn', id = ID, path = 'src/a.ts', key = own.key }
local typed = { kind = 'type', name = 'Row', path = 'src/a.ts', line = 9, key = 'type:Row', own = true }

local function tabs(row)
  return vim.tbl_map(function(v)
    return v.name
  end, views.tabs(row))
end
local function shown(row, sv)
  return (views.shown(row, sv) or {}).name
end

eq(tabs(own), { 'Map', 'Outline', 'Types', 'Tests' }, 'the left shows its code: the Map in Code’s place')
eq(tabs(other), { 'Code', 'Outline', 'Types', 'Map', 'Tests' }, 'a name in the code has its own')
eq(tabs(typed), { 'Outline', 'Types' }, 'a type nothing takes or gives has no Map')
eq(tabs { kind = 'file', path = 'src/a.ts' }, { 'Code', 'Outline', 'Map', 'Tests' }, 'a file has its Outline and no Types')

local sv = views.new()
eq(shown(own, sv), 'Map', 'the first shown is the Map')
eq(shown(other, sv), 'Code', 'the next name shows its code')
views.step(own, sv)
eq(shown(own, sv), 'Outline', '<Tab> goes to the Outline')
eq(shown(other, sv), 'Outline', 'which stays chosen on the next name')
views.step(own, sv)
eq(shown(own, sv), 'Types', '<Tab> goes to Types')
eq(shown({ kind = 'file', path = 'src/a.ts' }, sv), 'Outline', 'and a file, with none, shows its Outline')
views.step(own, sv)
eq(shown(own, sv), 'Tests', '<Tab> goes to Tests')
views.step(own, sv)
eq(shown(own, sv), 'Map', '<Tab> again, the Map')
eq(shown(other, sv), 'Code', 'and the next name shows its code, not its Map')
views.step(other, sv, -1)
views.step(other, sv, -1)
eq(shown(other, sv), 'Map', 'the Map chosen on a name')
eq(shown(own, sv), 'Map', 'is the Map here too')

-- the diff on, and the function changed: the left has its changes inline, so no Code here either
changed.on = function()
  return true
end
changed.has = function()
  return true
end
sv = views.new()
eq(tabs(own), { 'Map', 'Outline', 'Types', 'Tests' }, 'with the diff on too, the Map in Code’s place')
eq(shown(own, sv), 'Map', 'and is shown')
eq(shown(other, sv), 'Code', 'a name in the code has its changes')

io.stdout:write(('beside: %d checks, %d failures\n'):format(checks, #failures))
os.exit(#failures == 0 and 0 or 1)
