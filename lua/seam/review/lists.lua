-- The rows of the review's left column: the Changes tab (each goal over its groups, a group's
-- title over its members, files or chunks), the Threads tab (by whose move it is) and a section's
-- groups and chunks. Each returns the rows and, by line, the item a row stands for:
-- { kind, key, ... }.
local api = vim.api
local active = require 'seam.review.active'
local arrange = require 'seam.arrange'
local code = require 'seam.code'
local draw = require 'seam.draw'
local index = require 'seam.index'
local rdoc = require 'seam.review.doc'
local rdraw = require 'seam.review.draw'
local rindex = require 'seam.review.index'
local st = require 'seam.state'
local story = require 'seam.review.story'
local M = {}

M.W = 54

local row, trunc, plural = draw.row, draw.trunc, draw.plural

--- `text` wrapped onto `out`, `prefix` on its first line and `cont_indent` under it, each line
--- standing for `item` in `rows`; `suffix_fn` adds to the last.
function M.add_wrapped(out, rows, item, prefix, prefix_hl, text, text_hl, cont_indent, width, suffix_fn)
  local first_w = math.max(14, width - api.nvim_strwidth(prefix))
  local wrapped = rdraw.wrap_text(text, first_w)
  if #wrapped == 0 then
    wrapped = { '' }
  end
  for i, line in ipairs(wrapped) do
    local r = row()
    if i == 1 then
      r:add(prefix, prefix_hl)
    else
      r:add(cont_indent)
    end
    r:add(line, text_hl)
    if i == #wrapped and suffix_fn then
      suffix_fn(r)
    end
    out[#out + 1] = r
    rows[#out] = item
  end
end

local orow_of = setmetatable({}, { __mode = 'k' })

-- a chunk's label, the name of the function it sits in coloured as the tree colours it
local function add_chunk_label(r, m, chunk, room)
  local lbl = chunk.label or rdoc.basename(chunk.file)
  if api.nvim_strwidth(lbl) > room then
    r:add(trunc(lbl, room), 'SeamName')
    return
  end
  local orow = orow_of[chunk]
  if not orow then
    orow = rindex.chunk_row(m, chunk)
    orow_of[chunk] = orow
  end
  local node = orow.kind == 'fn' and m and m.graph and m.graph.nodes[orow.id] or nil
  local a, z
  if node and node.name and node.name ~= '' then
    a, z = lbl:find(node.name, 1, true)
  end
  if not a then
    r:add(lbl, 'SeamName')
    return
  end
  r:add(lbl:sub(1, a - 1), 'SeamPunct')
  code.add_name(r, node.path, math.max(1, node.line or 1), node.name, 'SeamName', room)
  local rest = lbl:sub(z + 1)
  r:add(rest, rest:match '^[%(%)<>/ ]*$' and 'SeamPunct' or 'SeamText')
end

--- The threads on a chunk's lines counted by whose move it is; with no lines, its file's.
---@param doc table
---@param chunk table
---@return { you: integer, waiting: integer }
function M.chunk_moves(doc, chunk)
  return rdoc.move_counts(rdoc.chunk_threads(doc, chunk))
end

local function stat_text(a, d)
  return (a > 0 and ('+' .. a) or '') .. (d > 0 and ((a > 0 and ' ' or '') .. '-' .. d) or '')
end

-- the room a row's open threads take at its right edge, a shape and a number
local MARK = 3

-- `+a -d` ending at one column and the row's open threads after it (seam.review.draw's
-- open_mark), the same columns on every row
local function add_stats(r, w, a, d, mc)
  local s = stat_text(a, d)
  if s ~= '' then
    r:to(math.max(r.w + 1, w - MARK - 2 - #s))
    if a > 0 then
      r:add('+' .. a, 'SeamSignAdd')
    end
    if d > 0 then
      r:add((a > 0 and ' ' or '') .. '-' .. d, 'SeamSignDelete')
    end
  end
  local mark, hl = rdraw.open_mark(mc)
  if mark then
    r:to(math.max(r.w + 1, w - MARK)):add(mark, hl)
  end
end

-- a folder's path cut to `room` from its left, at a folder: `…/collection/-lib/`
local function dir_tail(dir, room)
  if api.nvim_strwidth(dir) <= room then
    return dir
  end
  local tail = dir
  while true do
    local rest = tail:match '^[^/]*/(.+)$'
    if not rest then
      break
    end
    tail = rest
    if api.nvim_strwidth(tail) + 2 <= room then
      return '…/' .. tail
    end
  end
  return nil
end

-- the folder every one of `files` is under, `src/routes/`; '' when they share none
local function common_dir(files)
  local parts
  for _, f in ipairs(files) do
    local dir = vim.split(f, '/', { plain = true })
    dir[#dir] = nil
    if not parts then
      parts = dir
    else
      local n = 0
      while n < #parts and parts[n + 1] == dir[n + 1] do
        n = n + 1
      end
      for i = #parts, n + 1, -1 do
        parts[i] = nil
      end
    end
  end
  return parts and #parts > 0 and (table.concat(parts, '/') .. '/') or ''
end

--- A member's row, a chunk of a group, after `indent`: a file as its name, its folder dim after
--- it, from `base` on, the folder its goal's files are all under, which the goal's own row says;
--- a chunk with a label as the label, the function in it coloured as the tree colours it, its
--- file dim after it; then what it added and removed and its open threads.
local function member_row(doc, m, chunk, indent, w, base)
  local ca, cd = rdoc.chunk_stats(st.root, doc, chunk)
  local s = stat_text(ca, cd)
  local stop = w - MARK - 2 - #s - 2 -- where the names must end
  local line = chunk.lines and chunk.lines[1] or rdoc.first_change(st.root, doc, chunk.file) or 1
  local r = row({ at = { path = chunk.file, line = line } }):add(indent)
  local name = rdoc.basename(chunk.file)
  local room = math.max(12, stop - r.w)
  local after
  if chunk.label then
    add_chunk_label(r, m, chunk, room)
    after = name
  else
    local why = rdoc.unread(st.root, active.doc(), chunk.file)
    r:add(trunc(name, room), why == 'deleted' and 'SeamGone' or why and 'SeamLabel' or 'SeamText')
    after = (chunk.file:match '^(.*/)' or ''):sub(#base + 1)
  end
  -- what is after the name, as much of it as the row has room for, never less than 6 columns: a
  -- folder too long gives up its start, which the files beside it most often share
  room = stop - r.w - 2
  if after ~= '' and room >= 6 then
    r:add('  '):add(not chunk.label and dir_tail(after, room) or trunc(after, room), 'SeamGoalDir')
  end
  add_stats(r, w, ca, cd, M.chunk_moves(doc, chunk))
  return r
end

-- A section's shapes, a row each: its name, the moments it goes through dim after it.
local function add_data(out, rows, si, sec, indent, w)
  local data = rdoc.data(sec)
  if #data == 0 then
    return
  end
  out[#out + 1] = row()
  out[#out + 1] = row():add(indent):add('Data', 'SeamSection')
  for _, d in ipairs(data) do
    local at = rdoc.data_place(active.doc(), d)
    local r = row({ at = at or false }):add(indent .. '  '):add(trunc(d.name or d.id, w - #indent - 2), 'SeamPunct')
    if #(d.moments or {}) > 0 and w - r.w - 2 >= 10 then
      story.add_moments(r:add '  ', d, w - r.w - 2)
    end
    out[#out + 1] = r
    rows[#out] = { kind = 'data', si = si, sec = sec, data = d, key = story.data_key(sec, d) }
  end
end

-- A step's rows: its number and what happens, its open threads; under them what it leaves each
-- shape in. What it added and removed only where it was there before: all of a new one is new.
local function add_step(out, rows, item, sec, doc, indent, w)
  local chunk = item.chunk
  local num = ('%2d '):format(chunk.n)
  local pad = indent .. string.rep(' ', #num)
  local moves = M.chunk_moves(doc, chunk)
  local first = #out + 1
  local a, d = 0, 0
  if chunk.lines then
    a, d = rdoc.chunk_stats(st.root, doc, chunk)
    if d == 0 and a >= chunk.lines[2] - chunk.lines[1] then
      a = 0
    end
  end
  local room = w - MARK - 1 - (a + d > 0 and #stat_text(a, d) + 2 or 0)
  M.add_wrapped(out, rows, item, indent .. num, 'SeamTitle', chunk.label or '', chunk.missing and not chunk.lines and 'SeamGone' or 'SeamText', pad, room)
  out[first].meta.at = { path = chunk.file, line = chunk.lines and chunk.lines[1] or 1 }
  add_stats(out[first], w, a, d, moves)
  for _, c in ipairs(rdoc.step_changes(sec, chunk)) do
    local r = row({ at = out[first].meta.at }):add(pad)
    out[#out + 1] = story.add_change(r, c, w)
    rows[#out] = item
  end
end

-- The `Changes` tab's left column: each section in the review's order; under a goal (a section
-- with chunks) the shapes it is about, then each of its groups, its title in full as a heading
-- over its members, files or the steps of what happens.
function M.changes()
  local b = st.review
  local doc = b.doc
  local out, rows = {}, {}
  local w = M.W - 2
  local m = index.model()
  local folds = b.goal_folds or {}
  local code_num = 0

  for si, sec in ipairs(doc.sections) do
    local stats = rdoc.section_stats(st.root, doc, sec)
    local item = { kind = 'section', si = si, sec = sec, key = 'sec:' .. sec.id }
    if stats.prose_only then
      M.add_wrapped(out, rows, item, ' ¶ ', 'SeamTitle', sec.title, 'SeamBold', '   ', w - 4, function(r)
        rdraw.add_open(r, stats.moves, '  ')
      end)
    else
      code_num = code_num + 1
      local folded = folds[sec.id]
      local prefix = (' %d. '):format(code_num)
      local cont = string.rep(' ', #prefix)
      M.add_wrapped(out, rows, item, prefix, 'SeamTitle', sec.title, 'SeamGoalTitle', cont, w - 2)
      -- under its title what it holds: its files counted, the folder they are all under, said
      -- here once and left off each of them, and what they added and removed; folded, its
      -- groups counted too
      local base = common_dir(stats.files)
      local r2 = row():add(cont)
      if folded then
        r2:add('▸ ' .. plural(stats.groups, 'group') .. ' · ', 'SeamLabel')
      end
      local n_steps = #rdoc.steps(sec)
      if n_steps > 0 then
        r2:add(plural(n_steps, 'step') .. ' · ', 'SeamLabel')
      end
      r2:add(plural(#stats.files, 'file'), 'SeamLabel')
      local under = not folded and base ~= '' and dir_tail(base, w - MARK - 2 - #stat_text(stats.add, stats.del) - 2 - r2.w - 4) or nil
      if under then
        r2:add(' in ', 'SeamLabel'):add(under, 'SeamPath')
      else
        base = ''
      end
      add_stats(r2, w, stats.add, stats.del, stats.moves)
      out[#out + 1] = r2
      rows[#out] = item

      if not folded then
        add_data(out, rows, si, sec, cont, w)
        for gi, grp in ipairs(sec.groups or {}) do
          -- a row of nothing over each group: a wrapped title and the members before it are two things
          out[#out + 1] = row()
          local gitem = { kind = 'group', si = si, sec = sec, gi = gi, group = grp, key = 'grp:' .. grp.id }
          if rdoc.is_prose_group(grp) then
            M.add_wrapped(out, rows, gitem, cont .. '¶ ', 'SeamTitle', grp.title or '', 'SeamBold', cont .. '  ', w)
          else
            M.add_wrapped(out, rows, gitem, cont, nil, grp.title or '', 'SeamBold', cont, w)
            local runs
            for ci, chunk in ipairs(grp.chunks) do
              local citem = {
                kind = 'chunk',
                si = si,
                sec = sec,
                gi = gi,
                ci = ci,
                group = grp,
                chunk = chunk,
                key = ('chunk:%s:%d:%s'):format(grp.id, ci, chunk.file),
              }
              if chunk.step then
                -- where it runs, said over the steps that run there
                if chunk.step.runs and chunk.step.runs ~= runs then
                  runs = chunk.step.runs
                  out[#out + 1] = row():add(cont .. trunc(runs, w - #cont), 'SeamLabel')
                end
                add_step(out, rows, citem, sec, doc, cont, w)
              else
                if ci > 1 and grp.chunks[ci - 1].step then
                  out[#out + 1] = row():add(cont .. 'the files', 'SeamLabel')
                end
                out[#out + 1] = member_row(doc, m, chunk, cont .. '  ', w, base)
                rows[#out] = citem
              end
            end
          end
        end
      end
    end
    out[#out + 1] = row()
  end
  return out, rows
end

--- The bar over the Changes or the Threads list: the tabs, the threads counted by whose move
--- it is, and over Threads the key that starts one.
---@param tab 'changes'|'threads'
---@return string
function M.bar(tab)
  local doc = st.review and st.review.doc
  local mc = rdoc.move_counts(doc and doc.threads or {})
  -- a column clear of the tabs: the lit tab's box stops short of the first count's shape
  local s = arrange.strip(tab) .. ' '
  if mc.you > 0 then
    s = s .. '%#SeamUnread#' .. (rdraw.move_count('you', mc.you))
  end
  if mc.waiting > 0 then
    s = s .. (mc.you > 0 and '  ' or '') .. '%#SeamRange#' .. (rdraw.move_count('waiting', mc.waiting))
  end
  return s .. '%#SeamLabel#' .. (tab == 'threads' and '  n new' or '')
end

-- Level 1 (`Threads` tab) left pane: threads grouped by whose move (Your turn / Waiting / Accepted).
function M.threads()
  local b = st.review
  local doc = b.doc
  local out, rows = {}, {}
  local w = M.W - 2
  local flt = b.thread_filter or 'all'

  local groups = {
    { key = 'you', title = 'Your turn', hl = 'SeamUnread', list = {} },
    { key = 'waiting', title = 'Waiting on agent', hl = 'SeamRange', list = {} },
    { key = 'accepted', title = 'Accepted', hl = 'SeamSignAdd', list = {} },
  }
  local by_key = { you = groups[1].list, waiting = groups[2].list, accepted = groups[3].list }

  for _, th in ipairs(doc.threads or {}) do
    local mv = rdoc.whose_move(th)
    local keep = flt == 'all' or (flt == 'open' and mv ~= 'accepted') or flt == mv
    if keep then
      by_key[mv][#by_key[mv] + 1] = th
    end
  end

  out[#out + 1] = row()
  rows[#out] = nil

  if flt ~= 'all' then
    local fr = row():add(' filter: ', 'SeamLabel'):add(active.FILTER_LABELS[flt] or flt, 'SeamTitle'):add('  (f cycle)', 'SeamDim')
    out[#out + 1] = fr
    rows[#out] = nil
    out[#out + 1] = row()
    rows[#out] = nil
  end

  local any = false
  for _, grp in ipairs(groups) do
    if #grp.list > 0 then
      any = true
      local gh = row():add(' ' .. grp.title .. ' (' .. #grp.list .. ') ', grp.hl)
      gh:add(string.rep('─', math.max(4, w - gh.w - 1)), 'SeamSep')
      out[#out + 1] = gh
      rows[#out] = nil

      for _, th in ipairs(grp.list) do
        local glyph, ghl = rdraw.move_badge(th)
        local lbl = th.label or 'note'
        local lbl_hl = rdraw.LABEL_HL[lbl] or 'SeamRange'
        local item = { kind = 'thread_item', thread = th, id = th.id, key = 'th:' .. th.id }

        local title = rdoc.thread_title(th)
        M.add_wrapped(out, rows, item, ' ' .. glyph, ghl, title, grp.key == 'accepted' and 'SeamText' or 'SeamBold', '   ', w - 2)

        local meta_r = row()
        meta_r:add '   '
        meta_r:add((rdraw.label(lbl)), lbl_hl)
        local nmsg = #(th.messages or {})
        -- a long file name gives way to its lines and the messages counted
        local loc, at = rdoc.thread_loc(th, false), ''
        if loc:find ':[%d-]+$' then
          loc, at = loc:match '^(.*)(:[%d-]+)$'
        end
        meta_r:add(' ' .. trunc(loc, M.W - meta_r.w - 1 - #at - api.nvim_strwidth(' · ' .. plural(nmsg, 'msg'))) .. at, 'SeamPath')
        local nch = 0
        for _, m in ipairs(th.messages or {}) do
          nch = nch + #(m.chunks or {})
        end
        -- its messages and chunks counted, as far as the row has room: a count is never cut
        local counts = { plural(nmsg, 'msg') }
        if nch > 0 then
          counts[2] = plural(nch, 'chunk')
        end
        for _, c in ipairs(counts) do
          local part = ' · ' .. c
          if meta_r.w + api.nvim_strwidth(part) > M.W then
            break
          end
          meta_r:add(part, 'SeamLabel')
        end
        out[#out + 1] = meta_r
        rows[#out] = item

        out[#out + 1] = row()
        rows[#out] = nil
      end
    end
  end

  if not any then
    out[#out + 1] = row():add('  No threads here yet.', 'SeamLabel')
    rows[#out] = nil
    out[#out + 1] = row():add('  Press n to start one, or H for Changes.', 'SeamPath')
    rows[#out] = nil
  end

  return out, rows
end

-- Level 2 left pane: grouped `▸` groups & chunks (plus `¶` prose groups).
function M.section()
  local b = st.review
  local doc = b.doc
  local sec = active.section()
  local out, rows = {}, {}
  local w = M.W - 2
  if not sec then
    return out, rows
  end

  out[#out + 1] = row()
  rows[#out] = nil

  local sec_open = rdoc.move_counts(rdoc.section_threads(doc, sec))
  local sec_item = { kind = 'sec_head', sec = sec, key = 'sechead:' .. sec.id }
  M.add_wrapped(out, rows, sec_item, ' § ', 'SeamTitle', sec.title, 'SeamBold', '   ', w - 4, function(r)
    rdraw.add_open(r, sec_open, '  ')
  end)

  out[#out + 1] = row()
  rows[#out] = nil

  local code_gi = 0
  for gi, grp in ipairs(sec.groups or {}) do
    if rdoc.is_prose_group(grp) then
      local gitem = { kind = 'group', gi = gi, group = grp, sec = sec, key = 'grp:' .. grp.id }
      M.add_wrapped(out, rows, gitem, ' ¶ ', 'SeamTitle', grp.title, 'SeamBold', '   ', w - 2)
      out[#out + 1] = row():add('   prose', 'SeamPath')
      rows[#out] = gitem
      out[#out + 1] = row()
      rows[#out] = nil
    else
      code_gi = code_gi + 1
      local gitem = { kind = 'group', gi = gi, code_gi = code_gi, group = grp, sec = sec, key = 'grp:' .. grp.id }
      local prefix = (' ▸ %d. '):format(code_gi)
      M.add_wrapped(out, rows, gitem, prefix, 'SeamTitle', grp.title, 'SeamBold', '      ', w - 2)

      for ci, chunk in ipairs(grp.chunks) do
        local ca, cd = rdoc.chunk_stats(st.root, doc, chunk)
        local mark, mark_hl = rdraw.open_mark(M.chunk_moves(doc, chunk))
        local citem = {
          kind = 'chunk',
          gi = gi,
          ci = ci,
          group = grp,
          chunk = chunk,
          sec = sec,
          key = ('chunk:%s:%d:%s'):format(grp.id, ci, chunk.file),
        }

        local stat_str = (ca > 0 and ('+' .. ca) or '') .. (cd > 0 and ((ca > 0 and ' ' or '') .. '-' .. cd) or '')
        local badge = mark and (' ' .. mark) or ''
        local lbl = chunk.label or rdoc.basename(chunk.file)
        local cr = row { at = { path = chunk.file, line = chunk.lines and chunk.lines[1] or rdoc.first_change(st.root, doc, chunk.file) or 1 } }
        cr:add '      '
        local bw = api.nvim_strwidth(badge)
        local room = math.max(12, w - 8 - #stat_str - bw)
        cr:add(#lbl > room and trunc(lbl, room) or lbl, 'SeamName')
        if stat_str ~= '' then
          cr:to(math.max(cr.w + 2, w - #stat_str - bw))
          if ca > 0 then
            cr:add('+' .. ca, 'SeamSignAdd')
          end
          if cd > 0 then
            cr:add((ca > 0 and ' ' or '') .. '-' .. cd, 'SeamSignDelete')
          end
        end
        if mark then
          cr:add(badge, mark_hl)
        end
        out[#out + 1] = cr
        rows[#out] = citem

        -- under it its file and lines; under a file named by its own name, its folder
        local range_str = chunk.lines and (':' .. chunk.lines[1] .. '-' .. (chunk.lines[2] or chunk.lines[1])) or ''
        local under = (chunk.label or chunk.lines) and (rdoc.basename(chunk.file) .. range_str) or chunk.file:match '^(.*/)'
        if under then
          out[#out + 1] = row():add('        ' .. trunc(under, w - 8), 'SeamPath')
          rows[#out] = citem
        end
      end

      out[#out + 1] = row()
      rows[#out] = nil
    end
  end

  return out, rows
end

--- Has the item an open thread: a thread's own row, a section, a group or a chunk with one on its lines?
---@param it table
---@return boolean
function M.has_open_thread(it)
  local doc = st.review and st.review.doc
  if not doc then
    return false
  end
  if it.kind == 'thread_item' then
    return (it.thread.status or 'open') == 'open'
  elseif it.kind == 'section' then
    return rdoc.open_count(rdoc.section_threads(doc, it.sec)) > 0
  elseif it.kind == 'chunk' then
    return rdoc.open_count(rdoc.chunk_threads(doc, it.chunk)) > 0
  elseif it.kind == 'group' then
    for _, c in ipairs(it.group.chunks or {}) do
      if rdoc.open_count(rdoc.chunk_threads(doc, c)) > 0 then
        return true
      end
    end
  end
  return false
end

return M
