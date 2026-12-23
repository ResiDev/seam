-- The Outline on a small repo written here with git and indexed by
-- scripts/extract.lua: what a file declares, as code without the insides of
-- functions, of the kinds the tree's bar has on; with the diff on, what the
-- range changed of it, what changed only inside, what is gone, and what is
-- no change at all; and who uses each.
--   nvim -l tests/declared.lua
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
export const LIMIT = 10;
export const save = mutation({
  args: { page: v.number() },
  handler: async (ctx) => {
    first(ctx);
    second(ctx);
  },
});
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
export const LIMIT = 10;
export const save = mutation({
  args: { page: v.number(), by: v.string() },
  handler: async (ctx) => {
    first(ctx);
    third(ctx);
  },
});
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

local declared = require 'seam.views.declared'
st.outline = require('seam.outline').new()
local shows = st.outline.shows
-- what the Outline draws for a row, each line after what is over it and with what is at its end
local function drawn(x)
  local rows = {}
  declared.draw(rows, x, m, 'outline', { width = 100 })
  return vim.tbl_map(function(l)
    local t = ''
    for i = 2, #(l.over or {}) do
      t = t .. l.over[i][1]
    end
    t = (t ~= '' and '[' .. t .. '] ' or '') .. l:text()
    for _, v in ipairs(l.virt or {}) do
      t = t .. ' |' .. vim.trim(v[2])
    end
    return (t:gsub('%s+$', ''))
  end, rows),
    rows
end
local menu = { kind = 'file', path = 'src/menu.ts' }
local dir = { kind = 'dir', item = { kind = 'dir', path = 'src', segs = { 'src' } } }

shows.f, shows.t = false, false
eq(drawn(menu), {
  ' f functions   t types   v constants     e exports only',
  '',
  '   30  export const LIMIT = 10;',
  '',
  '   31  export const save = mutation({',
  '   32    args: { page: v.number(), by: v.string() },',
  '   33    handler: async (ctx) => {',
  '     ⋯ 2 lines inside',
  '   36    },',
  '   37  });',
}, 'the diff off, constants alone: all of them, a function in one without its inside')
shows.f, shows.v, shows.e = true, false, true
eq(vim.list_slice(drawn(menu), 11, 16), {
  '[used by a, b, c]    19  export function inside(menu: Menu) {',
  '',
  '   22  export const wrapped = (menu: Menu | null | undefined) =>',
  '   23    Number(menu?.page) || 0;',
  '',
  '   24  export function said(menu: Menu) {',
}, 'functions as far as their bodies, the exports alone')
shows.t, shows.v, shows.e = true, true, nil

st.diff = true
local whole = {
  ' f functions   t types   v constants     e exports only     only what changed, D for all',
  '',
  "[new   used by openMenu, kept]     1  export type MenuAt = { page: number; input: 'touch' | 'keys' };",
  '',
  '   31  export const save = mutation({',
  '   32    args: { page: v.number(), by: v.string() }, |−1',
  '   33    handler: async (ctx) => {',
  '     ⋯ 2 lines inside',
  '   36    },',
  '   37  });',
  '',
  '[used by screen]    10  export function openMenu(options: {',
  '     ⋯ 2 lines unchanged',
  '   13    title: string;',
  '   14    onOpen: (at: MenuAt) => void; |−1',
  '   15    onClose: () => void;',
  '   16  }) {',
  '',
  '[new]    27  function kept(at: MenuAt) {',
  '',
  ' changed only inside  Menu, inside',
  ' gone  Input',
}
eq(drawn(menu), whole, 'the diff on: only what changed; one only wrapped differently is not said')
local on_fn, rows = drawn { kind = 'fn', id = 'src/menu.ts:10:openMenu', path = 'src/menu.ts' }
eq({ on_fn, declared.cursor(rows) }, { whole, 12 }, 'on a function: the file it is in, resting on it')
eq(
  drawn({ kind = 'file', path = 'src/screen.ts' })[1]:match '%S+ in this file.*',
  'nothing in this file changed',
  'a file the range left alone says so, and has all of it'
)
shows.f, shows.v = false, false
eq(drawn(menu), {
  whole[1],
  '',
  whole[3],
  '',
  ' changed only inside  Menu',
  ' gone  Input',
}, 'types alone, in what is told by name too')
shows.f, shows.v = true, true
st.removed = true
eq(vim.list_slice(drawn(menu), 15, 17), {
  '   13    title: string;',
  '         onOpen: (page: number, input: Input) => void;',
  '   14    onOpen: (at: MenuAt) => void;',
}, 'with the removed lines, as it was over as it is')
st.removed = nil
local folder = drawn(dir)
eq({ folder[3], folder[4] }, { ' menu.ts', whole[3] }, 'a folder: by file')
eq(vim.list_slice(folder, #folder - 5), {
  '',
  ' new.ts   new file',
  '    1  export function fresh(n: number) {',
  '    4  function own() {',
  '',
  ' 1 file gone  old.ts',
}, 'a new file said once, a file gone by name')

-- on the code screen the kinds are chosen on the tree: said where one is left out
st.screen, st.outline.shows = 'code', { f = true, t = true }
eq(drawn(menu)[1], ' only functions or types, as chosen on the tree   only what changed, D for all', 'a kind left out')
st.outline.shows = shows
eq(drawn(menu)[1], ' only what changed, D for all', 'every kind there')
st.screen = nil

-- all of the file, what changed lit
local function green(x, text)
  local _, rs = drawn(x)
  for _, r in ipairs(rs) do
    if r:text():find(text, 1, true) then
      return r.bg == 'SeamDiffAdd'
    end
  end
end
st.whole = true
local all = drawn(menu)
eq(all[1], ' f functions   t types   v constants     e exports only', 'D again: nothing narrowed')
eq(
  vim.tbl_filter(function(l)
    return l:find 'type Menu ' or l:find 'inside%(' or l:find 'LIMIT' or l:find '^ changed only' or l:find 'unchanged'
  end, all),
  {
    '[changed inside   used by inside, wrapped, said]     2  export type Menu = {',
    '   30  export const LIMIT = 10;',
    '[changed inside   used by a, b, c]    19  export function inside(menu: Menu) {',
  },
  'all of them, what changed only inside saying so, no line folded'
)
eq({ green(menu, 'MenuAt = '), green(menu, 'by: v.string()'), green(menu, 'LIMIT') }, { true, true, false }, 'what is new or changed on green, the rest not')
eq(green({ kind = 'file', path = 'src/new.ts' }, 'fresh'), true, 'a file all new too')
st.whole = nil
eq(green(menu, 'function kept'), true, 'a new declaration on green too where only the changes are')

-- Code of a file or a folder: the kinds that are on, as the Outline
local function coded(x)
  local rs = {}
  views.list[1].draw(rs, x, m, 'code', { width = 100 })
  return vim.tbl_map(function(l)
    local text = l:text()
    for _, w in ipairs(l.virt or {}) do
      text = text .. ' |' .. vim.trim(w[2])
    end
    return (text:gsub('%s+$', ''))
  end, rs)
end
local function has(rows_, text)
  return vim.iter(rows_):any(function(l)
    return l:find(text, 1, true) ~= nil
  end)
end
local BAR = ' f functions   t types   v constants     e exports only'
eq({ coded(menu)[1] ~= BAR, has(coded(menu), 'function inside') }, { true, true }, 'every kind on: the file as it is')
shows.f, shows.v = false, false
local types = {
  BAR,
  '',
  "    1  export type MenuAt = { page: number; input: 'touch' | 'keys' };",
  '',
  '     ⋯ 2 lines unchanged',
  '    4    title: string;',
  '    5    labels: string[];',
  '    6    open: boolean;',
  '    7    /** Who asked for it. */ |−1',
  '    8    by: string;',
  '    9  };',
  '',
  ' gone  Input',
}
eq(coded(menu), types, 'types alone: those that changed, no function, one gone by name')
eq(
  coded(dir),
  vim.list_extend(vim.list_extend({ BAR, '', ' src/menu.ts' }, vim.list_slice(types, 3)), { '', ' 2 files with no types changed' }),
  'a folder: its files with such changes, the others counted'
)
eq(has(coded { kind = 'file', path = 'src/new.ts', whole = true }, 'function fresh'), true, 'opened from the row of those left out: the file as it is')
eq(coded { kind = 'file', path = 'src/new.ts' }, { BAR, '', ' no types changed in this file' }, 'none of them changed')
st.whole = true
eq(coded({ kind = 'file', path = 'src/new.ts' })[3], ' no types at the top of this file', 'none at all')
eq({ has(coded(menu), 'title: string;'), has(coded(menu), 'export function') }, { true, false }, 'the whole code: every type, still no function')
st.whole, st.removed = nil, true
eq({ has(coded(menu), 'export type Input'), has(coded(menu), ' gone  ') }, { true, false }, 'the old lines on: one gone as it was')
st.diff, st.removed = nil, nil
eq(
  { has(coded(menu), 'type MenuAt'), has(coded(menu), 'title: string;'), has(coded(menu), 'export function') },
  { true, true, false },
  'the diff off: the types, no function'
)
eq(has(coded { kind = 'fn', id = 'src/menu.ts:19:inside', path = 'src/menu.ts' }, 'function inside'), true, 'a function chosen is its own code whatever is on')
shows.f, shows.v, st.diff = true, true, true

-- the old lines a declaration starts with are under what is said over it
local old = { { meta = { removed = true } }, { meta = {}, over = { 'x' } } }
used.lift(old, 1)
eq({ old[1].over, old[2].over }, { { 'x' } }, 'said over the declaration as it was and as it is')

-- who uses a declaration, over it in the code
local by = used.lines(m, 'src/menu.ts')
eq({ by[1], by[10], by[19], by[2] }, { { 'openMenu', 'kept' }, { 'screen' }, { 'a', 'b', 'c' }, { 'inside', 'wrapped', 'said' } }, 'by name')
local four = { meta = {} }
used.over(four, { 'a', 'b', 'c', 'd', 'e' }, 2)
eq(
  vim.tbl_map(function(c)
    return c[1]
  end, four.over),
  { '  ', 'used by ', 'a, b, c', ' and 2 more' },
  'three by name, the rest counted'
)
eq(by[24], nil, 'nothing said of one no code here uses')
eq(by[11], nil, 'nor of a line that declares nothing')

-- over the first line of all, which Vim leaves out of view when it comes back to it
local draw = require 'seam.draw'
local tall = {}
for i = 1, 200 do
  tall[i] = draw.row():add('line ' .. i)
end
code.add(tall[1], 'src/menu.ts', 1)
used.over(tall[1], { 'a' }, 0)
local win = vim.api.nvim_get_current_win()
vim.api.nvim_win_set_buf(win, draw.scratch 'tall')
draw.put(vim.api.nvim_win_get_buf(win), tall)
local function filled(keys)
  if keys then
    vim.cmd('normal! ' .. vim.keycode(keys))
  end
  code.paint_win(win)
  local v = vim.fn.winsaveview()
  return { v.topline == 1, v.topfill }
end
code.scroll_to(win, 1)
eq(filled(), { true, 1 }, 'in view when it opens')
eq(filled 'G', { false, 0 }, 'gone with the first line')
eq(filled 'gg', { true, 1 }, 'back with it')
eq(filled '<C-e>', { true, 0 }, 'scrolled by, a row at a time, it stays gone')
code.scroll_to(win, 2, 2)
eq(vim.fn.winsaveview().topfill, 0, 'nothing asked for over a line with nothing over it')

vim.fn.delete(repo, 'rf')
vim.fn.delete(vim.env.XDG_STATE_HOME, 'rf')
io.stdout:write(('declared: %d checks, %d failures\n'):format(checks, #failures))
vim.cmd(#failures == 0 and 'qa!' or 'cquit 1')
