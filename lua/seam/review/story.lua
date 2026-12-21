-- How something happens, as a review tells it: the shapes it is about, each filled in at the
-- moments it goes through, and the steps that change them, in the order they run. Drawn here are
-- the three panes of it: a section or a group told whole, one shape, one step with its code.
-- The words, the moments and the order are the review's; the code, the types and the lines are
-- read from the files as they are now (seam.review.where).
local active = require 'seam.review.active'
local changed = require 'seam.views.changed'
local code = require 'seam.code'
local diff = require 'seam.diff'
local draw = require 'seam.draw'
local rdoc = require 'seam.review.doc'
local rdraw = require 'seam.review.draw'
local st = require 'seam.state'
local M = {}

local row, plural = draw.row, draw.plural

-- the arrow between two moments, everywhere one is said
M.TO = ' → '

--- The key of a shape's row on the Changes list.
---@param sec table
---@param data seam.Data
---@return string
function M.data_key(sec, data)
  return ('data:%s:%s'):format(sec.id, data.id or data.name)
end

-- words wrapped, after `indent` columns
local function add_words(out, text, width, indent, hl, meta)
  for _, l in ipairs(rdraw.wrap_text(text, math.min(78, width - indent - 2))) do
    local r = row(meta and vim.tbl_extend('force', {}, meta) or nil):add(string.rep(' ', indent))
    rdraw.add_inline(r, l, hl or 'SeamText')
    out[#out + 1] = r
  end
end

--- `chat.reply → running` on row `r`: a shape and what a step takes it through.
---@param r table
---@param c seam.Change
---@param room? integer the columns the row has
function M.add_change(r, c, room)
  r:add(c.data.name or c.data.id, 'SeamPunct')
  for _, to in ipairs(c.to) do
    if to ~= '' then
      r:add(M.TO, 'SeamLabel'):add(room and draw.trunc(to, math.max(2, room - r.w)) or to, 'SeamRange')
    end
  end
  return r
end

---------------------------------------------------------------- a value

local function lines_of(text)
  return vim.split(vim.trim((text or ''):gsub('\r\n', '\n')), '\n', { plain = true })
end

-- A moment's value, coloured as code, what differs from `before` lit. In brackets when it is
-- parsed, or an object would be read as a block
local function add_value(out, key, text, before, meta)
  local lines = lines_of(text)
  local vkey = 'review-value:' .. key .. ':' .. text
  if not code.has(vkey) then
    local src = vim.list_extend({ '(' }, lines)
    src[#src + 1] = ')'
    code.virtual(vkey, 'value.ts', src)
  end
  local lit = {}
  if before then
    for _, h in ipairs(diff.hunks(lines_of(before), lines)) do
      for l = h.b, h.b + h.nb - 1 do
        local text_at = (lines[l]:find '%S' or 1) - 1
        lit[l] = h.add[l] or { { text_at, #lines[l] } }
      end
    end
  end
  for l = 1, #lines do
    local r = row(vim.tbl_extend('force', {}, meta or {})):add '    '
    r:add('│ ', 'SeamSep')
    local start = r.b
    code.add(r, vkey, l + 1)
    for _, sp in ipairs(lit[l] or {}) do
      r.h[#r.h + 1] = { start + sp[1], start + sp[2], 'SeamLit', 120 }
    end
    out[#out + 1] = r
  end
end

---------------------------------------------------------------- the steps, listed

-- the file a step is in and the declaration it is, dim at the end of its row
local function step_place(chunk)
  local at = chunk.step.at
  return rdoc.basename(chunk.file) .. (at and ('  ' .. at) or '')
end

--- The steps as rows: where each runs said over it when that changes, what it does, what it
--- leaves each shape in. `J` on one goes to it.
local function add_steps(out, sec, steps, width)
  local runs
  for i, s in ipairs(steps) do
    local step = s.chunk.step
    if step.runs and step.runs ~= runs then
      if i > 1 then
        out[#out + 1] = row()
      end
      out[#out + 1] = row():add('    ' .. step.runs, 'SeamLabel')
    end
    runs = step.runs or runs
    local meta = { goto_key = s.key, at = s.chunk.lines and { path = s.chunk.file, line = s.chunk.lines[1] } or { path = s.chunk.file, line = 1 } }
    local r = row(meta):add(('   %2d  '):format(s.chunk.n), 'SeamTitle')
    r:add(s.chunk.label or '', 'SeamBold')
    local place = step_place(s.chunk)
    r:to(math.max(r.w + 3, math.min(width - #place - 4, 58)))
    r:add(place, s.chunk.lines and 'SeamPath' or 'SeamGone')
    out[#out + 1] = r
    local cs = rdoc.step_changes(sec, s.chunk)
    if #cs > 0 then
      local cr = row(vim.deepcopy(meta)):add '       '
      for k, c in ipairs(cs) do
        if k > 1 then
          cr:add('   ', nil)
        end
        M.add_change(cr, c)
      end
      out[#out + 1] = cr
    end
  end
end

-- a shape's moments on one row, `idle → running → failed`, as far as there is room
function M.add_moments(r, data, room)
  local names = vim.tbl_map(function(m)
    return m.name or '?'
  end, data.moments or {})
  local text = table.concat(names, M.TO)
  r:add(draw.trunc(text, room), 'SeamLabel')
  return r
end

--- A section told whole, or one group of it: its words, the shapes, the steps.
---@param out table[]
---@param sec table
---@param grp table|nil
---@param width integer
function M.told(out, sec, grp, width)
  out[#out + 1] = row()
  local words = grp and grp.body or not grp and (sec.body or sec.summary) or nil
  if words and words ~= '' then
    rdraw.add_markdown(out, words, width, '  ')
    out[#out + 1] = row()
  end
  local data = not grp and rdoc.data(sec) or {}
  if #data > 0 then
    out[#out + 1] = row():add('  The data', 'SeamSection')
    out[#out + 1] = row()
    for _, d in ipairs(data) do
      local meta = { goto_key = M.data_key(sec, d), at = rdoc.data_place(active.doc(), d) or false }
      local r = row(meta):add('    '):add(d.name or d.id, 'SeamPunct')
      r:to(math.max(r.w + 3, 26))
      M.add_moments(r, d, width - r.w - 2)
      out[#out + 1] = r
      if d.what then
        add_words(out, d.what, width, 6, 'SeamText', meta)
      end
    end
    out[#out + 1] = row()
  end
  local steps = rdoc.steps(sec, grp)
  if #steps > 0 then
    if #data > 0 or not grp then
      out[#out + 1] = row():add('  What happens', 'SeamSection')
      out[#out + 1] = row()
    end
    add_steps(out, sec, steps, width)
    out[#out + 1] = row()
  end
end

---------------------------------------------------------------- one shape

--- The steps that leave shape `data` in `moment`.
local function made_by(sec, data, moment)
  return vim.tbl_filter(function(s)
    for _, c in ipairs(rdoc.step_changes(sec, s.chunk)) do
      if c.data == data and vim.tbl_contains(c.moments, moment) then
        return true
      end
    end
    return false
  end, rdoc.steps(sec))
end

--- A shape: its head, then every moment filled in, what each changed from the one before lit,
--- the step that brings it about; then its type as the code declares it.
---@param sec table
---@param data seam.Data
---@param width integer
---@return table[] head, table[] rows
function M.data(sec, data, width)
  local doc = active.doc()
  local place = rdoc.data_place(doc, data)
  local h = row():add(' ' .. (data.name or data.id), 'SeamBold')
  if data.what then
    h:add('   ' .. draw.trunc(data.what, math.max(20, width - h.w - 4)), 'SeamText')
  end
  local t = row():add(' '):add(' Data ', 'SeamTab')
  t:add('   ·   ' .. plural(#(data.moments or {}), 'moment'), 'SeamLabel')
  if data.file then
    t:add('   ·   ', 'SeamLabel')
    draw.path(t, data.file, place and place.line or nil)
    if not place then
      t:add(('  %s is not there'):format(tostring(data.at)), 'SeamSignDelete')
    end
  end

  local out = { row() }
  local before
  for i, m in ipairs(data.moments or {}) do
    if i > 1 then
      out[#out + 1] = row()
    end
    local at = place and { path = place.path, line = place.line } or false
    local by = made_by(sec, data, m)
    local r = row({ kind = 'group_head', at = at }):add('  '):add(m.name or '?', 'SeamRange')
    if m.note then
      r:add '   '
      rdraw.add_inline(r, m.note, 'SeamText')
    end
    out[#out + 1] = r
    for _, s in ipairs(by) do
      out[#out + 1] = row({ goto_key = s.key, at = s.chunk.lines and { path = s.chunk.file, line = s.chunk.lines[1] } or false })
        :add('    after step ', 'SeamLabel')
        :add(tostring(s.chunk.n), 'SeamTitle')
        :add('  ' .. (s.chunk.label or ''), 'SeamLabel')
    end
    if m.value then
      add_value(out, M.data_key(sec, data) .. ':' .. i, m.value, before, { at = at })
      before = m.value
    end
  end
  if place then
    out[#out + 1] = row()
    out[#out + 1] = row()
    out[#out + 1] = row({ kind = 'chunk_head', at = { path = place.path, line = place.line } }):add('  Its type in the code', 'SeamSection')
    out[#out + 1] = row()
    M.add_code(out, doc, sec, nil, { file = place.path, lines = { place.line, place.end_line }, notes = {} }, width)
  end
  out[#out + 1] = row()
  return { h, row(), t }, out
end

---------------------------------------------------------------- one step

--- The code of a chunk whole, no line left out and no line removed drawn: from its doc comment to
--- its end, or with `whole` the file; the lines the review's range changed numbered in green, its
--- threads under their lines, what is said of it in the margin.
---@return integer|nil the row its first line is on
function M.add_code(out, doc, sec, grp, chunk, width, whole)
  local folds = require 'seam.review.folds'
  local said = require 'seam.review.said'
  local file = code.file(chunk.file)
  local n = #file.lines
  if not chunk.lines or n == 0 then
    return nil
  end
  local s, e = whole and 1 or code.doc_start(chunk.file, chunk.lines[1]), whole and n or math.min(chunk.lines[2], n)
  local items = {}
  for l = s, e do
    items[#items + 1] = { kind = 'same', b = l }
  end
  local first = #out + 1
  changed.lines(out, items, nil, chunk.file, chunk.file, 0, 0)
  local new = {}
  for _, it in ipairs((rdoc.file_items(st.root, rdoc.base_ref(doc), chunk.file))) do
    if it.kind == 'add' and it.b then
      new[it.b] = true
    end
  end
  for i = first, #out do
    local r, m = out[i], out[i].meta
    m.sec_id, m.group_id, m.chunk = sec and sec.id, grp and grp.id, chunk
    if new[m.lnum] then
      r.h[1][3] = 'SeamSignAdd'
    elseif whole and (m.lnum < chunk.lines[1] or m.lnum > chunk.lines[2]) then
      r.h[1][3] = 'SeamDim'
    end
  end
  local list = said.on() and said.of_chunk(chunk) or {}
  local fo = folds.opts()
  rdraw.splice_code_rows(out, first, chunk.file, doc, {
    said = list,
    fold_level = fo.fold_level,
    folded = fo.folded,
    width = width,
    indent = '       ',
    range = not whole and { s, e } or nil,
  })
  require('seam.review.margin').put(out, first, list, width)
  for i = first, #out do
    if out[i].meta.lnum == chunk.lines[1] then
      return i
    end
  end
end

--- A step: what it does, what it leaves each shape in, filled in, then its code.
---@param out table[]
---@param sec table
---@param grp table
---@param chunk table
---@param width integer
---@param whole boolean|nil every line of the file
---@return integer|nil the row the pane opens at, its top when nil
function M.step(out, sec, grp, chunk, width, whole)
  local doc = active.doc()
  local at = chunk.lines and { path = chunk.file, line = chunk.lines[1] } or false
  if not whole then
    out[#out + 1] = row()
    if chunk.summary and chunk.summary ~= '' then
      rdraw.add_markdown(out, chunk.summary, width, '  ', { at = at, sec_id = sec.id, group_id = grp.id })
      out[#out + 1] = row()
    end
    for _, c in ipairs(rdoc.step_changes(sec, chunk)) do
      local r = row { kind = 'group_head', goto_key = M.data_key(sec, c.data), at = rdoc.data_place(doc, c.data) or false }
      out[#out + 1] = M.add_change(r:add '  ', c)
      for _, m in ipairs(c.moments) do
        if m.value then
          local _, i = rdoc.moment(c.data, m.name)
          local prev = i > 1 and c.data.moments[i - 1].value or nil
          add_value(out, M.data_key(sec, c.data) .. ':' .. i, m.value, prev, { goto_key = M.data_key(sec, c.data), at = r.meta.at })
        end
      end
      out[#out + 1] = row()
    end
  end
  if chunk.missing then
    out[#out + 1] = row():add('  no longer in the file: ', 'SeamSignDelete'):add(table.concat(chunk.missing, ', '), 'SeamText')
    out[#out + 1] = row()
  end
  if not chunk.lines then
    return nil
  end
  if not whole and chunk.step.from and chunk.step.at then
    out[#out + 1] = row():add('  a part of ', 'SeamLabel'):add(chunk.step.at, 'SeamPunct')
    out[#out + 1] = row()
  end
  local first = M.add_code(out, doc, sec, grp, chunk, width, whole)
  return whole and first or nil
end

return M
