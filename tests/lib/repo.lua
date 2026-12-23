-- A small TypeScript repository of everything a file can be, for the checks that open seam:
-- calls across files and folders, types, tests; and a range with a file renamed and edited, one
-- gone, one binary, one empty, one with no newline at its end, CRLF, wide characters, a line of
-- thousands of columns, a path with spaces, a symlink, a submodule, a mode changed alone, a
-- language nothing parses; and two reviews, one of them naming code that is not there.
local M = {}

local BASE = {
  ['package.json'] = { '{ "name": "small", "dependencies": { "zod": "3" } }' },
  ['tsconfig.json'] = { '{ "compilerOptions": { "strict": true } }' },
  ['README.md'] = { '# Small', '', 'A repo to drive seam on.' },
  ['src/store.ts'] = {
    "import { z } from 'zod';",
    "import type { Card, Deck } from './types';",
    '',
    'const cards = new Map<string, Card>();',
    '',
    '/** Save a card.',
    ' * Twice is once. */',
    'export function save(card: Card): Card {',
    '  const seen = find(card.id);',
    '  if (seen) {',
    '    return seen;',
    '  }',
    '  cards.set(card.id, card);',
    '  return card;',
    '}',
    '',
    'export function find(id: string): Card | undefined {',
    '  return cards.get(id);',
    '}',
    '',
    'export function drop(id: string): void {',
    '  cards.delete(id);',
    '}',
    '',
    'export const all = (deck: Deck): Card[] =>',
    '  deck.cards.map((id) => find(id)).filter((c): c is Card => c !== undefined);',
    '',
    'export const schema = z.object({ id: z.string() });',
  },
  ['src/types.ts'] = {
    'export interface Card {',
    '  id: string;',
    '  front: string;',
    '  due?: number;',
    '}',
    '',
    'export type Deck = { name: string; cards: string[] };',
    '',
    "export type State = { state: 'idle' } | { state: 'running'; at: number };",
  },
  ['src/review/grade.ts'] = {
    "import { find, save } from '../store';",
    "import type { Card, State } from '../types';",
    '',
    'export function grade(id: string, good: boolean): Card {',
    '  const card = find(id);',
    '  if (!card) {',
    "    throw new Error('no card');",
    '  }',
    '  return save({ ...card, due: good ? later(card) : 0 });',
    '}',
    '',
    'function later(card: Card): number {',
    '  return (card.due ?? 0) + 1;',
    '}',
    '',
    'export class Session {',
    "  state: State = { state: 'idle' };",
    '  start(): void {',
    "    this.state = { state: 'running', at: later({ id: '', front: '' }) };",
    '  }',
    '}',
  },
  ['src/review/Screen.tsx'] = {
    "import { all } from '../store';",
    "import type { Deck } from '../types';",
    "import { grade } from './grade';",
    '',
    'export const Screen = ({ deck }: { deck: Deck }) => {',
    '  const press = (id: string) => grade(id, true);',
    '  return (',
    '    <ul>',
    '      {all(deck).map((c) => (',
    '        <li key={c.id} onClick={() => press(c.id)}>',
    '          {c.front}',
    '        </li>',
    '      ))}',
    '    </ul>',
    '  );',
    '};',
  },
  ['src/review/grade.test.ts'] = {
    "import { describe, expect, it } from 'vitest';",
    "import { save } from '../store';",
    "import { grade } from './grade';",
    '',
    "describe('grade', () => {",
    "  it('moves a card', () => {",
    "    save({ id: 'a', front: 'A' });",
    "    expect(grade('a', true).due).toBe(1);",
    '  });',
    "  it('has none', () => {",
    "    expect(() => grade('b', true)).toThrow();",
    '  });',
    '});',
  },
  ['src/old name.ts'] = {
    "import { drop } from './store';",
    '',
    'export function clear(ids: string[]): void {',
    '  for (const id of ids) {',
    '    drop(id);',
    '  }',
    '}',
    '',
    'export function clearOne(id: string): void {',
    '  clear([id]);',
    '}',
  },
  ['src/gone.ts'] = { "import { drop } from './store';", '', 'export function gone(): void {', "  drop('x');", '}' },
  ['src/wide.ts'] = {
    'export const 名前 = "日本語のとても長い文字列 🎴🎴 e\204\129";',
    'export function größe(ß: number): number {',
    '  return ß * 2; // ✓ ½',
    '}',
  },
  ['src/とても長い名前のファイル、まだまだ続くよ、どこまでも.ts'] = {
    "import { find } from './store';",
    '',
    'export function とても長い名前の関数まだまだ続くよどこまでも(): void {',
    "  find('a');",
    '}',
  },
  ['src/crlf.ts'] = { 'export function win(): number {\r', '  return 1;\r', '}\r' },
  ['src/long.ts'] = {
    'export const long = [' .. ('"0123456789", '):rep(400) .. '];',
    'export const longer = (a: number): number => a' .. (' + long.length'):rep(60) .. ';',
  },
  ['src/noeol.ts'] = { 'export const noeol = 1;', 'export const last = noeol;' },
  ['src/empty.ts'] = {},
  ['docs/notes.xyz'] = { 'one', 'two', 'three' },
  ['tools/run.sh'] = { '#!/bin/sh', 'echo run' },
}

local function write(dir, path, lines, bare)
  vim.fn.mkdir(vim.fs.dirname(dir .. '/' .. path), 'p')
  local f = assert(io.open(dir .. '/' .. path, 'wb'))
  f:write(table.concat(lines, '\n') .. ((bare or #lines == 0) and '' or '\n'))
  f:close()
end
M.write = write

--- git in the repository, its answer; as nobody, at a time that is always the same.
---@param dir string
---@param ... string
---@return string
function M.git(dir, ...)
  local r = vim
    .system({ 'git', '-C', dir, '-c', 'user.name=t', '-c', 'user.email=t@t', '-c', 'commit.gpgsign=false', ... }, {
      text = true,
      env = {
        GIT_CONFIG_GLOBAL = '/dev/null',
        GIT_CONFIG_NOSYSTEM = '1',
        GIT_AUTHOR_DATE = '2026-01-02T03:04:05Z',
        GIT_COMMITTER_DATE = '2026-01-02T03:04:05Z',
      },
    })
    :wait()
  if r.code ~= 0 then
    error('git ' .. table.concat({ ... }, ' ') .. ': ' .. (r.stderr or ''))
  end
  return vim.trim(r.stdout or '')
end

local function edited(path, edits)
  local out = vim.deepcopy(BASE[path])
  for i, l in pairs(edits) do
    out[i] = l
  end
  return out
end

local function reviews(dir, from)
  local function chunk(file, s, e, label, notes)
    return { file = file, lines = { s, e }, label = label, summary = 'What `save()` is *for*.', notes = notes }
  end
  local store =
    chunk('src/store.ts', 8, 15, 'save()', { { line = 9, lines = { 9, 12 }, text = 'Asks `find()` first.' }, { line = 13, text = 'Then keeps it.' } })
  local r = {
    title = 'Cards are kept once',
    status = 'open',
    diff = { from = from },
    sections = {
      {
        id = 'intro',
        title = 'What this is',
        body = '# Head\n\nSome **prose** on `save()` and `src/types.ts:7`.\n\n```ts\nconst a = 1\n```\n\n- one\n- two',
        groups = {},
      },
      {
        id = 'store',
        title = 'The store',
        groups = {
          {
            id = 'keep',
            title = 'A card is kept once',
            body = 'It is `find` that says so.\n\n```\nsave(a) → a\n```',
            files = { 'src/store.ts', 'src/gone.ts', 'src/new name.ts', 'docs/pic.png', 'src/never.ts' },
          },
          {
            id = 'chunks',
            title = 'The older way',
            body = 'In chunks.',
            chunks = { store, chunk('src/review/grade.ts', 4, 900, 'grade()', {}), chunk('src/never.ts', 1, 3, 'nothing', {}) },
          },
          { id = 'words', title = 'Words alone', body = 'Only words.', chunks = {} },
        },
      },
      {
        id = 'ask',
        title = 'You grade a card',
        body = 'It moves.',
        data = {
          {
            id = 's',
            name = 'State',
            what = 'Is it on?',
            file = 'src/types.ts',
            at = 'State',
            moments = { { name = 'idle', value = "{ state: 'idle' }" }, { name = 'running', value = "{ state: 'running', at: 1 }", note = 'Once started.' } },
          },
        },
        groups = {
          {
            id = 'steps',
            title = 'From press to due',
            steps = {
              {
                title = 'It is graded',
                file = 'src/review/grade.ts',
                at = 'grade',
                runs = 'in the browser',
                body = 'By `grade`.',
                changes = { { data = 's', to = 'running' } },
                names = { card = 'the card' },
                notes = { { on = 'find(id)', text = 'may be none' }, { on = 'if (!card)', to = '}', text = 'said' } },
              },
              { title = 'It is not there', file = 'src/review/grade.ts', at = 'nowhere', changes = { { data = 'none', to = 'x' } } },
            },
          },
        },
      },
    },
    threads = {
      {
        id = 1,
        status = 'open',
        label = 'question',
        title = 'Why twice?',
        file = 'src/store.ts',
        lines = { 9, 10 },
        from = 'const seen = find(card.id);',
        to = 'if (seen) {',
        messages = {
          { author = 'you', text = 'Why twice?' },
          { author = 'agent', text = 'Because `find()`.\n\n## Example\n\n```ts\nsave(a)\n```\n\n## The fix\n\n```diff\n-a\n+b\n```', chunks = { store } },
        },
      },
      {
        id = 2,
        status = 'open',
        label = 'bug',
        file = 'src/store.ts',
        lines = { 70, 80 },
        from = 'code that is gone',
        messages = { { author = 'you', text = 'Gone?' } },
      },
      { id = 3, status = 'open', label = 'note', messages = { { author = 'agent', text = 'A general one, 日本語.' } } },
      {
        id = 5,
        status = 'resolved',
        label = 'flaw',
        file = 'src/gone.ts',
        lines = { 3, 5 },
        messages = { { author = 'you', text = 'Drop it.' }, { author = 'agent', text = 'Dropped.' } },
      },
    },
  }
  write(dir, '.reviews/kept.json', { vim.json.encode(r) })
  write(dir, '.reviews/broken.json', { '{ "title": "Broken", "sections": [' })
end

-- a review of a branch commit by commit: a section each, whose range is that commit's. The third
-- changes what the first two did, so no commit but the last has the lines that are on disk
local function commits(dir)
  local function commit(text)
    M.git(dir, 'add', 'src')
    M.git(dir, 'commit', '-qm', text)
    return M.git(dir, 'rev-parse', 'HEAD')
  end
  local store = vim.deepcopy(BASE['src/store.ts'])
  local from = M.git(dir, 'rev-parse', 'HEAD')
  vim.list_extend(store, { '', 'export function has(id: string): boolean {', '  return find(id) !== undefined;', '}' })
  write(dir, 'src/store.ts', store)
  local one = commit 'Ask for a card'
  store[13] = '  cards.set(card.id, { ...card });'
  write(dir, 'src/store.ts', store)
  write(dir, 'src/brief.ts', { "import { has } from './store';", '', 'export const brief = (id: string) => has(id);' })
  local two = commit 'Keep a copy'
  store[13] = '  cards.set(card.id, structuredClone(card));'
  for i, l in ipairs { '// The cards there are.', '// Kept in memory.', '' } do
    table.insert(store, i, l)
  end
  store[#store - 2] = 'export function holds(id: string): boolean {'
  write(dir, 'src/store.ts', store)
  os.remove(dir .. '/src/brief.ts')
  local three = commit 'Clone it instead'
  local function group(id, title, files)
    return { id = id, title = title, body = 'Why.', files = files }
  end
  local review = {
    title = 'Commit by commit',
    status = 'open',
    diff = { from = from },
    sections = {
      { id = 'one', title = 'Ask for a card', diff = { from = from, to = one }, groups = { group('one-a', 'You can ask', { 'src/store.ts' }) } },
      {
        id = 'two',
        title = 'Keep a copy',
        diff = { from = one, to = two },
        groups = {
          group('two-a', 'A copy is kept', { 'src/store.ts', 'src/brief.ts' }),
          {
            id = 'two-b',
            title = 'How it is kept',
            steps = { { title = 'It is copied', file = 'src/store.ts', at = 'save', notes = { { on = '{ ...card }', text = 'a shallow one' } } } },
          },
        },
      },
      {
        id = 'three',
        title = 'Clone it instead',
        diff = { from = two, to = three },
        groups = { group('three-a', 'All of it is copied', { 'src/store.ts', 'src/brief.ts' }) },
      },
    },
    threads = {
      {
        id = 1,
        status = 'open',
        label = 'question',
        title = 'Is a shallow copy enough?',
        file = 'src/store.ts',
        lines = { 13, 13 },
        from = 'cards.set(card.id, { ...card });',
        section = 'two',
        messages = { { author = 'agent', text = 'Is it?' } },
      },
      {
        id = 2,
        status = 'open',
        label = 'question',
        title = 'Is find enough?',
        file = 'src/store.ts',
        lines = { 17, 17 },
        from = 'export function find(id: string): Card | undefined {',
        section = 'one',
        messages = { { author = 'agent', text = 'Is it?' } },
      },
    },
  }
  write(dir, '.reviews/commits.json', { vim.json.encode(review) })
end

--- The repository made at `dir`, two commits and the working tree edited.
--- `kind`: 'none' has nothing committed, 'one' a single commit and nothing changed, 'merge' is
--- stopped in the middle of a merge, 'detached' has no branch, 'commits' has three more commits, nothing
--- changed since, and a review of them one by one; else as above.
---@param dir string
---@param kind? 'none'|'one'|'merge'|'detached'|'commits'
function M.make(dir, kind)
  vim.fn.mkdir(dir, 'p')
  M.git(dir, 'init', '-q', '-b', 'main')
  for path, lines in pairs(BASE) do
    write(dir, path, lines, path == 'src/noeol.ts')
  end
  write(dir, 'docs/pic.png', { '\137PNG\r\n\26\n\0\0\0\1' })
  vim.uv.fs_symlink('store.ts', dir .. '/src/link.ts')
  if kind == 'none' then
    return
  end
  M.git(dir, 'add', '-A')
  M.git(dir, 'update-index', '--add', '--cacheinfo', '160000,' .. ('1'):rep(40) .. ',vendor/sub')
  vim.fn.mkdir(dir .. '/vendor/sub', 'p')
  M.git(dir, 'commit', '-qm', 'the first')
  if kind == 'one' then
    return
  end
  M.git(dir, 'branch', 'left')
  write(dir, 'src/later.ts', { 'export const later = 2;' })
  M.git(dir, 'add', 'src/later.ts')
  M.git(dir, 'commit', '-qm', 'the second')
  if kind == 'commits' then
    return commits(dir)
  elseif kind == 'merge' then
    M.git(dir, 'checkout', '-q', 'left')
    write(dir, 'src/store.ts', edited('src/store.ts', { [13] = '  cards.set(card.id, { ...card });' }))
    M.git(dir, 'commit', '-qam', 'theirs')
    M.git(dir, 'checkout', '-q', 'main')
    write(dir, 'src/store.ts', edited('src/store.ts', { [13] = '  cards.set(card.id, structuredClone(card));' }))
    M.git(dir, 'commit', '-qam', 'ours')
    pcall(M.git, dir, 'merge', 'left')
    return
  elseif kind == 'detached' then
    M.git(dir, 'checkout', '-q', '--detach')
  end
  local store = edited('src/store.ts', { [13] = '  cards.set(card.id, { ...card });' })
  table.insert(store, 20, 'export function has(id: string): boolean {\n  return find(id) !== undefined;\n}\n')
  write(dir, 'src/store.ts', store)
  write(dir, 'src/types.ts', edited('src/types.ts', { [4] = '  due: number;' }))
  os.remove(dir .. '/src/gone.ts')
  M.git(dir, 'mv', 'src/old name.ts', 'src/new name.ts')
  write(dir, 'src/new name.ts', edited('src/old name.ts', { [5] = '    drop(id.trim());' }))
  write(dir, 'src/wide.ts', edited('src/wide.ts', { [3] = '  return ß * 3; // ✓ ½ 日本' }))
  local far = 'src/とても長い名前のファイル、まだまだ続くよ、どこまでも.ts'
  write(dir, far, edited(far, { [4] = "  find('b');" }))
  write(dir, 'src/crlf.ts', edited('src/crlf.ts', { [2] = '  return 2;\r' }))
  write(dir, 'src/long.ts', edited('src/long.ts', { [2] = BASE['src/long.ts'][2] .. ' // changed' }))
  write(dir, 'src/noeol.ts', { 'export const noeol = 1;', 'export const last = noeol + 1;' }, true)
  write(dir, 'src/empty.ts', { 'export const full = 1;' })
  write(dir, 'src/emptied.ts', {})
  write(dir, 'src/later.ts', {})
  write(dir, 'docs/notes.xyz', { 'one', '2', 'three', 'four' })
  write(dir, 'docs/pic.png', { '\137PNG\r\n\26\n\0\0\0\2' })
  write(dir, 'src/review/grade.test.ts', edited('src/review/grade.test.ts', { [8] = "    expect(grade('a', true).due).toBe(2);" }))
  vim.uv.fs_chmod(dir .. '/tools/run.sh', 493)
  vim.uv.fs_unlink(dir .. '/src/link.ts')
  vim.uv.fs_symlink('types.ts', dir .. '/src/link.ts')
  M.git(dir, 'update-index', '--cacheinfo', '160000,' .. ('2'):rep(40) .. ',vendor/sub')
  reviews(dir, M.git(dir, 'rev-parse', 'HEAD'))
end

return M
