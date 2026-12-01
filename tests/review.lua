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

vim.fn.delete(dir, 'rf')
io.stdout:write(('review: %d checks, %d failures\n'):format(checks, #failures))
os.exit(#failures == 0 and 0 or 1)
