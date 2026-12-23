-- What a review tells of how something happens: its data and its steps. Their lines are found in
-- the code by name and by the words quoted, again when a file changes on disk; the file keeps
-- them as written; what the code does not bear out is listed; and the words said of a line are
-- level with it in the margin.
--   nvim -l tests/story.lua
-- Exits 0 when nothing failed.
local root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h')
vim.opt.runtimepath:prepend(root)
local draw = require 'seam.draw'
local margin = require 'seam.review.margin'
local rdoc = require 'seam.review.doc'
local where = require 'seam.review.where'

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
local CODE = {
  "import { save } from './db';", -- 1
  '', -- 2
  '/** Calls save( twice. */', -- 3
  'export const send = mutation({', -- 4
  '  args: { text: v.string() },', -- 5
  '  handler: async (ctx, { text }) => {', -- 6
  '    // save( comes first', -- 7
  '    const row = await save(ctx, text);', -- 8
  '    await later(', -- 9
  '      row', -- 10
  '    );', -- 11
  '  },', -- 12
  '});', -- 13
  '', -- 14
  "export type Row = { state: 'idle' | 'running' };", -- 15
  '', -- 16
  'function other() {', -- 17
  '  return save;', -- 18
  '}', -- 19
}
local function put(lines)
  vim.fn.writefile(lines, dir .. '/a.ts')
end
put(CODE)
local function write(data)
  vim.fn.writefile({ vim.json.encode(data) }, path)
end
local function on_disk()
  return vim.json.decode(table.concat(vim.fn.readfile(path), '\n'))
end

---------------------------------------------------------------- where the code is
eq(where.find(where.at(dir, 'a.ts'), 'send'), { s = 4, e = 13 }, 'a declaration, from its export to its end')
eq(where.find(where.at(dir, 'a.ts'), 'send.handler'), { s = 6, e = 12 }, 'one inside another')
eq(where.find(where.at(dir, 'a.ts'), 'Row'), { s = 15, e = 15 }, 'a type')
eq(where.find(where.at(dir, 'a.ts'), 'other'), { s = 17, e = 19 }, 'a function')
eq(where.find(where.at(dir, 'a.ts'), 'save'), nil, 'a name imported and used is not declared there')
eq(where.find(where.at(dir, 'a.ts'), 'send.nothing'), nil, 'nor a part it has not')
eq(where.find(where.at(dir, 'gone.ts'), 'send'), nil, 'nor anything in a file that is not there')
eq(where.line(where.at(dir, 'a.ts'), 'save(', 4, 13), 8, 'a line quoted, the code before the comment that says it')
eq(where.line(where.at(dir, 'a.ts'), 'comes first', 4, 13), 7, 'a comment when only it says so')
eq(where.line(where.at(dir, 'a.ts'), 'return save', 4, 13), nil, 'never outside its declaration')
eq(where.name(where.at(dir, 'a.ts'), 'row', 4, 13), 8, 'the first use of a name')
eq(where.name(where.at(dir, 'a.ts'), 'ro', 4, 13), nil, 'a whole word')

vim.fn.writefile({ 'local M = {}', 'function M.find()', '  local function inner()', '  end', 'end', 'return M' }, dir .. '/b.lua')
eq(where.find(where.at(dir, 'b.lua'), 'M.find'), { s = 2, e = 5 }, 'a name with a dot of its own')
eq(where.find(where.at(dir, 'b.lua'), 'M.find.inner'), { s = 3, e = 4 }, 'and one inside it')
eq(where.near(where.at(dir, 'b.lua'), 'find'), 'M.find', 'the name meant, for one written without its table')
eq(where.near(where.at(dir, 'a.ts'), 'other.handler'), 'send.handler', 'or in the wrong place')
eq(where.near(where.at(dir, 'a.ts'), 'nothing'), nil, 'none for a name nothing has')

---------------------------------------------------------------- the review read
local STEP = {
  title = 'It is saved',
  file = 'a.ts',
  at = 'send',
  runs = 'on the server',
  changes = { { data = 'row', to = 'running' }, { data = 'row', to = { 'idle', 'failed' } } },
  names = { row = 'the row saved' },
  notes = { { on = 'await later(', to = ');', text = 'runs after' } },
}
local function review()
  return {
    title = 'R',
    status = 'open',
    threads = {},
    sections = {
      {
        id = 's',
        title = 'S',
        data = {
          {
            id = 'row',
            name = 'Row',
            file = 'a.ts',
            at = 'Row',
            moments = { { name = 'idle', value = '{ a: 1 }' }, { name = 'running', value = '{ a: 2 }' }, { name = 'failed' } },
          },
        },
        groups = { { id = 'g', title = 'G', steps = { STEP }, files = { 'a.ts' } } },
      },
    },
  }
end
write(review())
local doc = rdoc.load(path)
local sec = doc.sections[1]
local chunk = sec.groups[1].chunks[1]
eq(#sec.groups[1].chunks, 2, "a group's steps and its files are both its members")
eq({ chunk.n, chunk.label, chunk.lines }, { 1, 'It is saved', { 4, 13 } }, 'a step is its declaration')
eq(chunk.notes[1], { line = 8, text = 'the row saved', name = 'row' }, 'a name on the line it is first used')
eq({ chunk.notes[2].line, chunk.notes[2].lines }, { 9, { 9, 11 } }, 'a note from one line quoted to another')
eq(rdoc.problems(doc), {}, 'nothing the code does not bear out')
expect(rdoc.is_told(sec) and not rdoc.is_prose_section(sec), 'the section is told, not prose')
local cs = rdoc.step_changes(sec, chunk)
eq({ #cs, cs[1].to, #cs[1].moments }, { 1, { 'running', 'idle or failed' }, 3 }, 'one shape gone through twice is one change')
eq(rdoc.data_place(doc, sec.data[1]), { path = 'a.ts', line = 15, end_line = 15, lines = { 15, 15 }, key = 'a.ts' }, "a shape's type")

-- data alone, with no step
expect(not rdoc.is_prose_section { id = 'd', groups = {}, data = { { id = 'x' } } }, 'a section of data alone is not prose')
expect(not rdoc.is_told { id = 'd', groups = { { id = 'g', title = 'G', chunks = {} } } }, 'and one with neither is told as before')

---------------------------------------------------------------- the review saved
expect(rdoc.save(doc), 'saved')
local g = on_disk().sections[1].groups[1]
eq(g.steps, { STEP }, 'its steps as they were written')
eq({ #(g.chunks or {}), g.files }, { 0, { 'a.ts' } }, 'no chunk made of them, its files kept')
eq(on_disk().sections[1].data, review().sections[1].data, 'its data too')

---------------------------------------------------------------- the code edited under it
expect(not rdoc.moved(doc), 'nothing moved yet')
local more = vim.list_extend({ '// one', '// two' }, CODE)
put(more)
expect(rdoc.moved(doc), 'a file changed on disk is seen')
rdoc.anchor(doc)
eq({ chunk.lines, chunk.notes[1].line, chunk.notes[2].line }, { { 6, 15 }, 10, 11 }, 'its lines follow the code')
expect(not rdoc.moved(doc), 'and are up to date again')

more[11] = '    await soon('
put(more)
rdoc.anchor(doc)
eq(chunk.missing, { 'await later(' }, 'a line quoted that is gone is said, not guessed')
eq(#chunk.notes, 1, 'and its words are on no line')
put { 'export const sent = 1;' }
rdoc.anchor(doc)
eq({ chunk.lines, chunk.missing }, { nil, { 'send' } }, 'so is a declaration that is gone')
eq(#rdoc.problems(doc), 2, 'both it and the type listed', rdoc.problems(doc))
put(CODE)

---------------------------------------------------------------- a part of a long declaration
local part = review()
part.sections[1].groups[1].steps[1] = {
  title = 'P',
  file = 'a.ts',
  at = 'send',
  from = 'await later(',
  to = ');',
  notes = { { on = 'row', text = 'n' }, { on = 'await save', text = 'outside it' } },
}
write(part)
rdoc.reset_cache()
local pc = rdoc.load(path).sections[1].groups[1].chunks[1]
eq({ pc.lines, #pc.notes, pc.notes[1].line, pc.missing }, { { 9, 11 }, 1, 10, { 'await save' } }, 'from one line quoted to another, its notes within')
part.sections[1].groups[1].steps[1].from = 'nowhere'
write(part)
rdoc.reset_cache()
pc = rdoc.load(path).sections[1].groups[1].chunks[1]
eq({ pc.lines, pc.missing }, { { 4, 13 }, { 'nowhere' } }, 'the whole of it when that line is gone, and said')

---------------------------------------------------------------- what is wrong with a review
local bad = review()
bad.sections[1].groups[1].steps[1] = vim.tbl_extend('force', {}, STEP, { changes = { { data = 'row', to = 'gone' }, { data = 'nobody', to = 'x' } } })
write(bad)
rdoc.reset_cache()
local said = table.concat(rdoc.problems(rdoc.load(path)), '\n')
expect(said:find('Row has no moment gone', 1, true) ~= nil, 'a moment the shape has not', said)
expect(said:find('changes nobody, which the section has no data for', 1, true) ~= nil, 'a shape the section has not', said)

-- steps that are no steps are left out, and nothing breaks
bad.sections[1].groups[1].steps = { { title = 'no file' }, { title = 'gone', file = 'nope.ts', at = 'x' } }
bad.sections[1].data = 'words'
write(bad)
rdoc.reset_cache()
local odd = rdoc.load(path)
eq(#rdoc.steps(odd.sections[1]), 1, 'a step with no file is no step')
eq(odd.sections[1].groups[1].chunks[1].missing, { 'x' }, 'one in a file that is gone says so')
eq(rdoc.data(odd.sections[1]), {}, 'data that is no list is none')

---------------------------------------------------------------- the margin
local function rows_of(widths)
  local out = {}
  for l, w in ipairs(widths) do
    out[l] = draw.row({ kind = 'code', lnum = l }):add(string.rep('x', w), 'SeamText')
  end
  return out
end
-- a row's margin as `column: text`
local function put_there(row)
  local v = row.virt and row.virt[1]
  if not v then
    return nil
  end
  local text = ''
  for i, c in ipairs(v[2]) do
    if i > 1 then
      text = text .. c[1]
    end
  end
  return { row.w + #v[2][1][1], text }
end
local function note(l, text)
  return { kind = 'note', s = l, e = l, text = text }
end
local rows, list = rows_of { 30, 60, 30 }, { note(1, 'first'), note(3, 'third') }
margin.put(rows, 1, list, 120)
eq({ put_there(rows[1]), put_there(rows[3]) }, { { 63, '◂ first' }, { 63, '◂ third' } }, 'level with their lines, in one column clear of the longest')
expect(list[1].margin and list[2].margin and not rows[2].virt, 'marked as shown there, no other row touched')
-- a line that runs through the column: its words at its own end
rows, list = rows_of { 30, 100, 30 }, { note(2, 'short') }
margin.put(rows, 1, list, 120)
eq(put_there(rows[2]), { 103, '◂ short' }, 'at the end of a line that is too long for the column')
-- no room at its end: under it, pointing back up
rows, list = rows_of { 30, 100, 30 }, { note(2, 'words that are longer than the end') }
margin.put(rows, 1, list, 120)
expect(not rows[2].virt and put_there(rows[3])[2]:find('↖ words', 1, true) == 1, 'else under it, pointing up', put_there(rows[3]))
-- a line that goes on to a second row of the screen: at the end of that one, not by the next line
local long = ' 176     return list.of(something.long, and.another(thing), checkpoint.throughOrder, promptOrder)'
rows = { draw.row({ kind = 'code', lnum = 1 }):add(long, 'SeamText'), draw.row({ kind = 'code', lnum = 2 }):add(' 177     x', 'SeamText') }
margin.put(rows, 1, { note(1, 'the first'), note(2, 'the second') }, 80)
local function said_by(r)
  return r.virt and table.concat(vim.tbl_map(function(c)
    return c[1]
  end, r.virt[1][2])) or ''
end
expect(said_by(rows[1]):find('the first', 1, true) and said_by(rows[2]):find('the second', 1, true), 'each level with its own line')
do
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { long })
  vim.o.columns = 80
  vim.api.nvim_win_set_buf(0, buf)
  require('seam.screen').wrap(0)
  vim.cmd 'redraw'
  eq(margin.ends(long, 80), vim.fn.screenpos(0, 1, #long).col, 'where the screen ends it')
end
-- no room at all
rows, list = rows_of { 100, 100, 100, 100 }, { note(1, 'words that are longer than the end') }
margin.put(rows, 1, list, 110)
expect(not list[1].margin, 'with no room it keeps its mark, and its window')

vim.fn.delete(dir, 'rf')
io.stdout:write(('story: %d checks, %d failures\n'):format(checks, #failures))
os.exit(#failures == 0 and 0 or 1)
