-- A review's file with two writers, seam and an agent: what the agent wrote to it while seam
-- had it open is still there after seam's next edit, whichever edit; and seam shows it.
--   nvim -l tests/review.lua
-- Exits 0 when nothing failed.
local root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h')
vim.opt.runtimepath:prepend(root)
local rdoc = require 'seam.review.doc'

local failures, checks = {}, 0
local function expect(ok, what, got)
  checks = checks + 1
  if not ok then
    failures[#failures + 1] = what .. (got ~= nil and ('  (got ' .. vim.inspect(got):gsub('%s+', ' ') .. ')') or '')
    io.stdout:write('FAIL ' .. failures[#failures] .. '\n')
  end
end
local function eq(got, want, what)
  expect(vim.deep_equal(got, want), what .. ': want ' .. vim.inspect(want):gsub('%s+', ' '), got)
end

local dir = vim.fn.tempname()
vim.fn.mkdir(dir .. '/.reviews', 'p')
local path = dir .. '/.reviews/r.json'

local function write(data)
  vim.fn.writefile({ vim.json.encode(data) }, path)
end
local function on_disk()
  return vim.json.decode(table.concat(vim.fn.readfile(path), '\n'))
end
-- every message in the file, as `thread: author text`
local function said()
  local out = {}
  for _, t in ipairs(on_disk().threads or {}) do
    for _, m in ipairs(t.messages or {}) do
      out[#out + 1] = ('%d: %s %s'):format(t.id, m.author, m.text)
    end
  end
  return out
end
-- the agent answers thread `id`, or starts one, straight in the file
local function agent(id, text)
  local data = on_disk()
  for _, t in ipairs(data.threads) do
    if t.id == id then
      t.messages[#t.messages + 1] = { author = 'agent', text = text }
      write(data)
      return
    end
  end
  data.threads[#data.threads + 1] = { id = id, status = 'open', label = 'note', messages = { { author = 'agent', text = text } } }
  write(data)
end
local function fresh()
  write {
    title = 'A review',
    status = 'open',
    sections = {},
    threads = { { id = 1, status = 'open', label = 'question', messages = { { author = 'you', text = 'why?' } } } },
  }
  return assert(rdoc.load(path))
end

local doc = fresh()
agent(1, 'because')
rdoc.reply_thread(doc, 1, 'thanks')
eq(said(), { '1: you why?', '1: agent because', '1: you thanks' }, 'a reply after the agent answered keeps the answer')

doc = fresh()
agent(2, 'a thread of its own')
local t = rdoc.add_thread(doc, {}, 'a new one')
eq(said(), { '1: you why?', '2: agent a thread of its own', t.id .. ': you a new one' }, "a new thread after the agent's keeps the agent's")
expect(t.id ~= 2, "a new thread does not take the id of the agent's", t.id)

doc = fresh()
agent(1, 'because')
rdoc.set_label(doc, 1, 'flaw')
eq(said(), { '1: you why?', '1: agent because' }, 'a label changed after the agent answered keeps the answer')
eq(on_disk().threads[1].label, 'flaw', 'and the label is the new one')

doc = fresh()
agent(1, 'because')
rdoc.toggle_resolve(doc, 1)
eq(said(), { '1: you why?', '1: agent because' }, 'a thread accepted after the agent answered keeps the answer')

doc = fresh()
agent(1, 'because')
rdoc.edit_message(doc, 1, 1, 'why, really?')
eq(said(), { '1: you why, really?', '1: agent because' }, 'a message edited after the agent answered keeps the answer')

doc = fresh()
agent(1, 'because')
rdoc.toggle_status(doc)
eq(said(), { '1: you why?', '1: agent because' }, 'a review closed after the agent answered keeps the answer')

doc = fresh()
expect(rdoc.sync(doc) == false, 'a file nobody else wrote is not read again')
agent(1, 'because')
expect(rdoc.sync(doc) == true, 'a file the agent wrote is read again')
eq(#doc.threads[1].messages, 2, 'and seam then holds what the agent wrote')
rdoc.reply_thread(doc, 1, 'ok')
expect(rdoc.sync(doc) == false, "seam's own write is not taken for someone else's")

doc = fresh()
vim.fn.writefile({ '{ "title": "A review", "threads": [ half of an answer' }, path)
local notify, told = vim.notify, nil
vim.notify = function(text)
  told = text
end
rdoc.reply_thread(doc, 1, 'ok')
vim.notify = notify
expect(told and told:find('r.json.unread', 1, true), 'you are told where a file that cannot be read went', told)
eq(said(), { '1: you why?', '1: you ok' }, 'a reply over a file that cannot be read is saved')
eq(vim.fn.readfile(path .. '.unread'), { '{ "title": "A review", "threads": [ half of an answer' }, "and the agent's words are kept beside it")

-- seam's pane beside a thread read full-screen: the thread read on the left is one line in it
do
  local st = require 'seam.state'
  local folds = require 'seam.review.folds'
  local was = { st.review, st.screen, st.rwin }
  st.review = { level = 'thread', thread_id = 7, folded = { [3] = true } }
  st.screen, st.rwin = 'review', { mode = 'full' }
  eq(folds.opts().folded[7], nil, 'a thread read full-screen is not folded for that')
  st.rwin = { mode = 'side' }
  eq(folds.opts().folded[7], true, 'with the pane beside it, the thread read is folded in the pane')
  eq(folds.opts().folded[3], true, 'and a thread folded by hand stays folded')
  eq(st.review.folded[7], nil, 'without the fold being kept')
  st.review.level = 'overview'
  eq(folds.opts().folded[7], nil, 'and only while a thread is read')
  st.review, st.screen, st.rwin = was[1], was[2], was[3]
end

-- what a review says of the code: a mark by each line number, the note beside the code once
-- the cursor rests on its line, none of its words among the code's rows
do
  local api = vim.api
  local st = require 'seam.state'
  local code = require 'seam.code'
  local draw = require 'seam.draw'
  local rdraw = require 'seam.review.draw'
  local said = require 'seam.review.said'
  local beside = require 'seam.review.beside'
  local was = { st.review, st.screen, st.root, code.root, st.models, st.cur, beside.PAUSE }
  local src = { 'one', 'two', 'three', 'four', 'five', 'six', 'seven', 'eight', 'nine' }
  vim.fn.writefile(src, dir .. '/a.ts')
  st.root, code.root = dir, dir
  code.reset()
  -- the index has a function on lines 3 to 8; the chunk's label names none
  st.models, st.cur = { t = { graph = { nodes = { f = { id = 'f', name = 'f', kind = 'function', path = 'a.ts', line = 3, end_line = 8 } } } } }, 't'
  local chunk = {
    file = 'a.ts',
    lines = { 2, 9 },
    label = 'another name',
    notes = { { line = 2, text = 'a short note' }, { line = 5, lines = { 5, 7 }, text = 'a note on a range' } },
  }
  local doc = {
    sections = { { id = 's1', groups = { { id = 'g1', title = 'Why it changed', body = 'The body of the group.', chunks = { chunk } } } } },
    threads = {},
  }
  st.review = { doc = doc, folded = {}, all_open = true }
  st.screen = 'tree'

  local list = said.of_file(doc, 'a.ts', { 1, 9 })
  eq(
    vim.tbl_map(function(it)
      return ('%s %d-%d'):format(it.kind, it.s, it.e)
    end, list),
    { 'note 2-2', 'prose 3-3', 'note 5-7' },
    "each note on its lines, the prose on the first line of the function the index puts the chunk's lines in"
  )

  -- a function with a doc comment: its prose said of its head, from the comment to its name
  vim.fn.writefile({ '/**', ' * f, said of', ' */', 'function f() {', '  return 1', '}' }, dir .. '/b.ts')
  st.models.t.graph = { nodes = { f = { id = 'f', name = 'f', kind = 'function', path = 'b.ts', line = 4, end_line = 6 } } }
  local head = said.of_file({ sections = { { groups = { { title = 'T', body = 'B', chunks = { { file = 'b.ts', lines = { 4, 6 } } } } } } } }, 'b.ts')
  eq({ head[1].s, head[1].e, head[1].at }, { 1, 4, 4 }, "a function's prose is said of its doc comment and its first line, marked there")
  st.models.t.graph = { nodes = { f = { id = 'f', name = 'f', kind = 'function', path = 'a.ts', line = 3, end_line = 8 } } }

  local function drawn(with)
    local out = {}
    for l, text in ipairs(src) do
      out[#out + 1] = draw.row({ kind = 'code', lnum = l }):add((' %3d  '):format(l), 'SeamGutter'):add(text, 'SeamText')
    end
    rdraw.splice_code_rows(out, 1, 'a.ts', doc, { said = with, all_open = true, folded = {}, range = { 1, 9 } })
    return out
  end
  local buf = draw.scratch 'code'
  local out = drawn(list)
  eq(#out, #src, 'what is said adds no row to the code')
  draw.put(buf, out)
  api.nvim_win_set_buf(0, buf)
  vim.cmd 'redraw'
  local function screen_line(r)
    local s = {}
    for c = 1, 20 do
      s[#s + 1] = vim.fn.screenstring(r, c)
    end
    return vim.trim(table.concat(s), nil)
  end
  local shown = {}
  for r = 1, #src do
    shown[r] = screen_line(r)
  end
  eq(
    shown,
    { '1  one', '2• two', '3¶ three', '4  four', '5╭ five', '6│ six', '7╰ seven', '8  eight', '9  nine' },
    'a mark right of each number said of, a bracket down a range, the text left as it is'
  )
  for r = 1, #src do
    expect(api.nvim_buf_get_lines(buf, r - 1, r, false)[1]:find('note', 1, true) == nil, "no note's words on a code row", r)
  end

  -- the cursor rests on a marked line: the note beside the code; moved off, gone
  beside.PAUSE = 0
  local win = api.nvim_get_current_win()
  api.nvim_win_set_cursor(win, { 2, 0 })
  beside.moved(buf)
  local b = beside.shown()
  expect(b ~= nil and vim.trim(b.lines[1]) == 'a short note', 'the note shows beside its line', b and b.lines)
  expect(b and b.config.col > 10, 'right of the code, never over it', b and b.config)
  api.nvim_win_set_cursor(win, { 4, 0 })
  beside.moved(buf)
  eq(beside.shown(), nil, 'and goes as the cursor leaves the line')
  api.nvim_win_set_cursor(win, { 6, 0 })
  beside.moved(buf)
  b = beside.shown()
  expect(b ~= nil and vim.trim(b.lines[1]) == 'a note on a range', 'a range note shows anywhere in its lines', b and b.lines)
  local held = beside.shown()
  api.nvim_win_set_cursor(win, { 7, 0 })
  beside.moved(buf)
  expect(beside.shown() and beside.shown().row == held.row, 'and stays as the cursor moves inside them')
  api.nvim_win_set_cursor(win, { 3, 0 })
  beside.moved(buf)
  b = beside.shown()
  expect(b ~= nil and table.concat(b.lines, '\n'):find('Why it changed', 1, true) ~= nil, "the prose shows on the function's first line", b and b.lines)

  -- a held key: what the cursor passes is not shown
  beside.PAUSE = 250
  api.nvim_win_set_cursor(win, { 1, 0 })
  beside.moved(buf)
  api.nvim_win_set_cursor(win, { 2, 0 })
  beside.moved(buf)
  eq(beside.shown(), nil, 'nothing shown before the cursor rests')
  vim.wait(400, function()
    return beside.shown() ~= nil
  end)
  expect(beside.shown() ~= nil, 'shown once it has rested')
  beside.PAUSE = 0

  -- ]n [n: from one marked place to the next, shown at once; nothing past the ends
  api.nvim_win_set_cursor(win, { 1, 0 })
  eq(said.stops(buf), { 2, 3, 5 }, 'the places ]n stops at, a range at its first line')
  local at = {}
  for _ = 1, 4 do
    beside.step(1)
    at[#at + 1] = api.nvim_win_get_cursor(win)[1]
  end
  eq(at, { 2, 3, 5, 5 }, ']n goes to each in turn and stops at the last')
  expect(beside.shown() and vim.trim(beside.shown().lines[1]) == 'a note on a range', 'showing its note')
  beside.step(-1)
  eq(api.nvim_win_get_cursor(win)[1], 3, '[n goes back')

  -- zn: no marks, the code alone
  beside.hide()
  out = drawn {}
  draw.put(buf, out)
  vim.cmd 'redraw'
  eq(screen_line(2), '2  two', 'without what is said, no mark')
  eq(said.stops(buf), {}, 'and nowhere for ]n to go')

  -- a chunk on Changes: its notes, sorted, as marks whether or not `s` shows its words
  eq(
    vim.tbl_map(function(it)
      return ('%d-%d'):format(it.s, it.e)
    end, said.of_chunk(chunk)),
    { '2-2', '5-7' },
    "a chunk's notes, a range's lines from `lines`"
  )
  local keep = {}
  said.keep(said.of_chunk(chunk), keep)
  local kept = vim.tbl_keys(keep)
  table.sort(kept)
  eq(kept, { 2, 5, 6, 7 }, 'the lines its diff keeps, so a bracket is drawn whole')

  api.nvim_win_set_buf(0, api.nvim_create_buf(true, false))
  st.review, st.screen, st.root, code.root, st.models, st.cur, beside.PAUSE = was[1], was[2], was[3], was[4], was[5], was[6], was[7]
  code.reset()
end

-- a group that lists files in place of chunks: each file a member with no lines of its own,
-- shown as its whole diff; the list a group's title over its members; a group's own row its
-- words, then its members; a review of chunks as it was, in the same list
do
  local api = vim.api
  local st = require 'seam.state'
  local code = require 'seam.code'
  local draw = require 'seam.draw'
  local active = require 'seam.review.active'
  local folds = require 'seam.review.folds'
  local lists = require 'seam.review.lists'
  local panes = require 'seam.review.panes'
  local said = require 'seam.review.said'
  local stops = require 'seam.review.stops'
  local was = { st.review, st.screen, st.root, code.root, st.models, st.cur, st.rwin, st.rbuf }

  -- a repository of its own, so that git says what each file was
  local repo = dir .. '/repo'
  vim.fn.mkdir(repo .. '/src/app/lib', 'p')
  vim.fn.mkdir(repo .. '/.reviews', 'p')
  local function put(rel, lines)
    vim.fn.writefile(lines, repo .. '/' .. rel)
  end
  local function git(...)
    local r = vim.system({ 'git', '-C', repo, '-c', 'user.name=t', '-c', 'user.email=t@t', ... }, { text = true }):wait()
    return r.stdout or ''
  end
  local a_ts = {}
  for i = 1, 20 do
    a_ts[i] = 'line ' .. i
  end
  put('src/app/lib/a.ts', a_ts)
  put('src/app/old.ts', { 'gone 1', 'gone 2', 'gone 3' })
  git('init', '-q')
  git('add', '-A')
  git('commit', '-qm', 'base')
  a_ts[12], a_ts[21] = 'TWELVE', 'line 21'
  put('src/app/lib/a.ts', a_ts)
  put('src/app/new.ts', { 'new 1', 'new 2' })
  vim.fn.delete(repo .. '/src/app/old.ts')
  -- what git counts for a file, as the tree counts it
  local function numstat(rel)
    local a, d = git('diff', '--numstat', '--histogram', 'HEAD', '--', rel):match '^(%d+)%s+(%d+)'
    return { tonumber(a), tonumber(d) }
  end

  local long = 'A long title of a group that lists its files and is wrapped onto a second row'
  local body = 'Said of the files.\n\n```ts\nexample()\n```'
  local rpath = repo .. '/.reviews/files.json'
  vim.fn.writefile({
    vim.json.encode {
      title = 'Files',
      sections = {
        { id = 'intro', title = 'Intro', body = 'Prose.' },
        {
          id = 's1',
          title = 'A goal',
          groups = {
            { id = 'why', title = 'Why', body = 'Prose of a group.' },
            { id = 'listed', title = long, body = body, files = { 'src/app/lib/a.ts', 'src/app/old.ts' } },
            {
              id = 'mixed',
              title = 'Mixed',
              body = 'Both.',
              chunks = { { file = 'src/app/lib/a.ts', lines = { 11, 13 }, label = 'twelve()', summary = 'Of the chunk.' } },
              files = { 'src/app/lib/a.ts', 'src/app/new.ts' },
            },
          },
        },
      },
      threads = { { id = 1, status = 'open', label = 'note', file = 'src/app/new.ts', lines = { 2, 2 }, messages = { { author = 'agent', text = 'see' } } } },
    },
  }, rpath)

  st.root, code.root = repo, repo
  code.reset()
  rdoc.reset_cache()
  st.models, st.cur = { t = { graph = { nodes = {} }, pkgcache = {}, pkgsorted = {} } }, 't'
  local doc = assert(rdoc.load(rpath))
  local sec = doc.sections[2]
  local listed, mixed = sec.groups[2], sec.groups[3]

  -- loading
  local function members(grp)
    return vim.tbl_map(function(c)
      return c.file .. (c.lines and (':' .. c.lines[1] .. '-' .. c.lines[2]) or '')
    end, grp.chunks)
  end
  eq(members(listed), { 'src/app/lib/a.ts', 'src/app/old.ts' }, "a group's files are its members, each a chunk with no lines")
  expect(rdoc.whole(listed.chunks[1]) and listed.chunks[1].label == nil, 'a file member is the whole file, with no label')
  eq(members(mixed), { 'src/app/lib/a.ts:11-13', 'src/app/new.ts' }, 'chunks and files: the chunks, then each file no chunk of the group names')
  expect(rdoc.is_prose_group(sec.groups[1]) and not rdoc.is_prose_group(listed), 'a group of files is not prose; one with neither is')
  eq(rdoc.members_text(mixed.chunks), '1 chunk · 2 files', 'members counted as what they are')

  -- what git says of a whole file
  eq({ rdoc.chunk_stats(repo, doc, listed.chunks[1]) }, numstat 'src/app/lib/a.ts', "a file member's + and - are git's for the file")
  eq({ rdoc.chunk_stats(repo, doc, listed.chunks[2]) }, { 0, 3 }, 'a file the range deleted: all of it removed')
  eq({ rdoc.chunk_stats(repo, doc, mixed.chunks[2]) }, { 2, 0 }, 'a new file: all of it added')
  eq(rdoc.first_change(repo, doc, { file = 'src/app/lib/a.ts' }), 12, 'the first line of a file the range changed')
  eq(rdoc.unread(repo, doc, { file = 'src/app/old.ts' }), 'deleted', 'a file the range deleted is known as deleted')
  eq(rdoc.unread(repo, doc, { file = 'src/app/new.ts' }), nil, 'a file that is there has code to open')
  eq(rdoc.unread(repo, doc, { file = 'src/app/nope.ts' }), 'not found', 'a path at neither end of the range is not found, not deleted')
  eq(rdoc.unread(repo, doc, { file = 'src/app' }), 'a folder', 'a folder is no file')
  eq(#rdoc.chunk_items(repo, doc, { file = 'src/app/nope.ts' }, false), 0, 'a path not found has no lines')
  eq(#rdoc.chunk_items(repo, doc, { file = 'src/app' }, false), 0, 'a folder has no lines')
  local folded = rdoc.chunk_items(repo, doc, listed.chunks[1], false)
  local every = rdoc.chunk_items(repo, doc, listed.chunks[1], true)
  expect(
    folded[1].kind == 'fold' and #every > #folded and every[1].kind == 'same',
    "a file member is its file's diff, unchanged runs folded; D every line",
    folded[1]
  )
  eq(rdoc.move_counts(rdoc.section_threads(doc, sec)).you, 1, 'a thread in a listed file is one of its section')
  eq(rdoc.section_of_thread(doc, doc.threads[1]), 2, 'and the section is found from the thread')
  eq(#rdoc.chunk_threads(doc, mixed.chunks[2]), 1, "a file member's threads are its file's")

  -- seam writes the file: the files stay files, no chunk made of them
  rdoc.set_label(doc, 1, 'question')
  local disk = vim.json.decode(table.concat(vim.fn.readfile(rpath), '\n'))
  local dg = disk.sections[2].groups
  eq(dg[2].files, { 'src/app/lib/a.ts', 'src/app/old.ts' }, "a save keeps a group's files")
  eq({ #dg[2].chunks, #dg[3].chunks }, { 0, 1 }, 'and writes no chunk for them')
  eq(members(assert(rdoc.load(rpath)).sections[2].groups[3]), { 'src/app/lib/a.ts:11-13', 'src/app/new.ts' }, 'so the file read again is the same review')

  -- the code screen's walk, and the marks on the code
  st.review = active.new_state(doc)
  st.screen = nil
  eq(
    vim.tbl_map(function(sp)
      return sp.chunk.file .. ':' .. (rdoc.lines_now(repo, doc, sp.chunk))
    end, stops.list()),
    { 'src/app/lib/a.ts:12', 'src/app/lib/a.ts:11', 'src/app/new.ts:1' },
    'the walk: a file member a stop at its first changed line, a deleted file none'
  )
  eq(
    vim.tbl_map(function(it)
      return it.kind .. ' ' .. it.s
    end, said.of_file(doc, 'src/app/lib/a.ts')),
    { 'prose 11' },
    "a listed file has no mark for its group's words; a chunk keeps its own"
  )
  local rindex = require 'seam.review.index'
  local G = rindex.get(doc, st.models.t)
  eq(#G.byfile['src/app/lib/a.ts'], 2, 'the tree is told of a listed file, in each group that has it')
  expect(G.byfile['src/app/old.ts'][1].whole and G.byfile['src/app/old.ts'][1].e == math.huge, 'as all of its lines')
  eq(rindex.chunk_row(st.models.t, listed.chunks[1]).kind, 'file', 'and a file member is about its file')

  -- the Changes list: under a goal each group's title in full over its members
  local out, rows = lists.changes()
  local shown = {}
  for i, r in ipairs(out) do
    local it = rows[i]
    shown[#shown + 1] = (it and it.kind or '-') .. '|' .. (r:text():gsub('%s+$', ''))
  end
  local stat = numstat 'src/app/lib/a.ts'
  eq(shown[1], 'section| ¶ Intro', 'a prose section is a row')
  eq(shown[3], 'section| 1. A goal', 'a goal, numbered')
  expect(shown[4]:find('3 files in src/app/', 1, true) ~= nil, 'under it its files counted and the folder they are all under', shown[4])
  expect(shown[4]:find ' %+4 %-4 ' ~= nil, 'and what they added and removed, a file two groups have counted once', shown[4])
  eq(shown[6], 'group|    ¶ Why', 'a group of prose alone keeps its ¶')
  eq({ shown[7], shown[8], shown[9] }, {
    '-|',
    'group|    A long title of a group that lists its files and',
    'group|    is wrapped onto a second row',
  }, "a group's title in full, wrapped, a row of nothing over it")
  for _, r in ipairs { out[8], out[9] } do
    expect(api.nvim_strwidth(r:text()) <= lists.W - 2, 'inside the width of the list', r:text())
  end
  eq(rows[8], rows[9], 'both rows of the title the one group')
  expect(
    shown[10]:find('^chunk|      a%.ts  lib/ +%+' .. stat[1] .. ' %-' .. stat[2] .. '$') ~= nil,
    'a file member: its name, its folder from the common one on, its + -',
    shown[10]
  )
  expect(shown[11]:find '^chunk|      old%.ts +%-3$' ~= nil, 'a file in the common folder itself has none after it', shown[11])
  expect(shown[14]:find '^chunk|      twelve%(%)  a%.ts ' ~= nil, 'a chunk: its label, its file after it', shown[14])
  expect(shown[15]:find '^chunk|      new%.ts +%+2 ' ~= nil and shown[15]:find ' 1$' ~= nil, "a file member's open thread at the row's end", shown[15])
  eq(rows[10].key, 'chunk:listed:1:src/app/lib/a.ts', "a member's key, the chunk's")
  eq(lists.has_open_thread(rows[15]), true, 'a member with an open thread is where ]t stops')
  eq(#out, 16, 'no row for a changed file no group names')

  -- the pane: a group's own row its words first, then each member; a member's row that member
  -- alone, the words hidden until s
  st.rbuf = { phead = draw.scratch 'phead', pane = draw.scratch 'pane' }
  api.nvim_win_set_buf(0, st.rbuf.pane)
  st.rwin = { pane = api.nvim_get_current_win() }
  st.review.sec_idx = 2
  local function pane(item)
    panes.section(item, false)
    return api.nvim_buf_get_lines(st.rbuf.pane, 0, -1, false), table.concat(api.nvim_buf_get_lines(st.rbuf.phead, 0, -1, false), '\n')
  end
  local function at(lines, text)
    for i, l in ipairs(lines) do
      if l:find(text, 1, true) then
        return i
      end
    end
  end
  local lines, head = pane(rows[8])
  expect(head:find(long, 1, true) ~= nil and head:find('2 files', 1, true) ~= nil, "a group's row: its title and its files counted in the head", head)
  local words, example, a_head, old_head = at(lines, 'Said of the files.'), at(lines, 'example()'), at(lines, 'src/app/lib/a.ts'), at(lines, 'src/app/old.ts')
  expect(
    words and example and a_head and old_head and words < example and example < a_head and a_head < old_head,
    "its words first, the example in them, then each member's diff",
    lines
  )
  expect(lines[old_head]:find('deleted', 1, true) ~= nil, 'a deleted file said so on its head', lines[old_head])
  expect(at(lines, 'gone 1') ~= nil and at(lines, 'TWELVE') ~= nil, 'the lines the range removed and added')
  folds.hush 'listed'
  lines, head = pane(rows[8])
  expect(
    at(lines, 'Said of the files.') == nil and head:find('explained (s)', 1, true) ~= nil,
    's on its row hides its words, the head saying there are some',
    head
  )
  folds.hush 'listed'
  expect(at(pane(rows[8]), 'Said of the files.') ~= nil, 'and shows them again')

  lines, head = pane(rows[10])
  expect(head:find('a.ts', 1, true) ~= nil and head:find('src/app/lib/', 1, true) ~= nil, "a member's row: the file and its folder in the head", head)
  expect(at(lines, 'Said of the files.') == nil and at(lines, 'explained (s)') ~= nil, 'the member alone, the words of its group hidden', lines)
  expect(at(lines, 'src/app/old.ts') == nil, 'and no other member')
  folds.tell 'listed'
  expect(at(pane(rows[10]), 'Said of the files.') ~= nil and at(pane(rows[10]), 'example()') ~= nil, 's shows them over it, the fenced example as written')
  folds.tell 'listed'

  -- a review of chunks: the same list, and each chunk's pane as it was
  local opath = repo .. '/.reviews/chunks.json'
  vim.fn.writefile({
    vim.json.encode {
      title = 'Chunks',
      sections = {
        {
          id = 's1',
          title = 'A goal',
          groups = {
            {
              id = 'g1',
              title = 'Of chunks',
              body = 'Said of the chunks.',
              chunks = { { file = 'src/app/lib/a.ts', lines = { 11, 13 }, label = 'twelve()', summary = 'Of the chunk.' } },
            },
          },
        },
      },
    },
  }, opath)
  local old = assert(rdoc.load(opath))
  eq(#old.sections[1].groups[1].chunks, 1, 'a review of chunks has its chunks, no more')
  st.review = active.new_state(old)
  st.review.sec_idx = 1
  out, rows = lists.changes()
  shown = {}
  for i, r in ipairs(out) do
    shown[#shown + 1] = (rows[i] and rows[i].kind or '-') .. '|' .. (r:text():gsub('%s+$', ''))
  end
  eq({ shown[1], shown[4] }, { 'section| 1. A goal', 'group|    Of chunks' }, "its goal, its group's title a heading")
  expect(shown[5]:find '^chunk|      twelve%(%)  a%.ts +%+1 %-1$' ~= nil, 'its chunk under it: label, file, + -', shown[5])
  lines, head = pane(rows[5])
  expect(
    head:find('twelve()', 1, true) ~= nil and head:find('src/app/lib/a.ts:11', 1, true) ~= nil and head:find('chunk only (D)', 1, true) ~= nil,
    "a chunk's pane head as it was",
    head
  )
  expect(
    at(lines, 'src/app/lib/a.ts:11-13') ~= nil and at(lines, 'Said of the chunks.') == nil and at(lines, 'Of the chunk.') == nil,
    'its lines, its words hidden until s',
    lines
  )
  expect(at(lines, 'TWELVE') ~= nil and at(lines, 'line 20') == nil, 'its own lines alone, not the whole file')
  folds.tell 'g1'
  lines = pane(rows[5])
  expect(at(lines, 'Said of the chunks.') ~= nil and at(lines, 'Of the chunk.') ~= nil, 's shows its group and its summary')
  lines = pane(rows[4])
  expect(
    at(lines, 'Said of the chunks.') ~= nil and at(lines, 'Of the chunk.') ~= nil and at(lines, 'src/app/lib/a.ts:11-13') ~= nil,
    "its group's row: the words, then the chunk"
  )

  -- a thread in the new shape: a lead, then `##` sections, a Mermaid fence, places to look.
  -- Read whole in the pane, its places a line each; under a line of code, its lead and a count
  local rdraw = require 'seam.review.draw'
  local diagram = require 'seam.review.diagram'
  local text = table.concat({
    'The point, for someone who does not know the code. Shall I?',
    '',
    '## Example',
    '',
    '```',
    'one case',
    '```',
    '',
    '## How',
    '',
    '```mermaid',
    'flowchart LR',
    '  A[first box] --> B[second box]',
    '```',
    '',
    '## The fix',
    '',
    '```diff',
    '+added',
    '```',
  }, '\n')
  local claim = 'twelve() is the one line the range changed, and this claim about it is long enough to be wrapped onto a second row of the pane'
  local tpath = repo .. '/.reviews/threads.json'
  vim.fn.writefile({
    vim.json.encode {
      title = 'Threads',
      sections = {},
      threads = {
        {
          id = 1,
          status = 'open',
          label = 'bug',
          title = 'A title',
          file = 'src/app/lib/a.ts',
          lines = { 12, 12 },
          messages = {
            {
              author = 'agent',
              text = text,
              chunks = {
                { file = 'src/app/lib/a.ts', lines = { 11, 13 }, label = claim, notes = { { line = 12, text = 'the note on twelve' } } },
                { file = 'src/app/new.ts', lines = { 1, 2 }, label = 'new.ts is new' },
              },
            },
            { author = 'you', text = 'A first reply.' },
            { author = 'agent', text = 'The last reply, its lead.\n\n## The fix\n\nmore of it' },
          },
        },
        {
          id = 2,
          status = 'open',
          label = 'note',
          file = 'src/app/new.ts',
          lines = { 1, 1 },
          messages = { { author = 'agent', text = 'Old shape.\n\nTwo paragraphs.' } },
        },
      },
    },
  }, tpath)
  local tdoc = assert(rdoc.load(tpath))
  local th, plain = tdoc.threads[1], tdoc.threads[2]
  st.review = active.new_state(tdoc)
  st.review.tab, st.review.thread_id = 'threads', 1

  eq(rdraw.lead(text), 'The point, for someone who does not know the code. Shall I?', "a message's lead is its text above its first ## heading")
  eq(rdraw.lead 'Old shape.\n\nTwo paragraphs.', 'Old shape.\n\nTwo paragraphs.', 'a message with no heading is all lead')
  eq(
    rdraw.more(th),
    'example · diagram · fix · 2 places · 2 replies',
    'what more a thread has: its sections, one with a Mermaid fence a diagram, places, replies'
  )
  eq(rdraw.more(plain), nil, 'a thread of one plain message has no more')

  -- under a line of code: the head, the lead, the count, the last reply's lead
  local under = vim.tbl_map(function(r)
    return (r:text():gsub('^%s+', ''))
  end, rdraw.thread_rows(th, 120, '  '))
  expect(under[1]:find('A title', 1, true) ~= nil, 'under a line a thread starts with its head', under[1])
  eq({ under[2], under[3], under[4], #under }, {
    '│ agent: The point, for someone who does not know the code. Shall I?',
    '│ example · diagram · fix · 2 places · 2 replies',
    '│ agent: The last reply, its lead.',
    4,
  }, 'then the lead of its first message, what more it has in a line, and its last reply cut to its lead')
  eq(#rdraw.thread_rows(plain, 120, '  '), 4, 'a thread in the old shape is its head and all of its one message')

  -- a Mermaid fence: a picture when dia is there, the source as written when it is not, when
  -- dia cannot read it, and when the picture is wider than the room
  local function md(body, width)
    local rows = {}
    rdraw.add_markdown(rows, body, width, '  ')
    return vim.tbl_map(function(r)
      return r:text()
    end, rows)
  end
  local fence = '```mermaid\nflowchart LR\n  A[first box] --> B[second box]\n```'
  local was_dia, was_pre = package.loaded.dia, package.preload.dia
  package.loaded.dia, package.preload.dia = nil, function()
    error 'no dia'
  end
  diagram.reset()
  eq(md(fence, 100), { '  │ flowchart LR', '  │   A[first box] --> B[second box]' }, 'without dia a Mermaid fence is drawn as written')
  package.loaded.dia, package.preload.dia = was_dia, was_pre
  diagram.reset()
  local up = root
  for _ = 1, 4 do
    up = vim.fn.fnamemodify(up, ':h')
    if vim.uv.fs_stat(up .. '/dia.nvim/lua/dia/init.lua') then
      vim.opt.runtimepath:append(up .. '/dia.nvim')
      break
    end
  end
  if vim.env.DIA and vim.env.DIA ~= '' then
    vim.opt.runtimepath:append(vim.env.DIA)
  end
  if diagram.dia() then
    local pic = table.concat(md(fence, 100), '\n')
    expect(
      pic:find('first box', 1, true) ~= nil and pic:find('╭', 1, true) ~= nil and pic:find('flowchart', 1, true) == nil,
      'with dia a Mermaid fence is a picture of its boxes',
      pic
    )
    eq(
      md('```mermaid\nsequenceDiagram\n  A->>B: hi\n```', 100),
      { '  │ sequenceDiagram', '  │   A->>B: hi' },
      'a source dia cannot read is drawn as written'
    )
    local wide = '```mermaid\nflowchart LR\n  A[a first box with a long name] --> B[a second box with a long name]\n```'
    local narrow = md(wide, 60)
    local fits = true
    for _, l in ipairs(narrow) do
      fits = fits and api.nvim_strwidth(l) <= 60
    end
    expect(fits and table.concat(narrow, '\n'):find('flowchart', 1, true) == nil, 'a picture too wide as written is drawn the way that fits', narrow)
    eq(md(fence, 14), { '  │ flowchart LR', '  │   A[first box] --> B[second box]' }, 'and as written when no way fits')
  else
    io.stdout:write 'review: dia.nvim not found, its pictures not checked\n'
  end
  eq(md('```mermaid\nflowchart LR', 100), { '  │ flowchart LR' }, 'a Mermaid fence never closed is drawn as written')

  -- read whole: each place to look a line, its number, its label in full, its file and lines
  eq(
    vim.tbl_map(function(k)
      return k.default_folded
    end, folds.thread_keys(th)),
    { true, true },
    "a message's chunks are folded until opened, answered or not"
  )
  panes.thread(th, false)
  lines = api.nvim_buf_get_lines(st.rbuf.pane, 0, -1, false)
  local p1, p2 = at(lines, '▸ 1  twelve() is the one line'), at(lines, '▸ 2  new.ts is new  new.ts:1-2')
  expect(p1 and p2 and p2 > p1, 'each place to look is a line: its number, its label, its file and lines', lines)
  local shown_label = {}
  for i = p1, p2 - 1 do
    shown_label[#shown_label + 1] = vim.trim((lines[i]:gsub('^%s*▎%s*', ''):gsub('^▸ 1%s+', '')))
  end
  expect(#shown_label > 1, 'a long label is wrapped', shown_label)
  eq((table.concat(shown_label, ' '):gsub('%s+', ' ')), claim .. ' a.ts:11-13', 'and never cut, its file and lines after it')
  expect(at(lines, 'TWELVE') == nil, 'and its code is not drawn in the thread', lines)
  local pm = draw.meta(st.rbuf.pane, p1)
  expect(pm.place and pm.chunk == th.messages[1].chunks[1] and pm.at.line == 11, 'the line knows its chunk and where it starts', pm)
  expect(
    draw.meta(st.rbuf.pane, p1 + 1).place and draw.meta(st.rbuf.pane, p1 + 1).kind ~= 'msg_chunk_fold',
    'a wrapped row of it is the same place, and no stop of its own'
  )
  expect(at(lines, 'Places to look') == p1 - 1, 'under a heading of their own', lines)
  api.nvim_win_set_cursor(st.rwin.pane, { p1, 0 })
  folds.toggle_at(st.rwin.pane, st.rbuf.pane)
  panes.thread(th, false)
  lines = api.nvim_buf_get_lines(st.rbuf.pane, 0, -1, false)
  expect(at(lines, 'TWELVE') ~= nil and at(lines, '▸ 2  new.ts is new') ~= nil, 'za on a place opens its code there, the others as they were', lines)
  folds.toggle_at(st.rwin.pane, st.rbuf.pane)

  -- the place the cursor is on: its notes said of its file, shown under their lines
  eq(said.of_file(tdoc, 'src/app/lib/a.ts'), {}, "a thread's chunks say nothing of the code while none is looked at")
  st.review.look = th.messages[1].chunks[1]
  local looked = said.of_file(tdoc, 'src/app/lib/a.ts')
  eq(
    { #looked, looked[1] and looked[1].s, looked[1] and looked[1].open },
    { 1, 12, true },
    'the notes of the place looked at are said of its file, to be shown in place'
  )
  eq(said.of_file(tdoc, 'src/app/new.ts'), {}, 'and of no other file')
  local crows = {}
  for l = 11, 13 do
    crows[#crows + 1] = draw.row({ kind = 'code', lnum = l }):add((' %3d  '):format(l), 'SeamGutter'):add('line ' .. l, 'SeamText')
  end
  rdraw.splice_code_rows(crows, 1, 'src/app/lib/a.ts', tdoc, { said = looked, folded = {}, range = { 11, 13 }, width = 80 })
  local vl = crows[2].virt_lines
  local words = {}
  for _, c in ipairs(vl and vl[1] or {}) do
    words[#words + 1] = c[1]
  end
  expect(vl and #vl == 1 and table.concat(words):find('the note on twelve', 1, true) ~= nil, 'its words under its line, a row that is no line of the code', vl)
  eq(#crows, 3, 'so the code keeps its rows')
  st.review.look = nil

  -- a thread in the code: its envelope by the line, its rows once it is asked for
  do
    local hdoc = {
      sections = {},
      threads = {
        { id = 9, file = 'h.ts', lines = { 2, 2 }, status = 'open', label = 'question', title = 'T', messages = { { author = 'agent', text = 'why' } } },
      },
    }
    local function hrows(all_open)
      local rows = {}
      for l = 1, 3 do
        rows[#rows + 1] = draw.row({ kind = 'code', lnum = l }):add('line ' .. l, 'SeamText')
      end
      rdraw.splice_code_rows(rows, 1, 'h.ts', hdoc, { all_open = all_open, folded = {}, range = { 1, 3 }, width = 80 })
      return rows
    end
    expect(#hrows(true) > 3, 'a thread is rows under its line')
    local folded = hrows(false)
    eq(
      { #folded, folded[2].meta.envelope, #folded[2].virt, folded[2].virt[1][2] },
      { 3, { 9 }, 1, (rdraw.move 'you') },
      'folded, its envelope by the number and nothing else'
    )
    eq(active.new_state(hdoc).all_open, false, 'which is how a review opens')
    -- a thread on a range: its envelope on the first line, no bracket down the others
    hdoc.threads[1].lines = { 1, 3 }
    folded = hrows(false)
    eq({ #folded, folded[1].meta.envelope, folded[2].virt, folded[3].virt }, { 3, { 9 }, nil, nil }, 'on a range, on its first line alone')
    expect(hrows(true)[2].virt ~= nil, 'and open, its bracket down its lines')
    hdoc.threads[1].lines = { 2, 2 }
    local one = {}
    for l = 1, 3 do
      one[l] = draw.row({ kind = 'code', lnum = l }):add('line ' .. l, 'SeamText')
    end
    rdraw.splice_code_rows(one, 1, 'h.ts', hdoc, { folded = { [9] = false }, range = { 1, 3 }, width = 80 })
    eq({ #one > 3, one[2].meta.envelope }, { true, nil }, 'asked for, it opens under its line, and the envelope is gone')
  end

  api.nvim_win_set_buf(0, api.nvim_create_buf(true, false))
  st.review, st.screen, st.root, code.root, st.models, st.cur, st.rwin, st.rbuf = was[1], was[2], was[3], was[4], was[5], was[6], was[7], was[8]
  code.reset()
  rdoc.reset_cache()
end

-- a thread follows the code it was started on: its file edited above it, its lines grown, the code
-- gone; and the review's file keeps the lines as they were written
do
  local at = dir .. '/src/follow.ts'
  vim.fn.mkdir(dir .. '/src', 'p')
  local n = 0
  local function code_is(lines)
    n = n + 1
    vim.fn.writefile(lines, at)
    -- a second write within the clock's step is a change too
    vim.uv.fs_utime(at, 1000 + n, 1000 + n)
  end
  code_is { 'import a', 'export function save() {', '  return null;', '}', 'const x = 1' }
  local function thread(id, s, e, from, to)
    return {
      id = id,
      status = 'open',
      label = 'note',
      file = 'src/follow.ts',
      lines = { s, e },
      from = from,
      to = to,
      messages = { { author = 'you', text = 'x' } },
    }
  end
  write {
    title = 'Follow',
    sections = {},
    threads = {
      thread(1, 2, 4, 'export function save() {', '}'),
      thread(2, 5, 5, 'const x = 1', 'const x = 1'),
      thread(3, 3, 3, 'return null;', 'return null;'),
    },
  }
  local doc = assert(rdoc.load(path))
  local function places()
    return vim.tbl_map(function(t)
      return rdoc.adrift(t) and 'adrift' or { rdoc.thread_range(t) }
    end, doc.threads)
  end
  eq(places(), { { 2, 4 }, { 5, 5 }, { 3, 3 } }, 'threads where they were written')
  eq(rdoc.moved(doc), false, 'nothing changed: nothing to look up')

  code_is { 'import a', 'import b', '', 'export function save() {', '  return null;', '}', 'const x = 1' }
  eq(rdoc.moved(doc), true, "a thread's file changed on disk")
  rdoc.anchor(doc)
  eq(places(), { { 4, 6 }, { 7, 7 }, { 5, 5 } }, 'two lines above them: each two further down')
  eq(#rdoc.threads_at_line(doc, 'src/follow.ts', 7), 1, 'the thread is on the line its code is on')
  eq(#rdoc.threads_at_line(doc, 'src/follow.ts', 2), 0, 'and not on the one it was on')

  code_is { 'export function save() {', '  log()', '  return null;', '}', 'function b() {', '  return null;', '}' }
  rdoc.anchor(doc)
  eq(places()[2], 'adrift', 'its code is gone: said, not guessed')
  eq(places()[3], { 3, 3 }, 'a line there twice, one of them where it was: that one')
  code_is { 'export function save() {', '  log()', '  more()', '  return null;', '}', 'function b() {', '  return null;', '}' }
  rdoc.anchor(doc)
  eq(places()[3], 'adrift', 'a line there twice, neither where it was: not guessed')
  code_is { 'export function save() {', '  log()', '  more()', '}', 'const x = 1' }
  rdoc.anchor(doc)
  eq(places()[1], { 1, 4 }, 'the lines between its first and last grown: from the one to the other')

  rdoc.reply_thread(doc, 1, 'more')
  eq(on_disk().threads[1].lines, { 2, 4 }, 'the file keeps the lines as they were written')
  local th = rdoc.add_thread(doc, { file = 'src/follow.ts', lines = { 5, 5 }, from = 'const x = 1' }, 'new')
  code_is { '', 'export function save() {', '  log()', '  more()', '}', 'const x = 1' }
  rdoc.anchor(doc)
  eq({ rdoc.thread_range(th) }, { 6, 6 }, 'a thread started here follows its code too')
end

vim.fn.delete(dir, 'rf')
io.stdout:write(('review: %d checks, %d failures\n'):format(checks, #failures))
os.exit(#failures == 0 and 0 or 1)
