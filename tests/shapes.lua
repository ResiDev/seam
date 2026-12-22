-- Types with the diff on, on a small repo written here with git and indexed
-- by scripts/extract.lua: the types and signatures the range changed, as
-- code folded to what changed; who uses each; what changed only inside, what
-- is gone, and what is not a change at all.
--   nvim -l tests/shapes.lua
-- Exits 0 when nothing failed.
local root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h')
vim.opt.runtimepath:prepend(root)
vim.env.XDG_STATE_HOME = vim.fn.tempname()
local changes = require 'seam.changes'
local code = require 'seam.code'
local index = require 'seam.index'
local st = require 'seam.state'
local used = require 'seam.used'
local views = require 'seam.views'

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
  'src/menu.ts',
  [[
export type Input = 'touch' | 'keys';
export type Menu = {
  page: number;
  title: string;
  labels: string[];
  open: boolean;
  /** Who asked. */
  by: string;
};
export function openMenu(options: {
  page: number;
  labels: string[];
  title: string;
  onOpen: (page: number, input: Input) => void;
  onClose: () => void;
}) {
  options.onOpen(options.page, 'keys');
}
export function inside(menu: Menu) {
  return menu.page;
}
export const wrapped = (menu: Menu | null | undefined) => Number(menu?.page) || 0;
export function said(menu: Menu) {
  return menu.by;
}
]]
)
write(
  'src/screen.ts',
  [[
import { inside, openMenu } from './menu';
export function screen() {
  openMenu({ page: 1, labels: [], onOpen: () => {}, onClose: () => {} });
}
export function a() {
  return inside(null as never);
}
export function b() {
  return inside(null as never);
}
export function c() {
  return inside(null as never);
}
]]
)
write('src/old.ts', 'export const old = 1;')
git('add', '.')
git('commit', '-q', '-m', 'a')

write(
  'src/menu.ts',
  [[
export type MenuAt = { page: number; input: 'touch' | 'keys' };
export type Menu = {
  page: number;
  title: string;
  labels: string[];
  open: boolean;
  /** Who asked for it. */
  by: string;
};
export function openMenu(options: {
  page: number;
  labels: string[];
  title: string;
  onOpen: (at: MenuAt) => void;
  onClose: () => void;
}) {
  options.onOpen({ page: options.page, input: 'keys' });
}
export function inside(menu: Menu) {
  return menu.page + 1;
}
export const wrapped = (menu: Menu | null | undefined) =>
  Number(menu?.page) || 0;
export function said(menu: Menu) {
  return menu.by;
}
function kept(at: MenuAt) {
  return at.page;
}
]]
)
write('src/new.ts', 'export function fresh(n: number) {\n  return n;\n}\nfunction own() {\n  return 1;\n}')
vim.fn.delete(repo .. '/src/old.ts')

local out = vim.fn.tempname()
local r = vim.system({ vim.v.progpath, '--headless', '--clean', '-l', root .. '/scripts/extract.lua', repo, out }, { text = true }):wait()
assert(r.code == 0, r.stderr)
local m = index.made(table.concat(vim.fn.readfile(out), '\n'))
index.model = function()
  return m
end
st.root, code.root = repo, repo
code.reset()
changes.ask(repo, function() end)
vim.wait(10000, function()
  return changes.get() ~= nil
end, 10)

-- what the Types tab draws for a row, each line with what is said at its end
local types = vim.tbl_filter(function(v)
  return v.name == 'Types'
end, views.list)[1]
local function drawn(x, display)
  local rows = {}
  types.draw(rows, x, m, display, { width = 100, open = {} })
  return vim.tbl_map(function(l)
    local t = l:text()
    for _, v in ipairs(l.virt or {}) do
      t = t .. ' |' .. vim.trim(v[2])
    end
    return (t:gsub('%s+$', ''))
  end, rows)
end
local menu = { kind = 'file', path = 'src/menu.ts' }
local dir = { kind = 'dir', item = { kind = 'dir', path = 'src', segs = { 'src' } } }

eq(views.displays(types, menu), { 'types' }, 'the diff off: the types, as they are')
st.diff = true
eq(views.displays(types, menu), { 'changed', 'all' }, 'on: what changed first, and all of them on o')
eq(views.displays(types, { kind = 'file', path = 'src/screen.ts' }), { 'types' }, 'a file the range left alone: its types')

eq(drawn(menu, 'changed'), {
  "    1  export type MenuAt = { page: number; input: 'touch' | 'keys' }; |used by openMenu, kept |new",
  '',
  '   10  export function openMenu(options: { |used by screen',
  '     ⋯ 2 lines unchanged',
  '   13    title: string;',
  '   14    onOpen: (at: MenuAt) => void; |−1',
  '   15    onClose: () => void;',
  '   16  }) {',
  '',
  '   27  function kept(at: MenuAt) { |new',
  '',
  ' changed only inside  Menu, inside',
  ' gone  Input',
}, 'a file: its types, its signatures, the rest by name; one only wrapped differently is not said')
st.removed = true
eq(vim.list_slice(drawn(menu, 'changed'), 5, 7), {
  '   13    title: string;',
  '         onOpen: (page: number, input: Input) => void;',
  '   14    onOpen: (at: MenuAt) => void;',
}, 'with the removed lines, as it was over as it is')
st.removed = nil
eq(drawn(dir, 'changed'), {
  ' menu.ts',
  "    1  export type MenuAt = { page: number; input: 'touch' | 'keys' }; |used by openMenu, kept |new",
  '',
  '   10  export function openMenu(options: { |used by screen',
  '     ⋯ 2 lines unchanged',
  '   13    title: string;',
  '   14    onOpen: (at: MenuAt) => void; |−1',
  '   15    onClose: () => void;',
  '   16  }) {',
  ' gone  Input',
  '',
  ' new.ts   new file',
  '    1  export function fresh(n: number) {',
  '',
  ' 1 file gone  old.ts',
}, 'a folder: by file, what each exports')

-- who uses a declaration, at the end of its first line in the code
local by = used.lines(m, 'src/menu.ts')
eq({ by[1], by[10], by[19], by[2] }, { 'used by openMenu, kept', 'used by screen', 'used by 3', 'used by 3' }, 'two by name, more counted')
eq(by[24], nil, 'nothing said of one no code here uses')
eq(by[11], nil, 'nor of a line that declares nothing')

vim.fn.delete(repo, 'rf')
vim.fn.delete(vim.env.XDG_STATE_HOME, 'rf')
io.stdout:write(('shapes: %d checks, %d failures\n'):format(checks, #failures))
vim.cmd(#failures == 0 and 'qa!' or 'cquit 1')
