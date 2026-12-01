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

-- the review's words beside the code (gn): a line each in the code, whole in the pane's Explanation
do
  local st = require 'seam.state'
  local code = require 'seam.code'
  local explain = require 'seam.review.explain'
  local folds = require 'seam.review.folds'
  local views = require 'seam.views'
  local was = { st.review, st.screen, st.code, st.view, st.root, code.root }
  local long = 'a note that goes on for long enough that it has to be wrapped over more than one line in a code window of eighty columns'
  local rdoc2 = {
    sections = {
      {
        id = 's1',
        groups = {
          {
            id = 'g1',
            title = 'Why it changed',
            body = 'The body of the group.',
            chunks = { { file = 'a.ts', lines = { 1, 9 }, notes = { { line = 6, text = 'short' }, { line = 2, text = long } } } },
          },
        },
      },
    },
    threads = { { id = 4, file = 'a.ts', lines = { 4, 5 }, status = 'open', messages = { { author = 'you', text = 'why?' } } } },
  }
  vim.fn.writefile(vim.split(('line\n'):rep(9), '\n'), dir .. '/a.ts')
  st.root, code.root = dir, dir
  code.reset()
  st.review = { doc = rdoc2, folded = {}, fold_level = 0 }
  st.view = { display = {} }
  st.screen, st.code = 'tree', { trail = { { kind = 'file', path = 'a.ts' } }, s = 1, l = 9, display = 'code' }
  expect(not explain.on(), 'beside the tree there is no Explanation')
  expect(not explain.any(), 'nor anything for it to say')
  st.screen = 'code'
  expect(explain.on() and explain.any(), 'on the code screen with a review that speaks of the file, there is')
  expect(not explain.beside(), 'its words are in the code until gn')
  eq(folds.opts().fold_level, 0, 'and its threads open')

  local rows, anchors = explain.rows(60)
  eq(
    vim.tbl_map(function(a)
      return a.kind .. ':' .. tostring(a.id or a.line)
    end, anchors),
    { 'prose:0', 'note:2', 'thread:4', 'note:6' },
    'the Explanation is the prose, then each note and thread in the order of their lines'
  )
  expect(anchors[1].a == 2 and anchors[#anchors].z < #rows, 'each where its rows are, after the empty first')
  eq(rows[anchors[2].a].meta.at, { path = 'a.ts', line = 2 }, 'a note headed with its line')
  eq(rows[anchors[3].a]:text():match 'L%d+%-%d+', 'L4-5', 'a thread with the lines it is on')

  -- folded in the code: one line each
  local banner = explain.banner(rdoc2, 'a.ts', { 1, 9 }, 80)
  eq(#banner, 2, 'folded, the prose is one line and an empty one')
  expect(banner[1]:text():find('Why it changed', 1, true) ~= nil, 'its title', banner[1]:text())
  local short = explain.note_short(rdoc2.sections[1].groups[1].chunks[1].notes[2], 'a.ts', 80, '      ')
  eq(#short, 1, 'a long note is its first line')
  expect(short[1]:text():sub(-#'…') == '…', 'ending … for the rest', short[1]:text())
  eq(#explain.note_short({ line = 6, text = 'short' }, 'a.ts', 80, '      '), 1, 'a short one as it is')
  expect(explain.note_short({ line = 6, text = 'short' }, 'a.ts', 80, '      ')[1]:text():find('…', 1, true) == nil, 'with no …')

  -- where the cursor is, for the pane to light
  eq({ explain.at_of { kind = 'code', lnum = 5 } }, { { line = 5 }, false }, 'a line of code is its line')
  eq({ explain.at_of { kind = 'thread', thread_id = 4 } }, { { kind = 'thread', id = 4, line = math.huge }, true }, 'a thread is that thread')
  eq({ explain.at_of { kind = 'review_prose' } }, { { kind = 'prose', line = 0 }, true }, 'the prose is the prose')

  -- gn: a thread is its mark on its line in the code, until zf opens it
  do
    local sc = require 'seam.screen_code'
    local redraw = sc.redraw
    sc.redraw = function() end
    local rdraw = require 'seam.review.draw'
    local th = rdoc2.threads[1]
    explain.toggle()
    expect(explain.beside(), 'gn puts the words beside the code')
    eq(rdraw.thread_state(th, folds.opts()), 'gutter', 'a thread is then hidden in the code but for its mark')
    eq(explain.hidden_on(5), th, 'found on the line it is marked on, its last')
    eq(explain.hidden_on(4), nil, 'and on no other')
    st.review.folded[4] = false
    eq(rdraw.thread_state(th, folds.opts()), 'expanded', 'opened, it is whole in the code')
    eq(explain.hidden_on(5), nil, 'and hidden no more')
    explain.toggle()
    expect(not explain.beside(), 'gn again and the words are in the code')
    eq(rdraw.thread_state(th, folds.opts()), 'expanded', 'its threads open as before')
    eq(explain.hidden_on(5), nil, 'none of them hidden')
    sc.redraw = redraw
  end

  -- never the tab a row opens on
  local only = vim.tbl_filter(function(v)
    return v.only_chosen
  end, views.list)
  eq(
    vim.tbl_map(function(v)
      return v.name
    end, only),
    { 'Explanation' },
    'Explanation alone is shown only when chosen'
  )
  st.review, st.screen, st.code, st.view, st.root, code.root = was[1], was[2], was[3], was[4], was[5], was[6]
  code.reset()
end

vim.fn.delete(dir, 'rf')
io.stdout:write(('review: %d checks, %d failures\n'):format(checks, #failures))
os.exit(#failures == 0 and 0 or 1)
