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
  st.review = { doc = doc, folded = {}, fold_level = 0 }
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
    rdraw.splice_code_rows(out, 1, 'a.ts', doc, { said = with, fold_level = 0, folded = {}, range = { 1, 9 } })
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

vim.fn.delete(dir, 'rf')
io.stdout:write(('review: %d checks, %d failures\n'):format(checks, #failures))
os.exit(#failures == 0 and 0 or 1)
