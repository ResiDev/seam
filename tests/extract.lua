-- nvim --headless --clean -l tests/extract.lua
-- The treesitter index's users on small repos written here: a value and a
-- type of one name, in either order, and two declarations on one row.
local here = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h')
package.path = here .. '/lua/?.lua;' .. here .. '/lua/?/init.lua;' .. package.path
local index = require 'seam.index'
local outline = require 'seam.outline'

local n, failed = 0, 0
local function ok(cond, what)
  n = n + 1
  if not cond then
    failed = failed + 1
    io.stdout:write('FAIL ' .. what .. '\n')
  end
end

-- the index of a repo of `files`, path -> source
local function index_of(files)
  local dir = vim.fn.tempname()
  for path, src in pairs(files) do
    vim.fn.mkdir(vim.fs.dirname(dir .. '/' .. path), 'p')
    vim.fn.writefile(vim.split(src, '\n'), dir .. '/' .. path)
  end
  local out = dir .. '/index.json'
  local res = vim.system({ vim.v.progpath, '--headless', '--clean', '-l', here .. '/scripts/extract.lua', dir, out }):wait()
  assert(res.code == 0, res.stderr)
  local m = index.read(out)
  vim.fn.delete(dir, 'rf')
  return m
end

local function all()
  return true
end

local function holders(m, id)
  local out = {}
  for _, h in ipairs(m.users[id] or {}) do
    out[#out + 1] = h:match '[^:]*$'
  end
  table.sort(out)
  return table.concat(out, ' ')
end

local USE = table.concat({
  "import { Status, LIMIT } from './status'",
  'export function pick(): Status { return Status.on }',
  'export const both = [Status.on, LIMIT]',
}, '\n')

for _, order in ipairs { 'value first', 'type first' } do
  local value = 'export const Status = { on: LIMIT } as const'
  local ty = 'export type Status = (typeof Status)[keyof typeof Status]'
  local m = index_of {
    ['src/status.ts'] = table.concat({
      'export const LIMIT = 3',
      order == 'value first' and value or ty,
      order == 'value first' and ty or value,
    }, '\n'),
    ['src/use.ts'] = USE,
  }
  local id = 'src/status.ts:' .. (order == 'value first' and 2 or 3) .. ':Status'
  ok(m.graph.nodes[id] and m.graph.nodes[id].kind == 'value', order .. ': the value is a node')
  ok(holders(m, id) == 'both pick', order .. ': the value has the users of its name, got ' .. holders(m, id))
  ok(#outline.users(m, id, all) == 2, order .. ': a value counts the functions and values naming it')
  ok(holders(m, 'src/status.ts:1:LIMIT'):find 'Status' ~= nil, order .. ': a use inside the value is its own, got ' .. holders(m, 'src/status.ts:1:LIMIT'))
end

do
  local m = index_of {
    ['src/card.ts'] = table.concat({
      'export type Card = { id: string }',
      'export const LIMIT = 3',
      'export const first = LIMIT, second: Card | null = null',
    }, '\n'),
  }
  ok(holders(m, 'src/card.ts:2:LIMIT') == 'first', 'one row: LIMIT is named by first alone, got ' .. holders(m, 'src/card.ts:2:LIMIT'))
  ok(holders(m, 'src/card.ts:1:Card') == 'second', 'one row: Card is named by second alone, got ' .. holders(m, 'src/card.ts:1:Card'))
  ok(holders(m, 'src/card.ts:3:second') == '', 'one row: a name where it is declared is no use of it, got ' .. holders(m, 'src/card.ts:3:second'))
end

io.stdout:write(('extract: %d checks, %d failures\n'):format(n, failed))
if failed > 0 then
  os.exit(1)
end
