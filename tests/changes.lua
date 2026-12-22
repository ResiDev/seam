-- What changed, on two versions of a file written here: each declaration
-- new, gone or changed by its text, a function's signature against its
-- body, the names used at `from`; the hunks between two versions and the
-- bytes that changed on a line, laid out with folds, by Vim's own diff.
--   nvim -l tests/changes.lua
-- Exits 0 when nothing failed.
local root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h')
vim.opt.runtimepath:prepend(root)
local changes = require 'seam.changes'
local code = require 'seam.code'
local diff = require 'seam.diff'
diff.codediff = false

local failures, checks = {}, 0
local function eq(got, want, what)
  checks = checks + 1
  if not vim.deep_equal(got, want) then
    failures[#failures + 1] = what .. ': want ' .. vim.inspect(want):gsub('%s+', ' ') .. '  (got ' .. vim.inspect(got):gsub('%s+', ' ') .. ')'
    io.stdout:write('FAIL ' .. failures[#failures] .. '\n')
  end
end

local BEFORE = [[
import type { Step } from "./types";

/** Why a stored walkthrough was not picked up again. */
export type DropReason = "expired" | "taskNotTodo";

export type Kept = { a: string };

export function storageFailed(record: "tasks" | "walkthrough", error: unknown): Problem {
  return { type: "storageFailed", record, error };
}

export function recordDropped(walkthrough: string, reason: DropReason): Problem {
  return { type: "recordDropped", walkthrough, reason };
}

export const saveTo = (adapter: Adapter, record: unknown) => {
  adapter.save(record);
};

export const DEFAULTS = { maxAge: 7 };

function same(x: number): number {
  return x + 1;
}
]]

local AFTER = [[
import type { Step } from "./types";

/** Why a stored entry was dropped: its walkthrough starts again. */
export type DropReason = "expired" | "unreadable";

export type Kept = { a: string };

export function storageFailed(error: unknown): Problem {
  return { type: "storageFailed", error };
}

export function recordDropped(walkthrough: string, reason: DropReason): Problem {
  return { type: "recordDropped", walkthrough, reason, at: Date.now() };
}

export function entryDropped(entry: string): Problem {
  return { type: "entryDropped", entry };
}

export const DEFAULTS = { maxAge: 7 };

function same(x: number): number {
  return x + 1;
}
]]

local function lines(s)
  local out = vim.split(s, '\n', { plain = true })
  out[#out] = nil
  return out
end

code.virtual('a:problems.ts', 'problems.ts', lines(BEFORE))
code.virtual('b:problems.ts', 'problems.ts', lines(AFTER))

-- the declarations of one version: their names, kinds, lines with the doc comment
local decls = vim.tbl_map(function(d)
  return ('%s %s %d-%d'):format(d.kind, d.name, d.s, d.e)
end, changes.decls_of 'a:problems.ts')
eq(decls, {
  'type DropReason 3-4',
  'type Kept 6-6',
  'fn storageFailed 8-10',
  'fn recordDropped 12-14',
  'fn saveTo 16-18',
  'value DEFAULTS 20-20',
  'fn same 22-24',
}, "a version's declarations")

-- compared by name: the order now, the gone after
local f = changes.compare('a:problems.ts', 'b:problems.ts')
local states = vim.tbl_map(function(d)
  return d.name .. ' ' .. (d.state or '-')
end, f.list)
eq(states, {
  'DropReason changed',
  'Kept -',
  'storageFailed signature',
  'recordDropped body',
  'entryDropped new',
  'DEFAULTS -',
  'same -',
  'saveTo gone',
}, 'each declaration new, gone, its signature or body changed, or the same')
eq(f.before[5].name, 'saveTo', 'the declarations at from kept in their order')

-- the lines added and removed: a declaration's own, a file's, a folder's summed
local function stat_of(name)
  return { changes.decl_stat(f.by[name]) }
end
eq(stat_of 'entryDropped', { 3, 0 }, 'a new declaration: its lines, all added')
eq(stat_of 'saveTo', { 0, 3 }, 'a gone one: its lines, all removed')
eq(stat_of 'storageFailed', { 2, 2 }, 'a changed one: the lines of it that changed')
eq(stat_of 'DropReason', { 2, 2 }, 'a type with its doc comment')
eq(stat_of 'Kept', { 0, 0 }, 'one the same: none')
do
  code.virtual('src/problems.ts', 'src/problems.ts', lines(AFTER))
  code.virtual('src/new.ts', 'src/new.ts', { 'export const a = 1;', '', 'export const b = 2;' })
  local C = {
    range = { from = 'x' },
    files = { ['src/problems.ts'] = 'changed', ['src/new.ts'] = 'new', ['src/sub/gone.ts'] = 'gone', ['lib/other.ts'] = 'gone' },
    others = {},
    list = { 'lib/other.ts', 'src/new.ts', 'src/problems.ts', 'src/sub/gone.ts' },
    old = { ['src/problems.ts'] = lines(BEFORE), ['src/sub/gone.ts'] = { 'a', 'b' }, ['lib/other.ts'] = { 'x' } },
    decls = {},
  }
  eq({ changes.stat(C, 'src/problems.ts') }, { 8, 8 }, 'a changed file: every line added and removed')
  eq({ changes.stat(C, 'src/new.ts') }, { 3, 0 }, 'a new file: its lines')
  eq({ changes.stat(C, 'src/sub/gone.ts') }, { 0, 2 }, 'a gone file: the lines it had')
  eq({ changes.stat(C, 'src/same.ts') }, {}, 'a file the range left alone: nothing')
  eq({ changes.dir_stat(C, 'src') }, { 11, 10 }, 'a folder: its files summed, the folders under it too')
  eq({ changes.dir_stat(C, 'src/sub') }, { 0, 2 }, 'a folder under it: its own alone')
end

-- a file only at one end: everything new, or everything gone
eq(
  vim.tbl_map(function(d)
    return d.state
  end, changes.compare(nil, 'b:problems.ts').list)[1],
  'new',
  'a new file, its declarations new'
)
eq(
  vim.tbl_map(function(d)
    return d.state
  end, changes.compare('a:problems.ts', nil).list)[3],
  'gone',
  'a gone file, its declarations gone'
)

-- the names used at from: a file that imports it, its own file without
-- its declaration, a file that does not import it
local USER = [[
import { storageFailed } from "./problems";

export function report(error: unknown) {
  reportProblem(storageFailed("tasks", error));
  if (error) reportProblem(storageFailed("walkthrough", error));
}
]]
local OTHER = [[
export function storageFailed() {}
const x = storageFailed();
]]
local C = {
  root = '/nowhere',
  range = { from = 'HEAD' },
  files = { ['user.ts'] = 'changed', ['problems.ts'] = 'changed', ['other.ts'] = 'gone' },
  others = {},
  old = { ['user.ts'] = lines(USER), ['problems.ts'] = lines(BEFORE), ['other.ts'] = lines(OTHER) },
  new = {},
  decls = {},
}
eq(changes.named_at_from(C, 'user.ts', 'storageFailed', 'problems.ts'), { { line = 4, col = 17 }, { line = 5, col = 28 } }, 'the places that named it at from')
eq(changes.named_at_from(C, 'problems.ts', 'storageFailed', 'problems.ts'), {}, 'its own declaration is not a use')
eq(changes.named_at_from(C, 'other.ts', 'storageFailed', 'problems.ts'), {}, 'a file that does not import it')
eq(changes.key(C, 'user.ts', 'from'), 'git:HEAD:user.ts', 'a version at from read by its own key')
eq(changes.key(C, 'user.ts', 'to'), 'user.ts', 'the working tree is the file')
eq(changes.key(C, 'other.ts', 'to'), nil, 'a file gone has nothing at to')

-- the bytes that changed between two lines, word by word
local sa, sb = diff.words('const x = foo(a, b);', 'const x = bar(b);')
eq({ sa, sb }, { { { 10, 13 }, { 14, 16 } }, { { 10, 13 } } }, 'the words that changed on a line')

-- the words lit: whole names, no blanks at the ends, no bracket or comma alone, none on a line mostly new
local function told(text, spans)
  return vim.tbl_map(function(s)
    return text:sub(s[1] + 1, s[2])
  end, diff.tidy(text, spans))
end
eq(told('      at: { x: box.left },', { { 0, 9 } }), { 'at:' }, 'no indentation lit')
eq(told('  createOpenChat, useIt, more, names', { { 8, 12 }, { 16, 17 } }), { 'createOpenChat' }, 'a name whole, a comma alone not')
eq(told('import { a, type B } from "./somewhere/else"', { { 12, 16 }, { 17, 18 } }), { 'type B' }, 'two with a blank between, one')
eq(told('  flush,', { { 2, 7 } }), {}, 'most of a line: the line, no word of it')
eq(told(' *  keys, and more of it', { { 1, 8 } }), { 'keys' }, 'what opens a comment not lit')
eq(told(' * the same words', { { 0, 3 } }), {}, 'nor alone')
eq(told('  const area = w * h + rest;', { { 17, 18 } }), { '*' }, 'the same sign between two names is')
eq(told('  if (!open && other) return;', { { 6, 7 } }), { '!' }, 'a sign that changes what it says')

-- code that only moved left or right is unchanged, what changed around it is not
do
  local was = { 'on(', '  el,', '  () => {', '    first();', '    if (x) {', '      second();', '    }', '  }', ');', 'end' }
  local now = { 'on(el, () => {', '  first();', '  added();', '  if (x) {', '    second();', '  }', '});', 'end' }
  local got = vim.tbl_map(function(it)
    return it.kind .. ' ' .. vim.trim(it.kind == 'del' and was[it.a] or now[it.b])
  end, (diff.items(was, now)))
  eq(got, {
    'del on(',
    'del el,',
    'del () => {',
    'add on(el, () => {',
    'same first();',
    'add added();',
    'same if (x) {',
    'same second();',
    'del }',
    'same }',
    'del );',
    'add });',
    'same end',
  }, 'lines moved left are not of the change')
  eq(#diff.items({ '  a();' }, { 'a();' }), 2, 'unless that is all there is of it')
end

-- the same words broken into lines elsewhere are no change; the same words saying something else are
do
  local function changed_lines(was, now)
    table.insert(was, 'end')
    table.insert(now, 'other')
    return #diff.text_hunks(was, now)
  end
  local function same(was, now, what)
    -- the last line always changes, so that one hunk is left; a blank between keeps the two apart
    table.insert(was, '')
    table.insert(now, '')
    eq(changed_lines(was, now), 1, what)
  end
  local function other(was, now, what)
    table.insert(was, '')
    table.insert(now, '')
    eq(changed_lines(was, now), 2, what)
  end
  same({ 'const f = (x) => g(x);' }, { 'const f = (x) =>', '  g(x);' }, 'a line broken in two')
  same({ 'call(a, b);' }, { 'call(', '  a,', '  b,', ');' }, 'with the comma a formatter adds')
  same({ ' * one two three', ' * four' }, { ' * one two', ' * three four' }, "a comment's words over its lines")
  same({ '// one two' }, { '// one', '// two' }, 'either kind')
  other({ 'const f = (x) => g(x);' }, { 'const f = (x) =>', '  g(y);' }, 'a word changed as it was broken')
  other({ '// one two()' }, { '// one', 'two()' }, 'code let out of a comment')
  other({ 'return', 'x;' }, { 'return x;' }, 'a statement that ended with its line')
  other({ 'const s = `a b`;' }, { 'const s = `a', 'b`;' }, 'a line break in a template string')
  other({ "say('a  b');" }, { "say('a b');" }, 'blanks in a string, no line broken')
  other({ 'ab(c);' }, { 'a', 'b(c);' }, 'a name cut in two')
  local items = diff.items({ 'f(a, b);', '', 'x', 'was', 'y' }, { 'f(', 'a, b', ');', '', 'x', 'now', 'y' })
  eq({ items[6].kind, items[6].a, items[7].kind, items[7].b, #items }, { 'del', 4, 'add', 6, 8 }, 'a change after them at its own lines')
end

-- the hunks: a line changed, lines added, a line removed
local A = { 'a', 'b', 'c', 'd', 'e', 'f', 'g', 'h', 'i', 'j', 'k', 'l' }
local B = { 'a', 'B', 'c', 'd', 'e', 'f', 'g', 'h', 'i', 'j', 'k', 'l', 'm' }
local hs = diff.hunks(A, B)
eq(
  vim.tbl_map(function(h)
    return { h.a, h.na, h.b, h.nb }
  end, hs),
  { { 2, 1, 2, 1 }, { 13, 0, 13, 1 } },
  'the hunks between two versions'
)
eq(hs[1].add[2], { { 0, 1 } }, 'a changed line, its word lit')
local function shape(items)
  return vim.tbl_map(function(x)
    if x.kind == 'fold' then
      return 'fold ' .. x.n
    end
    return x.kind .. ' ' .. (x.kind == 'del' and x.a or x.b) .. (x.start and ' *' or '')
  end, items)
end
eq(shape(diff.layout(hs, #B, { fold = true })), {
  'same 1',
  'del 2 *',
  'add 2',
  'same 3',
  'same 4',
  'same 5',
  'fold 4',
  'same 10',
  'same 11',
  'same 12',
  'add 13 *',
}, 'changes only: three lines around each change, the rest folded')
eq(#diff.layout(hs, #B), 14, 'the whole file: every line, the removed one too')
local gone = diff.layout(diff.hunks({ 'x', 'y', 'z' }, { 'x', 'z' }), 2)
eq(shape(gone), { 'same 1', 'del 2 *', 'same 2' }, 'a removed line where it was')
eq(shape(diff.layout(diff.hunks({ 'x', 'y' }, {}), 0)), { 'del 1 *', 'del 2' }, 'all of it gone')
eq(shape(diff.layout(diff.hunks({}, { 'x' }), 1)), { 'add 1 *' }, 'all of it new')

-- with the diff on, the lines of the code shown that are lit: a changed
-- function's own; under a name no declaration of the file changed by (a
-- file's own body, an unchanged function), the file's, so that every line
-- the range marks is lit
local st = require 'seam.state'
code.virtual('problems.ts', 'problems.ts', lines(AFTER))
st.diff = true
st.changes = {
  root = st.root,
  range = { from = 'HEAD' },
  key = 'HEAD',
  files = { ['problems.ts'] = 'changed' },
  others = {},
  list = { 'problems.ts' },
  old = { ['problems.ts'] = lines(BEFORE) },
  decls = {},
}
local cd = require 'seam.codediff'
local function lit(name)
  local out = vim.tbl_keys(cd.diff_of('problems.ts', name).add)
  table.sort(out)
  return out
end
local marked = {}
for l, kind in pairs((cd.marks 'problems.ts')) do
  if kind ~= 'delete' then
    marked[#marked + 1] = l
  end
end
table.sort(marked)
eq(lit 'storageFailed', { 8, 9 }, 'the diff on a changed function: its own lines')
eq(lit(nil), marked, 'the diff on a file: every line the range marks')
eq(lit '', marked, "the diff under a name the file declares nothing by: the file's lines, not none")
eq(lit 'same', marked, "the diff on a function that did not change: the file's lines")
-- D: only the changes, the whole file with them lit, off; the old lines are not on it
local cv = require 'seam.views.changed'
st.diff, st.removed, st.whole = nil, nil, nil
local function presses(n)
  local states = {}
  for i = 1, n do
    cv.toggle()
    states[i] = { cv.on(), cv.whole(), cv.removed(), cv.says() }
  end
  return states
end
eq(presses(3), {
  { true, false, false, 'only the changes', 'whole file' },
  { true, true, false, 'whole file, changes lit', 'diff off' },
  { false, false, false, '', 'diff' },
}, 'D: what is shown, and what the next press does')
cv.toggle()
cv.show_removed(true)
eq({ cv.says() }, { 'only the changes + old lines', 'whole file' }, 'the old lines shown, said')
eq(presses(1), { { true, true, false, 'whole file, changes lit', 'diff off' } }, 'and gone with the next D')
cv.toggle()
st.screen = 'code'
eq(presses(2), { { true, false, false, 'diff on', 'diff off' }, { false, false, false, '', 'diff' } }, 'on the code screen, always whole: on or off')
st.screen = nil

-- the removed lines out: how many on the line after them, or on the last; nothing else there, as they are
local function kinds(items)
  return vim.tbl_map(function(it)
    return it.kind .. (it.gone and -it.gone or '') .. (it.start and ' start' or '')
  end, items)
end
local function it(kind, start)
  return { kind = kind, start = start, a = kind == 'del' and 1 or nil, b = 1 }
end
local function added(items, text)
  return cv.added(items, { text or 'gone();' }, 0)
end
local function many(n)
  local t = { it 'same', it('del', true) }
  for _ = 2, n do
    t[#t + 1] = it 'del'
  end
  t[#t + 1] = it 'same'
  return t
end
eq(
  kinds(added { it 'same', it('del', true), it 'del', it 'add', it 'same', it('del', true) }),
  { 'same', 'add-2 start', 'same', 'del start' },
  'removed lines with others in their place counted on the line after, those with none drawn'
)
eq(kinds(added(many(2), '}')), { 'same', 'same-2 start' }, 'but only brackets counted')
eq(kinds(added({ it 'same', it('del', true) }, '')), { 'same-1 start' }, 'at the end, on the last line')
eq(#added(many(8)), 10, 'a short block removed is all there')
eq(kinds(added(many(9))), { 'same', 'del start', 'del', 'del', 'cut', 'same' }, 'a long one its first lines')
eq(added(many(9))[5].n, 6, 'and how many more')
eq(kinds(added { it('add', true), it 'add' }), { 'add start', 'add' }, 'only added lines: as they were')
eq(kinds(added { it('del', true), it 'del' }), { 'del start', 'del' }, 'all of it removed: the lines there are')
st.diff, st.changes = nil, nil

-- git asked, the answer kept from the screens until its gate lets it land
do
  local repo = vim.fn.tempname()
  vim.fn.mkdir(repo, 'p')
  local function git(...)
    vim.system({ 'git', '-C', repo, '-c', 'user.name=t', '-c', 'user.email=t@t', ... }, { text = true }):wait()
  end
  git('init', '-q')
  vim.fn.writefile({ 'export const a = 1;' }, repo .. '/a.ts')
  git('add', '.')
  git('commit', '-q', '-m', 'a')
  vim.fn.writefile({ 'export const b = 1;' }, repo .. '/b.ts')
  st.root, st.range, st.changes = repo, nil, nil
  local landed, held, go = 0, nil, nil
  local function ask()
    held, go = nil, nil
    changes.ask(repo, function()
      landed = landed + 1
    end, function(C, land)
      held, go = C, land
    end)
    vim.wait(10000, function()
      return held ~= nil
    end, 10)
  end
  eq(changes.waiting(), nil, 'nothing asked: nothing waited on')
  ask()
  eq(held and held.files['b.ts'], 'new', 'git said, whole, to the gate: a file it does not track is new')
  eq(changes.get(), nil, 'and the answer is not shown until the gate lets it')
  eq(changes.waiting(), 'git is being asked', 'what is waited on meanwhile')
  held.held = 'indexing again'
  eq(changes.waiting(), 'indexing again', 'or what the gate holds it for')
  go()
  eq({ changes.get() == held, landed, changes.waiting() }, { true, 1, nil }, 'let through, it is the one shown')
  local first = held
  vim.fn.writefile({ 'export const c = 1;' }, repo .. '/c.ts')
  ask()
  eq({ changes.get() == first, changes.waiting() }, { true, nil }, 'asked again: what git said before stands until the new answer lands')
  local stale = go
  ask()
  stale()
  eq({ changes.get() == first, landed }, { true, 1 }, 'an answer asked again over never lands')
  go()
  eq({ changes.get() == held, held.files['c.ts'], landed }, { true, 'new', 2 }, 'the last one asked does')
  st.root, st.range, st.changes = nil, nil, nil
  vim.fn.delete(repo, 'rf')
end

io.stdout:write(('changes: %d checks, %d failures\n'):format(checks, #failures))
vim.cmd(#failures == 0 and 'qa!' or 'cquit 1')
